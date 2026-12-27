part of '../core/lifecycle.dart';

/// Metres in a right-handed coordinate frame. Forward is local -Z.
final class V3 {
  const V3(this.x, this.y, this.z);
  final double x, y, z;
  static const zero = V3(0, 0, 0),
      up = V3(0, 1, 0),
      right = V3(1, 0, 0),
      forward = V3(0, 0, -1);
  factory V3.read(List<num> a, [int i = 0]) =>
      V3(a[i].toDouble(), a[i + 1].toDouble(), a[i + 2].toDouble());
  List<double> get xyz => [x, y, z];
  V3 operator +(V3 b) => V3(x + b.x, y + b.y, z + b.z);
  V3 operator -(V3 b) => V3(x - b.x, y - b.y, z - b.z);
  V3 operator -() => V3(-x, -y, -z);
  V3 operator *(double k) => V3(x * k, y * k, z * k);
  double dot(V3 b) => x * b.x + y * b.y + z * b.z;
  V3 cross(V3 b) => V3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x);
  double get length => sqrt(dot(this));
  V3 unit([V3 fallback = zero]) =>
      length < 1e-10 ? fallback : this * (1 / length);
  V3 projectPlane(V3 n) => this - n * dot(n);
  V3 get flat => V3(x, 0, z);
  V3 limit(double m) => length > m ? unit() * m : this;
  V3 mix(V3 other, double t) => this + (other - this) * t;
  double get heading => atan2(x, -z);
  V3 turn(double heading) => V3(
    x * cos(heading) - z * sin(heading),
    y,
    z * cos(heading) + x * sin(heading),
  );
  V3 withY(double value) => V3(x, value, z);
}

final class Rotation {
  const Rotation(this.x, this.y, this.z, this.w);
  final double x, y, z, w;
  static const identity = Rotation(0, 0, 0, 1);
  factory Rotation.read(List<double> a, [int i = 0]) =>
      Rotation(a[i], a[i + 1], a[i + 2], a[i + 3]);
  factory Rotation.heading(double angle) => Rotation.axis(V3.up, -angle);
  factory Rotation.axis(V3 axis, double radians) {
    final a = axis.unit(V3.up) * sin(radians / 2);
    return Rotation(a.x, a.y, a.z, cos(radians / 2));
  }
  factory Rotation.between(V3 from, V3 to) {
    final a = from.unit(), b = to.unit(), d = a.dot(b);
    if (d < -0.999999999) {
      return Rotation.axis(a.cross(a.x.abs() < .8 ? V3.right : V3.up), pi);
    }
    final v = a.cross(b);
    return Rotation(v.x, v.y, v.z, 1 + d).unit;
  }
  V3 get vector => V3(x, y, z);
  Rotation get inverse => Rotation(-x, -y, -z, w);
  Rotation get unit {
    final l = sqrt(x * x + y * y + z * z + w * w);
    if (!l.isFinite || l < 1e-10) throw ArgumentError('invalid orientation');
    return Rotation(x / l, y / l, z / l, w / l);
  }

  Rotation operator *(Rotation b) {
    final v = vector * b.w + b.vector * w + vector.cross(b.vector);
    return Rotation(v.x, v.y, v.z, w * b.w - vector.dot(b.vector)).unit;
  }

  V3 rotate(V3 v) {
    final c = vector.cross(v) * 2;
    return v + c * w + vector.cross(c);
  }

  double get angle => 2 * atan2(vector.length, w.abs());
  double get heading => rotate(V3.forward).heading;
  Rotation scaled(double amount) => vector.length < 1e-12
      ? identity
      : Rotation.axis(vector, angle * (w < 0 ? -amount : amount));
  Rotation mix(Rotation b, double t) => (b * inverse).scaled(t) * this;
  Rotation limit(double radians) =>
      angle <= radians ? this : scaled(radians / angle);
  List<double> get xyzw => [x, y, z, w];
}

/// Rigid frame with positive uniform scale. Compose parent * child.
final class Placement {
  const Placement([
    this.position = V3.zero,
    this.rotation = Rotation.identity,
    this.scale = 1,
  ]) : assert(scale > 0);
  final V3 position;
  final Rotation rotation;
  final double scale;
  V3 world(V3 p) => position + rotation.rotate(p * scale);
  V3 local(V3 p) => rotation.inverse.rotate(p - position) * (1 / scale);
  Placement operator *(Placement b) =>
      Placement(world(b.position), rotation * b.rotation, scale * b.scale);
  Placement get inverse =>
      Placement(local(V3.zero), rotation.inverse, 1 / scale);
}

extension JointTransforms on PoseBuffer {
  V3 offset(int index) => V3.read(translations, 3 * index);
  Rotation orientation(int index) => Rotation.read(rotations, 4 * index);
  void orient(int index, Rotation r) => setRotation(index, r.x, r.y, r.z, r.w);
  void move(int index, V3 p) => setTranslation(index, p.x, p.y, p.z);
  Placement localFrame(int i) {
    final scale = scales[i * 3];
    if (scale <= 0 ||
        (scales[i * 3 + 1] - scale).abs() > 1e-5 ||
        (scales[i * 3 + 2] - scale).abs() > 1e-5) {
      throw ArgumentError(
        'world constraints require uniform scale at joint $i',
      );
    }
    return Placement(offset(i), orientation(i), scale);
  }

  Placement frame(int joint, [Placement parent = const Placement()]) {
    var f = localFrame(joint);
    for (
      int i = skeleton.joints[joint].parent;
      i >= 0;
      i = skeleton.joints[i].parent
    ) {
      f = localFrame(i) * f;
    }
    return parent * f;
  }

  Placement parentOf(int joint, Placement parent) {
    final i = skeleton.joints[joint].parent;
    return i < 0 ? parent : frame(i, parent);
  }

  void orientWorld(int i, Rotation r, Placement parent) =>
      orient(i, parentOf(i, parent).rotation.inverse * r);
  void moveWorld(int i, V3 p, Placement parent) =>
      move(i, parentOf(i, parent).local(p));
}

void _stepTime(double dt) {
  if (!dt.isFinite || dt <= 0) throw ArgumentError.value(dt, 'dt');
}

double _damping(double rate, double dt) => 1 - exp(-rate * dt);
