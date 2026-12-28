/// Generates the deterministic SL-016 end-to-end fixtures.
///
/// All data is authored synthetic content (CC0); no external captures, meshes
/// or network resources are used. Re-run with:
/// `fvm dart run test/import/e2e/support/generate_e2e_fixtures.dart`
///
/// Outputs (relative to `test/import/e2e/fixtures/`):
/// * `e2e_character.glb`     — skinned mesh + 13-joint humanoid rig, no takes
/// * `motions/walk.glb`, `motions/run.glb`, `motions/idle.glb` — animation-only
/// * `extras/jump.glb`       — extra clip added later without re-exporting mesh
/// * `multi_take.glb`        — two named takes in one GLB
/// * `external_gltf/step.gltf` + `step.bin` — external-buffer glTF
/// * `bvh/walk.bvh`, `bvh/run.bvh` — matching-hierarchy BVH motions
/// * `batch_500.glb`         — one primitive baked 500 named takes
/// * `manifest.json`         — provenance, axes, units, fps, duration, joints and hashes
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';

import '../../../../tool/fixtures/glb_writer.dart';

const String _generator = 'scene_locomotion SL-016 e2e fixture generator';
const double _deg = math.pi / 180.0;

final class _JointSpec {
  const _JointSpec(this.name, this.parent, this.localTranslation);
  final String name;
  final int? parent;
  final List<double> localTranslation;
}

const List<_JointSpec> _rig = <_JointSpec>[
  _JointSpec('Hips', null, <double>[0, 1.0, 0]),
  _JointSpec('Spine', 0, <double>[0, 0.25, 0]),
  _JointSpec('Spine1', 1, <double>[0, 0.25, 0]),
  _JointSpec('Spine2', 2, <double>[0, 0.25, 0]),
  _JointSpec('Neck', 3, <double>[0, 0.125, 0]),
  _JointSpec('Head', 4, <double>[0, 0.125, 0]),
  _JointSpec('LeftShoulder', 3, <double>[0.0625, 0.125, 0]),
  _JointSpec('LeftUpperArm', 6, <double>[0.125, 0, 0]),
  _JointSpec('LeftLowerArm', 7, <double>[0.25, 0, 0]),
  _JointSpec('LeftHand', 8, <double>[0.25, 0, 0]),
  _JointSpec('RightShoulder', 3, <double>[-0.0625, 0.125, 0]),
  _JointSpec('RightUpperArm', 10, <double>[-0.125, 0, 0]),
  _JointSpec('RightLowerArm', 11, <double>[-0.25, 0, 0]),
  _JointSpec('RightHand', 12, <double>[-0.25, 0, 0]),
  _JointSpec('LeftUpperLeg', 0, <double>[0.125, -0.0625, 0]),
  _JointSpec('LeftLowerLeg', 14, <double>[0, -0.5, 0]),
  _JointSpec('LeftFoot', 15, <double>[0, -0.5, 0]),
  _JointSpec('RightUpperLeg', 0, <double>[-0.125, -0.0625, 0]),
  _JointSpec('RightLowerLeg', 17, <double>[0, -0.5, 0]),
  _JointSpec('RightFoot', 18, <double>[0, -0.5, 0]),
];

Map<String, int> get _jointIndex => <String, int>{
  for (var i = 0; i < _rig.length; i++) _rig[i].name: i,
};

List<double> _restWorldPositions([double hipsY = 1.0]) {
  final world = <List<double>>[];
  for (final joint in _rig) {
    final local = joint.parent == null
        ? <double>[joint.localTranslation[0], hipsY, joint.localTranslation[2]]
        : joint.localTranslation;
    if (joint.parent == null) {
      world.add(List<double>.of(local));
    } else {
      final parent = world[joint.parent!];
      world.add(<double>[
        parent[0] + local[0],
        parent[1] + local[1],
        parent[2] + local[2],
      ]);
    }
  }
  return <double>[for (final p in world) ...p];
}

List<Map<String, Object?>> _rigNodes([double hipsY = 1.0]) {
  final children = <int, List<int>>{};
  for (var i = 0; i < _rig.length; i++) {
    final parent = _rig[i].parent;
    if (parent != null) {
      (children[parent] ??= <int>[]).add(i);
    }
  }
  return <Map<String, Object?>>[
    for (var i = 0; i < _rig.length; i++)
      <String, Object?>{
        'name': _rig[i].name,
        if (i == 0)
          'translation': <double>[0.0, hipsY, 0.0]
        else if (_rig[i].localTranslation.any((v) => v != 0))
          'translation': _rig[i].localTranslation,
        if (children[i] != null) 'children': children[i],
      },
  ];
}

