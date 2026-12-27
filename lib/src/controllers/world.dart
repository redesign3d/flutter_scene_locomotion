part of '../core/lifecycle.dart';

class SurfaceHit {
  const SurfaceHit(
    this.position, {
    this.normal = V3.up,
    this.id = 'ground',
    this.material = 'stone',
    this.support = const Placement(),
    this.valid = true,
  });
  final V3 position, normal;
  final String id, material;
  final Placement support;
  final bool valid;
}

abstract interface class GroundQuery {
  SurfaceHit? probe(V3 origin, double depth);
}

class CollisionResult {
  const CollisionResult(
    this.position, {
    this.floor,
    this.ceiling = false,
    this.blocked = false,
    this.normals = const [],
  });
  final V3 position;
  final SurfaceHit? floor;
  final bool ceiling, blocked;
  final List<V3> normals;
  bool get grounded => floor?.valid == true;
}

class Hull {
  const Hull({
    this.radius = .28,
    this.height = 1.8,
    this.step = .26,
    this.snap = .10,
    this.slope = pi / 4,
  });
  final double radius, height, step, snap, slope;
}

abstract interface class CollisionWorld implements GroundQuery {
  CollisionResult sweep(V3 start, V3 delta, Hull hull, {bool supported = true});
  bool clear(V3 base, Hull hull);
  Placement? support(String id);
}

/// Oriented solid box or ramp with local upper plane y = top + slope * z.
/// Moving support frames are supplied by the host before each simulation tick.
class Solid {
  Solid(
    this.id,
    this.low,
    this.high, {
    this.transform = const Placement(),
    this.slope = 0,
    this.material = 'stone',
  }) {
    if (low.x >= high.x || low.z >= high.z || low.y >= high.y) {
      throw ArgumentError('empty solid');
    }
  }
  final String id, material;
  final V3 low, high;
  Placement transform;
  final double slope;
  double top(double z) => high.y + slope * z.clamp(low.z, high.z);
  bool inside(V3 p, [double r = 0]) =>
      p.x > low.x - r &&
      p.x < high.x + r &&
      p.z > low.z - r &&
      p.z < high.z + r;
  SurfaceHit hit(V3 p) => SurfaceHit(
    transform.world(p.withY(top(p.z))),
    id: id,
    material: material,
    support: transform,
    normal: transform.rotation.rotate(V3(0, 1, -slope).unit()),
  );
}

/// Sweeps a conservative upright box continuously against support-local slabs.
/// Ground follows the ramp plane at the foot centre. Supports translate and yaw.
final class ReferenceWorld implements CollisionWorld {
  ReferenceWorld(this.solids) {
    if (solids.map((e) => e.id).toSet().length != solids.length) {
      throw ArgumentError('duplicate surface');
    }
  }
  final List<Solid> solids;
  @override
  Placement? support(String id) =>
      solids.where((s) => s.id == id).firstOrNull?.transform;
  @override
  SurfaceHit? probe(V3 origin, double depth) {
    SurfaceHit? best;
    for (final s in solids) {
      final p = s.transform.local(origin);
      if (!s.inside(p)) continue;
      final hit = s.hit(p), gap = origin.y - hit.position.y;
      if (gap >= -1e-7 &&
          gap <= depth + 1e-7 &&
          (best == null || hit.position.y > best.position.y)) {
        best = hit;
      }
    }
    return best;
  }

  @override
  bool clear(V3 base, Hull hull) {
    for (final s in solids) {
      final p = s.transform.local(base);
      if (s.inside(p, hull.radius - 1e-7) &&
          p.y < s.top(p.z) - 1e-6 &&
          p.y + hull.height > s.low.y + 1e-6) {
        return false;
      }
    }
    return true;
  }

  @override
  CollisionResult sweep(
    V3 start,
    V3 delta,
    Hull hull, {
    bool supported = true,
  }) {
    var base = start, travel = delta.flat;
    final normals = <V3>[];
    final canStep = supported && delta.y <= 0, limit = cos(hull.slope);
    // Earliest time of impact in XZ. Slide along the separating plane, then
    // sweep the remainder again (including corners and very thin obstacles).
    for (int k = 0; k < 4 && travel.length > 1e-9; k++) {
      double first = 1;
      V3? normal;
      for (final s in solids) {
        final f = s.transform,
            p = f.local(base),
            d = f.rotation.inverse.rotate(travel),
            r = hull.radius;
        if (p.y + hull.height <= s.low.y + 1e-7) continue;
        double near = -double.infinity, far = double.infinity;
        var axis = V3.zero;
        bool slab(double a, double v, double lo, double hi, V3 direction) {
          if (v.abs() < 1e-10) return a > lo - r && a < hi + r;
          final u = (lo - r - a) / v, b = (hi + r - a) / v;
          if (min(u, b) > near) {
            near = min(u, b);
            axis = direction * (-v.sign);
          }
          far = min(far, max(u, b));
          return near <= far;
        }

        if (!slab(p.x, d.x, s.low.x, s.high.x, V3.right) ||
            !slab(p.z, d.z, s.low.z, s.high.z, -V3.forward) ||
            far <= 0 ||
            near > first) {
          continue;
        }
        final next = p + d * max(0.0, near);
        final steep = s.hit(p).normal.y < limit;
        final rise = s.top(next.z) - p.y;
        if (steep &&
            d.z * s.slope > 0 &&
            near < 0 &&
            s.top((p + d).z) > p.y + 1e-7) {
          first = 0;
          normal = f.rotation.rotate(V3(0, 0, -s.slope.sign));
          continue;
        }
        if (rise <= 1e-6) continue;
        if (!steep &&
            canStep &&
            rise <= hull.step + 1e-7 &&
            clear(base + V3.up * rise, hull) &&
            clear(f.world(next.withY(s.top(next.z))), hull)) {
          continue;
        }
        if (near < -1e-6) continue;
        first = max(0.0, near);
        normal = f.rotation.rotate(axis);
      }
      base = base + travel * (normal == null ? 1.0 : max(0.0, first - 1e-8));
      if (normal == null) break;
      normals.add(normal);
      travel = (travel * (1 - first)).projectPlane(normal);
    }
    var dest = base + V3.up * delta.y;
    bool ceiling = false;
    SurfaceHit? floor;
    for (final s in solids) {
      final p = s.transform.local(base);
      if (!s.inside(p, hull.radius - 1e-7)) continue;
      final roof = s.transform.position.y + s.low.y - hull.height;
      if (delta.y > 0 && roof >= base.y - 1e-7 && dest.y > roof) {
        ceiling = true;
        dest = dest.withY(roof);
      }
      if (delta.y > 0) continue;
      final h = s.hit(p), y = h.position.y;
      if (h.normal.y < limit ||
          y > base.y + (canStep ? hull.step : 0) + 1e-6 ||
          y < dest.y - (canStep ? hull.snap : 0) - 1e-7) {
        continue;
      }
      if (floor == null || y > floor.position.y) floor = h;
    }
    if (floor != null) dest = dest.withY(floor.position.y);
    return CollisionResult(
      dest,
      floor: floor,
      ceiling: ceiling,
      blocked: normals.isNotEmpty,
      normals: List.unmodifiable(normals),
    );
  }
}
