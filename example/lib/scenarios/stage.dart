import 'dart:math';
import 'package:flutter_scene/scene.dart' as fs;
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:vector_math/vector_math.dart' show Ray, Vector3, Vector4;

extension ScenePoint on V3 {
  Vector3 get vector => Vector3(x, y, z);
}

void place(fs.Node node, Placement pose) {
  node.position = pose.position.vector;
  final q = pose.rotation;
  node.rotation = node.rotation..setValues(q.x, q.y, q.z, q.w);
}

/// All visible play surfaces are generated from the same shapes used for
/// collision. The door switch is a socket target, not a blocking wall.
class Stage {
  Stage(this.scene, this.world) {
    scene.directionalLight = fs.DirectionalLight(
      direction: Vector3(-.55, -1, -.38),
      intensity: 3.0,
      castsShadow: true,
      shadowMaxDistance: 35,
      shadowCascadeCount: 2,
    );
    for (final solid in world.solids) {
      final size = solid.high - solid.low;
      final center = (solid.high + solid.low) * .5;
      final color = switch (solid.id) {
        'floor' => const V3(.055, .078, .115),
        'wall' || 'roof' => const V3(.29, .12, .08),
        'platform' => const V3(.12, .38, .28),
        _ => const V3(.14, .21, .33),
      };
      final group = fs.Node(name: solid.id);
      surfaces[solid] = group;
      scene.add(group);
      place(group, solid.transform);
      if (solid.slope != 0) {
        final n = V3(0, 1, -solid.slope).unit();
        final ramp = box(
          V3(size.x, .11, size.z * sqrt(1 + solid.slope * solid.slope)),
          color,
        );
        place(
          ramp,
          Placement(
            center.withY(solid.top(center.z)) - n * .055,
            Rotation.between(V3.up, n),
          ),
        );
        group.add(ramp);
      } else {
        // Recess the underside of an obstacle that sits directly on the floor.
        // Its walkable plane and collision dimensions stay coincident.
        final sink = solid.low.y == 0 ? .02 : 0.0;
        final mesh = box(size + V3.up * sink, color)
          ..position = (center - V3.up * (sink / 2)).vector;
        group.add(mesh);
        if (solid.id == 'roof' || solid.id == 'wall') _cutaways.add(mesh);
      }
    }
    // One-metre reference lines sit above the contact surface by one mm.
    final grid = fs.PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(.145, .195, .265, 1)
      ..metallicFactor = 0;
    for (final alongX in [true, false]) {
      final size = alongX ? Vector3(24, .001, .012) : Vector3(.012, .001, 26);
      final mesh = fs.Mesh(fs.CuboidGeometry(size), grid);
      for (int i = alongX ? -18 : -12; i <= (alongX ? 8 : 12); i++) {
        scene.add(
          fs.Node(mesh: mesh)
            ..position = alongX
                ? Vector3(0, .001, i.toDouble())
                : Vector3(i.toDouble(), .0025, -5),
        );
      }
    }
    prop = fs.Node(name: 'Switch');
    prop.add(
      box(const V3(.14, 1.35, .14), const V3(.23, .27, .34))
        ..position = Vector3(0, -.725, -.11),
    );
    prop.add(
      box(const V3(.28, .28, .09), const V3(.17, .21, .29))
        ..position = Vector3(0, 0, -.10),
    );
    lamp = fs.PhysicallyBasedMaterial()..metallicFactor = 0;
    prop.add(
      fs.Node(mesh: fs.Mesh(fs.CuboidGeometry(Vector3(.17, .17, .12)), lamp)),
    );
    scene.add(prop);
  }
  final fs.Scene scene;
  final ReferenceWorld world;
  final surfaces = <Solid, fs.Node>{};
  final _cutaways = <fs.Node>{};
  late final fs.Node prop;
  late final fs.PhysicallyBasedMaterial lamp;
  static fs.Node box(V3 size, V3 color) => fs.Node(
    mesh: fs.Mesh(
      fs.CuboidGeometry(size.vector),
      fs.PhysicallyBasedMaterial()
        ..baseColorFactor = Vector4(color.x, color.y, color.z, 1)
        ..metallicFactor = 0
        ..roughnessFactor = .75,
    ),
  );

  static Placement support(double t) => Placement(
    V3(6 + .8 * sin(1.2 * t), .2, 0),
    Rotation.heading(.32 * sin(t)),
  );
  static void animate(ReferenceWorld world, double t) {
    world.solids.singleWhere((s) => s.id == 'platform').transform = support(t);
  }

  /// Cut away only foreground obstacles. The course and its collisions stay
  /// intact. Include hidden meshes so a blocker stays hidden until clear.
  void keepActorInView(Vector3 eye, V3 actor) {
    final blocked = <fs.Node>{};
    for (final height in const [.1, 1.2, 2.35]) {
      final direction = (actor + V3.up * height).vector - eye;
      if (direction.length2 < 1e-8) continue;
      final hits = scene.raycastAll(
        Ray.originDirection(eye, direction),
        maxDistance: direction.length,
        where: _cutaways.contains,
        includeInvisible: true,
      );
      for (final hit in hits) {
        blocked.add(hit.node);
      }
    }
    for (final mesh in _cutaways) {
      mesh.visible = !blocked.contains(mesh);
    }
  }

  void sync(
    Placement socket,
    int activations, {
    required bool showSwitch,
    double? at,
  }) {
    for (final entry in surfaces.entries) {
      place(
        entry.value,
        entry.key.id == 'platform' && at != null
            ? support(at)
            : entry.key.transform,
      );
    }
    place(prop, socket);
    prop.visible = showSwitch;
    lamp.baseColorFactor = activations.isEven
        ? Vector4(1, .32, .045, 1)
        : Vector4(.18, 1, .62, 1);
  }
}

class Orbit {
  final camera = fs.PerspectiveCamera(fovRadiansY: .78);
  static const defaultRadius = 5.2;
  double yaw = 0, tilt = .22, radius = defaultRadius;
  V3 center = V3.up;
  void follow(V3 actor, double dt, {bool cut = false}) {
    final target = actor + V3.up * 1.2;
    center = cut ? target : center.mix(target, 1 - exp(-11 * dt));
    final offset = V3(0, sin(tilt), cos(tilt)).turn(yaw) * radius;
    camera.position.setFrom((center + offset).vector);
    camera.target.setFrom(center.vector);
  }
}