List<double> _quatAxisAngle(String axis, double radians) {
  final half = radians / 2;
  final s = math.sin(half);
  return switch (axis) {
    'x' => <double>[s, 0, 0, math.cos(half)],
    'y' => <double>[0, s, 0, math.cos(half)],
    'z' => <double>[0, 0, s, math.cos(half)],
    _ => throw ArgumentError(axis),
  };
}

/// Deterministic key grid with [count] inclusive samples over [duration].
List<double> _times(double duration, {int count = 11}) => <double>[
  for (var i = 0; i < count; i++)
    double.parse((duration * i / (count - 1)).toStringAsFixed(6)),
];

Uint8List _buildAnimationGlb({
  required List<_TakeSpec> takes,
  required bool includeCharacter,
  required bool includeRigNodes,
  double hipsY = 1.0,
}) {
  final builder = GlbBuilder();
  final nodes = <Map<String, Object?>>[
    if (includeRigNodes) ..._rigNodes(hipsY),
  ];
  final meshes = <Map<String, Object?>>[];
  final skins = <Map<String, Object?>>[];
  final materials = <Map<String, Object?>>[];
  final sceneNodes = <int>[];
  if (includeRigNodes) sceneNodes.add(0);
  if (includeCharacter) {
    final world = _restWorldPositions(hipsY);
    final ibm = <double>[];
    for (var i = 0; i < _rig.length; i++) {
      ibm.addAll(<double>[
        1,
        0,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        0,
        1,
        0,
        -world[i * 3],
        -world[i * 3 + 1],
        -world[i * 3 + 2],
        1,
      ]);
    }
    final positions = <double>[
      0.0,
      0.0,
      0.0,
      0.4,
      0.0,
      0.0,
      0.4,
      1.7,
      0.0,
      0.0,
      1.7,
      0.0,
    ];
    final normals = <double>[0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1];
    final posAccessor = builder.addFloatAccessor(
      positions,
      type: 'VEC3',
      count: 4,
      min: <double>[0.0, 0.0, 0.0],
      max: <double>[0.4, 1.7, 0.0],
      vertexAttribute: true,
    );
    final normalAccessor = builder.addFloatAccessor(
      normals,
      type: 'VEC3',
      count: 4,
      vertexAttribute: true,
    );
    final jointsAccessor = builder.addUint8Vec4(<int>[
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
    ]);
    final weightsAccessor = builder.addFloatAccessor(
      <double>[1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0],
      type: 'VEC4',
      count: 4,
      vertexAttribute: true,
    );
    final indexAccessor = builder.addUint16Indices(<int>[0, 1, 2, 0, 2, 3]);
    final ibmAccessor = builder.addMat4Accessor(ibm);
    materials.add(<String, Object?>{
      'name': 'E2EBodyMaterial',
      'pbrMetallicRoughness': <String, Object?>{
        'baseColorFactor': <double>[0.8, 0.7, 0.6, 1.0],
        'metallicFactor': 0.0,
        'roughnessFactor': 0.8,
      },
    });
    meshes.add(<String, Object?>{
      'name': 'E2EBody',
      'primitives': <Object?>[
        <String, Object?>{
          'attributes': <String, Object?>{
            'POSITION': posAccessor,
            'NORMAL': normalAccessor,
            'JOINTS_0': jointsAccessor,
            'WEIGHTS_0': weightsAccessor,
          },
          'indices': indexAccessor,
          'material': 0,
        },
      ],
    });
    skins.add(<String, Object?>{
      'name': 'E2ESkin',
      'skeleton': 0,
      'joints': <int>[for (var i = 0; i < _rig.length; i++) i],
      'inverseBindMatrices': ibmAccessor,
    });
    final meshNodeIndex = nodes.length;
    nodes.add(<String, Object?>{'name': 'E2EBody', 'mesh': 0, 'skin': 0});
    sceneNodes.add(meshNodeIndex);
  }
  if (includeRigNodes && !includeCharacter) {
    // Animation-only files carry a skin referencing the full rig so the
    // importer recovers the complete reference skeleton without any mesh.
    final world = _restWorldPositions(hipsY);
    final ibm = <double>[];
    for (var i = 0; i < _rig.length; i++) {
      ibm.addAll(<double>[
        1,
        0,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        0,
        1,
        0,
        -world[i * 3],
        -world[i * 3 + 1],
        -world[i * 3 + 2],
        1,
      ]);
    }
    skins.add(<String, Object?>{
      'name': 'E2EReferenceRig',
      'skeleton': 0,
      'joints': <int>[for (var i = 0; i < _rig.length; i++) i],
      'inverseBindMatrices': builder.addMat4Accessor(ibm),
    });
  }

  final animations = <Map<String, Object?>>[];
  for (final take in takes) {
    final samplers = <Map<String, Object?>>[];
    final channels = <Map<String, Object?>>[];
    for (final track in take.tracks) {
      final nodeIndex = _jointIndex[track.joint]!;
      final input = builder.addAnimationInput(track.times);
      final output = builder.addFloatAccessor(
        track.values,
        type: track.path == 'rotation' ? 'VEC4' : 'VEC3',
        count: track.times.length,
      );
      samplers.add(<String, Object?>{
        'input': input,
        'output': output,
        'interpolation': 'LINEAR',
      });
      channels.add(<String, Object?>{
        'sampler': samplers.length - 1,
        'target': <String, Object?>{'node': nodeIndex, 'path': track.path},
      });
    }
    animations.add(<String, Object?>{
      'name': take.name,
      'samplers': samplers,
      'channels': channels,
    });
  }

  final json = <String, Object?>{
    'asset': <String, Object?>{'version': '2.0', 'generator': _generator},
    'scene': 0,
    'scenes': <Object?>[
      <String, Object?>{'nodes': sceneNodes},
    ],
    'nodes': nodes,
    if (meshes.isNotEmpty) 'meshes': meshes,
    if (materials.isNotEmpty) 'materials': materials,
    if (skins.isNotEmpty) 'skins': skins,
    if (animations.isNotEmpty) 'animations': animations,
  };
  return builder.build(json);
}

final class _TrackSpec {
  const _TrackSpec(this.joint, this.path, this.times, this.values);
  final String joint;
  final String path;
  final List<double> times;
  final List<double> values;
}

final class _TakeSpec {
  const _TakeSpec(this.name, this.duration, this.tracks);
  final String name;
  final double duration;
  final List<_TrackSpec> tracks;
}

_TrackSpec _translationTrack(
  String joint,
  List<double> times,
  List<double> Function(double t) fn,
) {
  final values = <double>[];
  for (final t in times) {
    values.addAll(fn(t));
  }
  return _TrackSpec(joint, 'translation', times, values);
}

_TrackSpec _rotationTrack(
  String joint,
  List<double> times,
  List<double> Function(double t) fn,
) {
  final values = <double>[];
  for (final t in times) {
    values.addAll(fn(t));
  }
  return _TrackSpec(joint, 'rotation', times, values);
}

_TakeSpec _walkTake({String name = 'walk', double duration = 1.0}) {
  final times = _times(duration, count: 11);
  final phase = 2 * math.pi / duration;
  return _TakeSpec(name, duration, <_TrackSpec>[
    _translationTrack('Hips', times, (t) {
      return <double>[0.0, 1.0 + 0.02 * math.sin(phase * t), 0.0];
    }),
    _rotationTrack(
      'LeftUpperLeg',
      times,
      (t) => _quatAxisAngle('x', 25 * _deg * math.cos(phase * t)),
    ),
    _rotationTrack(
      'RightUpperLeg',
      times,
      (t) => _quatAxisAngle('x', -25 * _deg * math.cos(phase * t)),
    ),
    _rotationTrack(
      'LeftLowerLeg',
      times,
      (t) => _quatAxisAngle('x', 20 * _deg * (0.5 - 0.5 * math.cos(phase * t))),
    ),
    _rotationTrack(
      'LeftUpperArm',
      times,
      (t) => _quatAxisAngle('x', -18 * _deg * math.cos(phase * t)),
    ),
    _rotationTrack(
      'RightUpperArm',
      times,
      (t) => _quatAxisAngle('x', 18 * _deg * math.cos(phase * t)),
    ),
  ]);
}

_TakeSpec _runTake() {
  const duration = 0.6;
  final times = _times(duration, count: 7);
  final phase = 2 * math.pi / duration;
  return _TakeSpec('run', duration, <_TrackSpec>[
    _translationTrack('Hips', times, (t) {
      return <double>[0.0, 1.0 + 0.04 * math.sin(phase * t), 0.0];
    }),
    _rotationTrack(
      'LeftUpperLeg',
      times,
      (t) => _quatAxisAngle('x', 40 * _deg * math.cos(phase * t)),
    ),
    _rotationTrack(
      'RightUpperLeg',
      times,
      (t) => _quatAxisAngle('x', -40 * _deg * math.cos(phase * t)),
    ),
    _rotationTrack(
      'LeftLowerLeg',
      times,
      (t) => _quatAxisAngle('x', 35 * _deg * (0.5 - 0.5 * math.cos(phase * t))),
    ),
    _rotationTrack(
      'LeftUpperArm',
      times,
      (t) => _quatAxisAngle('x', -35 * _deg * math.cos(phase * t)),
    ),
  ]);
}

_TakeSpec _idleTake() {
  const duration = 1.5;
  final times = _times(duration, count: 11);
  final phase = 2 * math.pi / duration;
  return _TakeSpec('idle', duration, <_TrackSpec>[
    _translationTrack('Hips', times, (t) {
      return <double>[0.0, 1.0 + 0.008 * (1 - math.cos(phase * t)), 0.0];
    }),
    _rotationTrack(
      'Head',
      times,
      (t) => _quatAxisAngle('y', 6 * _deg * math.sin(phase * t)),
    ),
    _rotationTrack(
      'Spine',
      times,
      (t) => _quatAxisAngle('x', 2 * _deg * math.sin(phase * t)),
    ),
  ]);
}

_TakeSpec _jumpTake() {
  const duration = 1.0;
  final times = _times(duration, count: 11);
  return _TakeSpec('jump', duration, <_TrackSpec>[
    _translationTrack('Hips', times, (t) {
      return <double>[0.0, 1.0 + 0.25 * math.sin(math.pi * t), 0.0];
    }),
    _rotationTrack(
      'LeftUpperLeg',
      times,
      (t) => _quatAxisAngle('x', 25 * _deg * math.sin(math.pi * t)),
    ),
    _rotationTrack(
      'RightUpperLeg',
      times,
      (t) => _quatAxisAngle('x', 25 * _deg * math.sin(math.pi * t)),
    ),
    _rotationTrack(
      'LeftUpperArm',
      times,
      (t) => _quatAxisAngle('x', -20 * _deg * math.sin(math.pi * t)),
    ),
  ]);
}

_TakeSpec _stepTake({double xAmplitude = 0.01}) {
  const duration = 0.8;
  final times = _times(duration, count: 9);
  final phase = 2 * math.pi / duration;
  return _TakeSpec('step', duration, <_TrackSpec>[
    _translationTrack('Hips', times, (t) {
      return <double>[xAmplitude * math.sin(phase * t), 1.0, 0.0];
    }),
    _rotationTrack(
      'LeftUpperLeg',
      times,
      (t) => _quatAxisAngle('x', 15 * _deg * math.cos(phase * t)),
    ),
    _rotationTrack(
      'RightUpperLeg',
      times,
      (t) => _quatAxisAngle('x', -15 * _deg * math.cos(phase * t)),
    ),
  ]);
}

_TakeSpec _waveTake() {
  const duration = 1.2;
  final times = _times(duration, count: 11);
  final phase = 2 * math.pi / duration;
  return _TakeSpec('wave', duration, <_TrackSpec>[
    _rotationTrack(
      'RightUpperArm',
      times,
      (t) => _quatAxisAngle('z', (60 + 15 * math.sin(phase * t)) * _deg),
    ),
    _rotationTrack(
      'Head',
      times,
      (t) => _quatAxisAngle('y', 8 * _deg * math.sin(phase * t)),
    ),
  ]);
}

_TakeSpec _batchTake(int index) {
  const duration = 0.2;
  final times = <double>[0.0, 0.2];
  final amplitude = (index % 10 + 1) * 1.0 * _deg;
  return _TakeSpec(
    'batch_${index.toString().padLeft(3, '0')}',
    duration,
    <_TrackSpec>[
      _rotationTrack(
        'LeftUpperArm',
        times,
        (t) => _quatAxisAngle('x', amplitude * (t / duration)),
      ),
    ],
  );
}

String _bvh({
  required double duration,
  required int frames,
  required double legAmplitudeDegrees,
}) {
  final out = StringBuffer()
    ..writeln('HIERARCHY')
    ..writeln('ROOT ${_rig[0].name}')
    ..writeln('{');
  void writeJoint(int index, String indent) {
    final joint = _rig[index];
    final offset = joint.localTranslation;
    if (joint.parent == null) {
      out
        ..writeln('${indent}OFFSET ${offset[0]} ${offset[1]} ${offset[2]}')
        ..writeln(
          '${indent}CHANNELS 6 Xposition Yposition Zposition Zrotation Xrotation Yrotation',
        );
    } else {
      out
        ..writeln('${indent}JOINT ${joint.name}')
        ..writeln('$indent{')
        ..writeln('$indent  OFFSET ${offset[0]} ${offset[1]} ${offset[2]}')
        ..writeln('$indent  CHANNELS 3 Zrotation Xrotation Yrotation');
    }
    for (var child = 0; child < _rig.length; child++) {
      if (_rig[child].parent != index) continue;
      writeJoint(child, joint.parent == null ? '$indent  ' : '$indent  ');
    }
    if (joint.parent != null) {
      out.writeln('$indent}');
    }
  }

  writeJoint(0, '  ');
  out
    ..writeln('}')
    ..writeln('MOTION')
    ..writeln('Frames: $frames')
    ..writeln('Frame Time: 0.033333');
  final nonRoot = _rig.length - 1;
  for (var f = 0; f < frames; f++) {
    final t = frames == 1 ? 0.0 : f / (frames - 1) * duration;
    final phase = 2 * math.pi * t / duration;
    final leftLeg = legAmplitudeDegrees * math.cos(phase);
    final rightLeg = -legAmplitudeDegrees * math.cos(phase);
    final values = <double>[
      0.0,
      1.0 + 0.02 * math.sin(phase),
      0.0,
      0.0,
      0.0,
      0.0,
    ];
    for (var j = 1; j < _rig.length; j++) {
      final name = _rig[j].name;
      final xRotation = switch (name) {
        'LeftUpperLeg' => leftLeg,
        'RightUpperLeg' => rightLeg,
        _ => 0.0,
      };
      // Channel order: Zrotation Xrotation Yrotation (degrees).
      values.addAll(<double>[0.0, xRotation, 0.0]);
    }
    assert(nonRoot * 3 + 6 == values.length);
    out.writeln(values.map((v) => v.toStringAsFixed(4)).join(' '));
  }
  return out.toString();
}

void main() {
  final root = Directory('test/import/e2e/fixtures');
  if (root.existsSync()) {
    // Keep the Blender-generated FBX fixture subtree intact.
    for (final entity in root.listSync()) {
      final name = entity.path.split('/').last;
      if (name == 'fbx') continue;
      entity.deleteSync(recursive: true);
    }
  }
  root.createSync(recursive: true);

  final outputs = <String, List<int>>{};
  outputs['e2e_character.glb'] = _buildAnimationGlb(
    takes: const <_TakeSpec>[],
    includeCharacter: true,
    includeRigNodes: true,
  );
  outputs['e2e_character_rest_shift.glb'] = _buildAnimationGlb(
    takes: const <_TakeSpec>[],
    includeCharacter: true,
    includeRigNodes: true,
    hipsY: 1.125,
  );
  outputs['motions/walk.glb'] = _buildAnimationGlb(
    takes: <_TakeSpec>[_walkTake()],
    includeCharacter: false,
    includeRigNodes: true,
  );
  outputs['motions/run.glb'] = _buildAnimationGlb(
    takes: <_TakeSpec>[_runTake()],
    includeCharacter: false,
    includeRigNodes: true,
  );
  outputs['motions/idle.glb'] = _buildAnimationGlb(
    takes: <_TakeSpec>[_idleTake()],
    includeCharacter: false,
    includeRigNodes: true,
  );
  outputs['extras/jump.glb'] = _buildAnimationGlb(
    takes: <_TakeSpec>[_jumpTake()],
    includeCharacter: false,
    includeRigNodes: true,
  );
  outputs['multi_take.glb'] = _buildAnimationGlb(
    takes: <_TakeSpec>[_stepTake(), _waveTake()],
    includeCharacter: false,
    includeRigNodes: true,
  );
  // Alternative multi-take fixtures: one changes only the `step` take, the
  // other changes only the shared reference skeleton rest height.
  outputs['extras/multi_take_step_changed.glb'] = _buildAnimationGlb(
    takes: <_TakeSpec>[_stepTake(xAmplitude: 0.04), _waveTake()],
    includeCharacter: false,
    includeRigNodes: true,
  );
  outputs['extras/multi_take_ref_shift.glb'] = _buildAnimationGlb(
    takes: <_TakeSpec>[_stepTake(), _waveTake()],
    includeCharacter: false,
    includeRigNodes: true,
    hipsY: 1.125,
  );
  final batchTakes = <_TakeSpec>[for (var i = 0; i < 500; i++) _batchTake(i)];
  outputs['batch_500.glb'] = _buildAnimationGlb(
    takes: batchTakes,
    includeCharacter: false,
    includeRigNodes: true,
  );

  // External glTF: reuse a GlbBuilder run to obtain matching binary bytes.
  final extBuilder = GlbBuilder();
  final extTake = _stepTake();
  final extSamplers = <Map<String, Object?>>[];
  final extChannels = <Map<String, Object?>>[];
  for (final track in extTake.tracks) {
    final input = extBuilder.addAnimationInput(track.times);
    final output = extBuilder.addFloatAccessor(
      track.values,
      type: track.path == 'rotation' ? 'VEC4' : 'VEC3',
      count: track.times.length,
    );
    extSamplers.add(<String, Object?>{
      'input': input,
      'output': output,
      'interpolation': 'LINEAR',
    });
    extChannels.add(<String, Object?>{
      'sampler': extSamplers.length - 1,
      'target': <String, Object?>{
        'node': _jointIndex[track.joint],
        'path': track.path,
      },
    });
  }
  final extWorld = _restWorldPositions();
  final extIbm = <double>[];
  for (var i = 0; i < _rig.length; i++) {
    extIbm.addAll(<double>[
      1,
      0,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      0,
      1,
      0,
      -extWorld[i * 3],
      -extWorld[i * 3 + 1],
      -extWorld[i * 3 + 2],
      1,
    ]);
  }
  final extIbmAccessor = extBuilder.addMat4Accessor(extIbm);
  final extGlb = extBuilder.build(<String, Object?>{
    'asset': <String, Object?>{'version': '2.0', 'generator': _generator},
  });
  final binChunk = _extractBinChunk(extGlb);
  final gltfJson = <String, Object?>{
    'asset': <String, Object?>{'version': '2.0', 'generator': _generator},
    'scene': 0,
    'scenes': <Object?>[
      <String, Object?>{
        'nodes': <int>[0],
      },
    ],
    'nodes': _rigNodes(),
    'buffers': <Object?>[
      <String, Object?>{'uri': 'step.bin', 'byteLength': binChunk.length},
    ],
    'bufferViews': extBuilder.bufferViews,
    'accessors': extBuilder.accessors,
    'skins': <Object?>[
      <String, Object?>{
        'name': 'E2EReferenceRig',
        'skeleton': 0,
        'joints': <int>[for (var i = 0; i < _rig.length; i++) i],
        'inverseBindMatrices': extIbmAccessor,
      },
    ],
    'animations': <Object?>[
      <String, Object?>{
        'name': 'step_external',
        'samplers': extSamplers,
        'channels': extChannels,
      },
    ],
  };
  outputs['external_gltf/step.gltf'] = utf8.encode(
    const JsonEncoder.withIndent('  ').convert(gltfJson),
  );
  outputs['external_gltf/step.bin'] = binChunk;

  outputs['bvh/walk.bvh'] = utf8.encode(
    _bvh(duration: 1.0, frames: 31, legAmplitudeDegrees: 25),
  );
  outputs['bvh/run.bvh'] = utf8.encode(
    _bvh(duration: 0.6, frames: 19, legAmplitudeDegrees: 40),
  );

  for (final entry in outputs.entries) {
    final file = File('${root.path}/${entry.key}');
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(entry.value, flush: true);
  }

  // Manifest with provenance, axes, units, fps, duration, joints and hashes.
  final manifest = <String, Object?>{
    'generator': _generator,
    'rights': 'CC0-1.0 (authored synthetic data, no third-party assets)',
    'basis': <String, Object?>{
      'rightAxis': '+X',
      'upAxis': '+Y',
      'forwardAxis': '-Z',
      'rightHanded': true,
      'unitScaleMetres': 1.0,
    },
    'joints': _rig.map((j) => j.name).toList(),
    'jointRestWorld': <String, Object?>{},
    'files': <String, Object?>{},
  };
  final world = _restWorldPositions();
  for (var i = 0; i < _rig.length; i++) {
    (manifest['jointRestWorld']! as Map<String, Object?>)[_rig[i].name] =
        <double>[world[i * 3], world[i * 3 + 1], world[i * 3 + 2]];
  }
  final fileRecords = <String, Object?>{
    'e2e_character.glb': <String, Object?>{
      'kind': 'skinned character',
      'format': 'glb',
      'joints': _rig.length,
      'takes': <String>[],
    },
    'e2e_character_rest_shift.glb': <String, Object?>{
      'kind': 'skinned character with shifted Hips rest height (1.125 m)',
      'format': 'glb',
      'joints': _rig.length,
      'takes': <String>[],
    },
    'motions/walk.glb': <String, Object?>{
      'kind': 'animation-only',
      'format': 'glb',
      'fps': 10,
      'duration': 1.0,
      'takes': <String>['walk'],
    },
    'motions/run.glb': <String, Object?>{
      'kind': 'animation-only',
      'format': 'glb',
      'fps': 10,
      'duration': 0.6,
      'takes': <String>['run'],
    },
    'motions/idle.glb': <String, Object?>{
      'kind': 'animation-only',
      'format': 'glb',
      'fps': 10,
      'duration': 1.5,
      'takes': <String>['idle'],
    },
    'extras/jump.glb': <String, Object?>{
      'kind': 'animation-only (added later)',
      'format': 'glb',
      'fps': 10,
      'duration': 1.0,
      'takes': <String>['jump'],
    },
    'multi_take.glb': <String, Object?>{
      'kind': 'multi-take',
      'format': 'glb',
      'fps': 10,
      'takes': <String>['step', 'wave'],
      'durations': <String, double>{'step': 0.8, 'wave': 1.2},
    },
    'extras/multi_take_step_changed.glb': <String, Object?>{
      'kind': 'multi-take with only the step take modified',
      'format': 'glb',
      'fps': 10,
      'takes': <String>['step', 'wave'],
    },
    'extras/multi_take_ref_shift.glb': <String, Object?>{
      'kind': 'multi-take with shared reference skeleton Hips rest shifted',
      'format': 'glb',
      'fps': 10,
      'takes': <String>['step', 'wave'],
    },
    'external_gltf/step.gltf': <String, Object?>{
      'kind': 'external glTF 2.0 with step.bin',
      'format': 'gltf',
      'fps': 10,
      'duration': 0.8,
      'takes': <String>['step_external'],
    },
    'bvh/walk.bvh': <String, Object?>{
      'kind': 'BVH motion',
      'format': 'bvh',
      'fps': 30,
      'frames': 31,
      'duration': 1.0,
    },
    'bvh/run.bvh': <String, Object?>{
      'kind': 'BVH motion',
      'format': 'bvh',
      'fps': 30,
      'frames': 19,
      'duration': 0.6,
    },
    'batch_500.glb': <String, Object?>{
      'kind': '500-take batch source',
      'format': 'glb',
      'takes': 500,
      'duration': 0.2,
    },
  };
  fileRecords['external_gltf/step.bin'] = <String, Object?>{
    'kind': 'external glTF binary buffer referenced by step.gltf',
    'format': 'bin',
  };
  for (final entry in outputs.entries) {
    (fileRecords[entry.key]! as Map<String, Object?>)['byteLength'] =
        entry.value.length;
    (fileRecords[entry.key]! as Map<String, Object?>)['sha256'] =
        motionSha256Hex(entry.value);
  }
  manifest['files'] = fileRecords;
  File('${root.path}/manifest.json').writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(manifest)}\n',
  );
  stdout.writeln('Wrote ${outputs.length} fixture files to ${root.path}');
}

List<int> _extractBinChunk(Uint8List glb) {
  final view = ByteData.sublistView(glb);
  final jsonLength = view.getUint32(12, Endian.little);
  final binLengthOffset = 12 + 8 + jsonLength;
  final binOffset = binLengthOffset + 8;
  final binLength = view.getUint32(binLengthOffset, Endian.little);
  return Uint8List.sublistView(glb, binOffset, binOffset + binLength);
}
