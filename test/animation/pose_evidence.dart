/// Reproducible evidence generator for SL-004.
///
/// Run from the repository root with:
///   fvm dart run test/animation/pose_evidence.dart
/// which prints deterministic JSON to stdout (safe to hash/commit as an
/// artifact). Pass `--allocation-profile` to additionally query Dart VM
/// allocation counters through the VM service; that volatile report is
/// written to stderr so it never changes the deterministic stdout artifact:
///   fvm dart run test/animation/pose_evidence.dart --allocation-profile \
///     > evidence.json 2> allocation-profile.json
///
/// It drives production pose math and pose buffers on the deterministic
/// fixtures in `pose_fixtures.dart` and compares them to the independent
/// double-precision reference in `pose_reference.dart`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io' as io;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/src/animation/pose_buffer.dart';
import 'package:flutter_scene_locomotion/src/animation/pose_math.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

import 'pose_fixtures.dart';
import 'pose_reference.dart';

Map<String, double> _errorsAgainstReference(
  PoseBuffer actual,
  SkeletonDefinition skeleton,
  List<List<double>> refMats,
) {
  var worstT = 0.0;
  var worstAng = 0.0;
  var worstScale = 0.0;
  var worstNorm = 0.0;
  for (var j = 0; j < skeleton.jointCount; j++) {
    final ref = refDecompose(refMats[j]);
    final t = refDistance3(
      actual.translations[j * 3],
      actual.translations[j * 3 + 1],
      actual.translations[j * 3 + 2],
      ref.tx,
      ref.ty,
      ref.tz,
    );
    final q = <double>[
      actual.rotations[j * 4],
      actual.rotations[j * 4 + 1],
      actual.rotations[j * 4 + 2],
      actual.rotations[j * 4 + 3],
    ];
    final ang = refAngleDeg(q, <double>[ref.qx, ref.qy, ref.qz, ref.qw]);
    final scale = <double>[
      (actual.scales[j * 3] - ref.sx).abs(),
      (actual.scales[j * 3 + 1] - ref.sy).abs(),
      (actual.scales[j * 3 + 2] - ref.sz).abs(),
    ].reduce(math.max);
    final norm = refQuatNormError(q);
    worstT = math.max(worstT, t);
    worstAng = math.max(worstAng, ang);
    worstScale = math.max(worstScale, scale);
    worstNorm = math.max(worstNorm, norm);
  }
  return <String, double>{
    'worstTranslationMetres': worstT,
    'worstTranslationMillimetres': worstT * 1000,
    'worstAngleDegrees': worstAng,
    'worstScaleError': worstScale,
    'worstQuatNormError': worstNorm,
  };
}

Map<String, double> _errorsLocalRoundTrip(
  PoseBuffer actual,
  PoseBuffer original,
  SkeletonDefinition skeleton,
) {
  var worstT = 0.0;
  var worstAng = 0.0;
  var worstScale = 0.0;
  var worstNorm = 0.0;
  for (var j = 0; j < skeleton.jointCount; j++) {
    final t = refDistance3(
      actual.translations[j * 3],
      actual.translations[j * 3 + 1],
      actual.translations[j * 3 + 2],
      original.translations[j * 3],
      original.translations[j * 3 + 1],
      original.translations[j * 3 + 2],
    );
    final q = <double>[
      actual.rotations[j * 4],
      actual.rotations[j * 4 + 1],
      actual.rotations[j * 4 + 2],
      actual.rotations[j * 4 + 3],
    ];
    final ang = refAngleDeg(q, refRotationOf(original, j));
    final scale = <double>[
      (actual.scales[j * 3] - original.scales[j * 3]).abs(),
      (actual.scales[j * 3 + 1] - original.scales[j * 3 + 1]).abs(),
      (actual.scales[j * 3 + 2] - original.scales[j * 3 + 2]).abs(),
    ].reduce(math.max);
    final norm = refQuatNormError(q);
    worstT = math.max(worstT, t);
    worstAng = math.max(worstAng, ang);
    worstScale = math.max(worstScale, scale);
    worstNorm = math.max(worstNorm, norm);
  }
  return <String, double>{
    'worstTranslationMetres': worstT,
    'worstTranslationMillimetres': worstT * 1000,
    'worstAngleDegrees': worstAng,
    'worstScaleError': worstScale,
    'worstQuatNormError': worstNorm,
  };
}

List<Map<String, Object?>> _perJointRows(
  PoseBuffer component,
  PoseBuffer roundTrip,
  PoseBuffer local,
  SkeletonDefinition skeleton,
  List<List<double>> refMats,
) {
  final rows = <Map<String, Object?>>[];
  for (var j = 0; j < skeleton.jointCount; j++) {
    final ref = refDecompose(refMats[j]);
    final q = <double>[
      component.rotations[j * 4],
      component.rotations[j * 4 + 1],
      component.rotations[j * 4 + 2],
      component.rotations[j * 4 + 3],
    ];
    final rtQ = <double>[
      roundTrip.rotations[j * 4],
      roundTrip.rotations[j * 4 + 1],
      roundTrip.rotations[j * 4 + 2],
      roundTrip.rotations[j * 4 + 3],
    ];
    rows.add(<String, Object?>{
      'joint': skeleton[j].id,
      'depth': j,
      'componentTranslationErrorMm':
          refDistance3(
            component.translations[j * 3],
            component.translations[j * 3 + 1],
            component.translations[j * 3 + 2],
            ref.tx,
            ref.ty,
            ref.tz,
          ) *
          1000,
      'componentAngleErrorDeg': refAngleDeg(q, <double>[
        ref.qx,
        ref.qy,
        ref.qz,
        ref.qw,
      ]),
      'componentScaleError': <double>[
        (component.scales[j * 3] - ref.sx).abs(),
        (component.scales[j * 3 + 1] - ref.sy).abs(),
        (component.scales[j * 3 + 2] - ref.sz).abs(),
      ].reduce(math.max),
      'componentQuatNormError': refQuatNormError(q),
      'roundTripTranslationErrorMm':
          refDistance3(
            roundTrip.translations[j * 3],
            roundTrip.translations[j * 3 + 1],
            roundTrip.translations[j * 3 + 2],
            local.translations[j * 3],
            local.translations[j * 3 + 1],
            local.translations[j * 3 + 2],
          ) *
          1000,
      'roundTripAngleErrorDeg': refAngleDeg(rtQ, refRotationOf(local, j)),
      'roundTripScaleError': <double>[
        (roundTrip.scales[j * 3] - local.scales[j * 3]).abs(),
        (roundTrip.scales[j * 3 + 1] - local.scales[j * 3 + 1]).abs(),
        (roundTrip.scales[j * 3 + 2] - local.scales[j * 3 + 2]).abs(),
      ].reduce(math.max),
      'roundTripQuatNormError': refQuatNormError(rtQ),
      'componentScale': <double>[
        component.scales[j * 3],
        component.scales[j * 3 + 1],
        component.scales[j * 3 + 2],
      ],
    });
  }
  return rows;
}

Map<String, Object?> _captureDiagnostic(void Function() action) {
  try {
    action();
  } on SceneLocomotionException catch (error) {
    return <String, Object?>{
      'thrown': 'SceneLocomotionException',
      'message': error.message,
      'diagnostics': <Object?>[
        for (final diagnostic in error.diagnostics) diagnostic.toJson(),
      ],
    };
  }
  return <String, Object?>{'thrown': null};
}

Future<void> main(List<String> arguments) async {
  final report = <String, Object?>{};

  // ---------------------------------------------------------------------
  // Ten-level chain component round trip.
  // ---------------------------------------------------------------------
  final chain = tenLevelChainSkeleton();
  final chainLocal = PoseBuffer(chain);
  applyVariedLocals(chainLocal);
  final chainRef = refComponentMatrices(chain, chainLocal);
  final chainComponent = PoseBuffer(chain);
  chainLocal.toComponentSpace(chainComponent);
  final chainRoundTrip = PoseBuffer(chain);
  chainComponent.fromComponentSpace(chainRoundTrip);

  report['fixtures'] = <String, Object?>{
    'tenLevelChain': <String, Object?>{
      'joints': chain.jointCount,
      'fingerprint': chain.fingerprint,
    },
    'nonUniformRig': <String, Object?>{
      'joints': nonUniformRigSkeleton().jointCount,
      'fingerprint': nonUniformRigSkeleton().fingerprint,
    },
    'shearRig': <String, Object?>{
      'joints': shearRigSkeleton().jointCount,
      'fingerprint': shearRigSkeleton().fingerprint,
    },
    'branchedRig': <String, Object?>{
      'joints': branchedRigSkeleton().jointCount,
      'fingerprint': branchedRigSkeleton().fingerprint,
    },
  };
  report['tenLevelChain'] = <String, Object?>{
    'bufferBytes': <String, Object?>{
      'poseTotal': chainLocal.byteLength,
      'scratch': chainLocal.scratch.byteLength,
      'scratchComponentMatrices':
          chainLocal.scratch.componentMatrices.lengthInBytes,
      'scratchDecomposedTrs': chainLocal.scratch.decomposedTrs.lengthInBytes,
    },
    'componentErrors': _errorsAgainstReference(chainComponent, chain, chainRef),
    'roundTripErrors': _errorsLocalRoundTrip(chainRoundTrip, chainLocal, chain),
    'joints': _perJointRows(
      chainComponent,
      chainRoundTrip,
      chainLocal,
      chain,
      chainRef,
    ),
    'zeroLengthJoint': <String, Object?>{
      'joint': chain[5].id,
      'localTranslation': <double>[
        chainLocal.translations[5 * 3],
        chainLocal.translations[5 * 3 + 1],
        chainLocal.translations[5 * 3 + 2],
      ],
      'componentTranslation': <double>[
        chainComponent.translations[5 * 3],
        chainComponent.translations[5 * 3 + 1],
        chainComponent.translations[5 * 3 + 2],
      ],
      'parentComponentTranslation': <double>[
        chainComponent.translations[chain[5].parent * 3],
        chainComponent.translations[chain[5].parent * 3 + 1],
        chainComponent.translations[chain[5].parent * 3 + 2],
      ],
    },
  };

  // Rest-pose component space vs skeleton rest-world matrices.
  final rest = PoseBuffer(chain);
  final restRef = refComponentMatrices(chain, rest);
  final restComponent = PoseBuffer(chain);
  rest.toComponentSpace(restComponent);
  var maxRestMatrixDelta = 0.0;
  for (var j = 0; j < chain.jointCount; j++) {
    final restWorld = chain.restWorldMatrix(j);
    final rebuilt = refComposeTrs(
      restComponent.translations[j * 3],
      restComponent.translations[j * 3 + 1],
      restComponent.translations[j * 3 + 2],
      refRotationOf(restComponent, j),
      restComponent.scales[j * 3],
      restComponent.scales[j * 3 + 1],
      restComponent.scales[j * 3 + 2],
    );
    for (var i = 0; i < 16; i++) {
      maxRestMatrixDelta = math.max(
        maxRestMatrixDelta,
        (rebuilt[i] - restWorld[i]).abs(),
      );
    }
  }
  report['restComponentVsSkeletonRestWorld'] = <String, Object?>{
    'maxMatrixElementDelta': maxRestMatrixDelta,
    'componentErrors': _errorsAgainstReference(restComponent, chain, restRef),
  };

  // ---------------------------------------------------------------------
  // Nonuniform scale composition.
  // ---------------------------------------------------------------------
  final nonUniform = nonUniformRigSkeleton();
  final nonUniformLocal = PoseBuffer(nonUniform);
  applyNonUniformLocals(nonUniformLocal);
  final nonUniformRef = refComponentMatrices(nonUniform, nonUniformLocal);
  final nonUniformComponent = PoseBuffer(nonUniform);
  nonUniformLocal.toComponentSpace(nonUniformComponent);
  final nonUniformRoundTrip = PoseBuffer(nonUniform);
  nonUniformComponent.fromComponentSpace(nonUniformRoundTrip);
  final nonUniformRows = <Map<String, Object?>>[];
  for (var j = 0; j < nonUniform.jointCount; j++) {
    final ref = refDecompose(nonUniformRef[j]);
    nonUniformRows.add(<String, Object?>{
      'joint': nonUniform[j].id,
      'referenceScale': <double>[ref.sx, ref.sy, ref.sz],
      'componentScale': <double>[
        nonUniformComponent.scales[j * 3],
        nonUniformComponent.scales[j * 3 + 1],
        nonUniformComponent.scales[j * 3 + 2],
      ],
      'componentTranslationErrorMm':
          refDistance3(
            nonUniformComponent.translations[j * 3],
            nonUniformComponent.translations[j * 3 + 1],
            nonUniformComponent.translations[j * 3 + 2],
            ref.tx,
            ref.ty,
            ref.tz,
          ) *
          1000,
      'componentAngleErrorDeg': refAngleDeg(
        refRotationOf(nonUniformComponent, j),
        <double>[ref.qx, ref.qy, ref.qz, ref.qw],
      ),
    });
  }
  report['nonUniformRig'] = <String, Object?>{
    'componentErrors': _errorsAgainstReference(
      nonUniformComponent,
      nonUniform,
      nonUniformRef,
    ),
    'roundTripErrors': _errorsLocalRoundTrip(
      nonUniformRoundTrip,
      nonUniformLocal,
      nonUniform,
    ),
    'joints': nonUniformRows,
  };

  // ---------------------------------------------------------------------
  // Diagnostics: shear, singular, nonfinite.
  // ---------------------------------------------------------------------
  final shearSkeleton = shearRigSkeleton();
  final shearLocal = PoseBuffer(shearSkeleton);
  applyShearLocals(shearLocal);
  final shearOutput = PoseBuffer(shearSkeleton);
  shearOutput.setJointTRS(0, 9, 8, 7, 0, 0, 0, 1, 3, 3, 3);
  final shearSnap = Float64List.fromList(shearOutput.translations);
  final shearDiag = _captureDiagnostic(
    () => shearLocal.toComponentSpace(shearOutput),
  );
  final shearOutputUnchanged = <bool>[
    for (var i = 0; i < shearSnap.length; i++)
      shearOutput.translations[i] == shearSnap[i],
  ].every((unchanged) => unchanged);

  final shearComponent = PoseBuffer(shearSkeleton);
  shearComponent.setJointTRS(0, 0, 0, 0, 0, 0, 0, 1, 2, 1, 1);
  final shearQ = fixtureAxisAngle(0, 0, 1, math.pi / 6);
  shearComponent.setJointTRS(
    1,
    0.3,
    0.2,
    0.1,
    shearQ[0],
    shearQ[1],
    shearQ[2],
    shearQ[3],
    1,
    1,
    1,
  );
  final reverseShearDiag = _captureDiagnostic(
    () => shearComponent.fromComponentSpace(shearOutput),
  );

  final singularLocal = PoseBuffer(shearSkeleton);
  singularLocal.setJointTRS(0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 1);
  singularLocal.setJointTRS(1, 0.3, 0.2, 0.1, 0, 0, 0, 1, 1, 1, 1);
  final singularDiag = _captureDiagnostic(
    () => singularLocal.toComponentSpace(shearOutput),
  );
  final singularReverseDiag = _captureDiagnostic(
    () => singularLocal.fromComponentSpace(shearOutput),
  );

  final nonFiniteLocal = PoseBuffer(chain);
  applyVariedLocals(nonFiniteLocal);
  nonFiniteLocal.translations[2 * 3 + 1] = double.nan;
  final nonFiniteDiag = _captureDiagnostic(
    () => nonFiniteLocal.toComponentSpace(chainComponent),
  );

  report['diagnostics'] = <String, Object?>{
    'shearForward': shearDiag,
    'shearForwardOutputUnchanged': shearOutputUnchanged,
    'shearReverse': reverseShearDiag,
    'singularForward': singularDiag,
    'singularReverse': singularReverseDiag,
    'nonFiniteForward': nonFiniteDiag,
  };

  // ---------------------------------------------------------------------
  // Quaternion interpolation probes.
  // ---------------------------------------------------------------------
  final q10 = fixtureAxisAngle(1, 0, 0, 10 * math.pi / 180);
  final q20 = fixtureAxisAngle(1, 0, 0, 20 * math.pi / 180);
  final negQ20 = <double>[-q20[0], -q20[1], -q20[2], -q20[3]];
  final positive = quatSlerp(q10, q20, 0.5);
  final flipped = quatSlerp(q10, negQ20, 0.5);
  final tinyAngle = 1e-4 * math.pi / 180;
  final tinyMid = quatSlerp(
    <double>[0, 0, 0, 1],
    fixtureAxisAngle(0, 0, 1, tinyAngle),
    0.5,
  );
  final nearPi = quatSlerp(
    <double>[0, 0, 0, 1],
    fixtureAxisAngle(0, 0, 1, 179.999 * math.pi / 180),
    0.5,
  );
  double quatDelta(List<double> a, List<double> b) {
    final direct = <double>[
      for (var i = 0; i < 4; i++) (a[i] - b[i]).abs(),
    ].reduce(math.max);
    final flipped = <double>[
      for (var i = 0; i < 4; i++) (a[i] + b[i]).abs(),
    ].reduce(math.max);
    return math.min(direct, flipped);
  }

  report['interpolation'] = <String, Object?>{
    'signFlipMidpointComponentDelta': quatDelta(positive, flipped),
    'signFlipMidpointAngleDeg': refAngleDeg(positive, q10),
    'tinyAngleExpected': fixtureAxisAngle(0, 0, 1, tinyAngle * 0.5),
    'tinyAngleActual': List<double>.of(tinyMid),
    'tinyAngleComponentDelta': quatDelta(
      tinyMid,
      fixtureAxisAngle(0, 0, 1, tinyAngle * 0.5),
    ),
    'nearPiExpected': fixtureAxisAngle(0, 0, 1, 179.999 * math.pi / 180 * 0.5),
    'nearPiActual': List<double>.of(nearPi),
    'nearPiComponentDelta': quatDelta(
      nearPi,
      fixtureAxisAngle(0, 0, 1, 179.999 * math.pi / 180 * 0.5),
    ),
  };

  // ---------------------------------------------------------------------
  // Deterministic buffer-identity reuse probe (no VM service involved).
  // ---------------------------------------------------------------------
  const probeIterations = 20000;
  final probe = _ReuseProbe(chain);
  probe.run(probeIterations);
  final identitiesPreserved = probe.identitiesPreserved();
  report['reuse'] = <String, Object?>{
    'iterations': probeIterations,
    'operationsPerIteration': _ReuseProbe.operationsPerIteration,
    'poseConversionsPerIteration': _ReuseProbe.poseConversionsPerIteration,
    'poseConversionsTotal':
        probeIterations * _ReuseProbe.poseConversionsPerIteration,
    'identitiesPreserved': identitiesPreserved,
    'allIdentitiesPreserved': identitiesPreserved.values.every(
      (preserved) => preserved,
    ),
  };

  // Volatile VM-service observation is opt-in and goes to stderr only.
  if (arguments.contains('--allocation-profile')) {
    final allocation = await _collectAllocationProfile(chain);
    io.stderr.writeln(const JsonEncoder.withIndent('  ').convert(allocation));
  }

  // ignore: avoid_print
  print(const JsonEncoder.withIndent('  ').convert(report));
}

/// Reusable probe state for identity-reuse and allocation-counter checks.
final class _ReuseProbe {
  _ReuseProbe(SkeletonDefinition skeleton)
    : local = PoseBuffer(skeleton),
      component = PoseBuffer(skeleton),
      roundTrip = PoseBuffer(skeleton),
      history = PoseHistory(skeleton, capacity: 4) {
    applyVariedLocals(local);
    _initial = <String, Object>{
      'localTranslations': local.translations,
      'localRotations': local.rotations,
      'localScales': local.scales,
      'localAuthored': local.authoredChannels,
      'localScratchMatrices': local.scratch.componentMatrices,
      'localScratchDecomposed': local.scratch.decomposedTrs,
      'componentTranslations': component.translations,
      'componentScratchMatrices': component.scratch.componentMatrices,
      'componentScratchDecomposed': component.scratch.decomposedTrs,
      'roundTripTranslations': roundTrip.translations,
      'roundTripScratchMatrices': roundTrip.scratch.componentMatrices,
      'history0Translations': history[0].translations,
      'history1Translations': history[1].translations,
    };
  }

  static const List<String> operationsPerIteration = <String>[
    'setTranslation',
    'toComponentSpace',
    'fromComponentSpace',
    'PoseHistory.push',
  ];
  static const int poseConversionsPerIteration = 2;

  final PoseBuffer local;
  final PoseBuffer component;
  final PoseBuffer roundTrip;
  final PoseHistory history;
  late final Map<String, Object> _initial;

  void run(int iterations) {
    for (var i = 0; i < iterations; i++) {
      local.setTranslation(9, i * 0.001, -i * 0.002, i * 0.0005);
      local.toComponentSpace(component);
      component.fromComponentSpace(roundTrip);
      history.push(roundTrip);
    }
  }

  Map<String, bool> identitiesPreserved() {
    final current = <String, Object>{
      'localTranslations': local.translations,
      'localRotations': local.rotations,
      'localScales': local.scales,
      'localAuthored': local.authoredChannels,
      'localScratchMatrices': local.scratch.componentMatrices,
      'localScratchDecomposed': local.scratch.decomposedTrs,
      'componentTranslations': component.translations,
      'componentScratchMatrices': component.scratch.componentMatrices,
      'componentScratchDecomposed': component.scratch.decomposedTrs,
      'roundTripTranslations': roundTrip.translations,
      'roundTripScratchMatrices': roundTrip.scratch.componentMatrices,
      'history0Translations': history[0].translations,
      'history1Translations': history[1].translations,
    };
    return <String, bool>{
      for (final key in _initial.keys)
        key: identical(_initial[key], current[key]),
    };
  }
}

/// Volatile VM-service allocation observation (opt-in via `--allocation-profile`).
Future<Map<String, Object?>> _collectAllocationProfile(
  SkeletonDefinition skeleton,
) async {
  const probeIterations = 20000;
  final probe = _ReuseProbe(skeleton);
  final info = await developer.Service.controlWebServer(
    enable: true,
    silenceOutput: true,
  );
  final wsUri = info.serverWebSocketUri;
  if (wsUri == null) {
    return <String, Object?>{
      'available': false,
      'reason': 'VM service websocket unavailable',
    };
  }
  final socket = await io.WebSocket.connect(wsUri.toString());
  var nextId = 0;
  final pending = <int, Completer<Map<String, Object?>>>{};
  socket.listen((dynamic message) {
    final decoded = jsonDecode(message as String) as Map<String, Object?>;
    final id = decoded['id'];
    if (id is String) {
      final intId = int.parse(id);
      pending.remove(intId)?.complete(decoded);
    }
  });
  Future<Map<String, Object?>> call(
    String method,
    Map<String, Object?> params,
  ) {
    final id = nextId++;
    final completer = Completer<Map<String, Object?>>();
    pending[id] = completer;
    socket.add(
      jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': '$id',
        'method': method,
        'params': params,
      }),
    );
    return completer.future;
  }

  final isolateId = developer.Service.getIsolateId(Isolate.current);
  const tracked = <String>[
    '_Float64List',
    'Float64List',
    '_Uint8List',
    'Uint8List',
  ];
  Future<Map<String, int>> counts() async {
    final response = await call('getAllocationProfile', <String, Object?>{
      'isolateId': isolateId,
    });
    final result = response['result'] as Map<String, Object?>?;
    if (result == null) {
      throw StateError('Allocation profile failed: ${response['error']}');
    }
    final members = result['members'] as List<dynamic>? ?? const [];
    final found = <String, int>{};
    for (final member in members) {
      final map = member as Map<String, Object?>;
      final cls = map['class'] as Map<String, Object?>?;
      final name = cls?['name'] as String?;
      if (name != null && tracked.contains(name)) {
        found[name] = map['instancesAccumulated'] as int? ?? -1;
      }
    }
    return found;
  }

  Map<String, int> diff(Map<String, int> after, Map<String, int> before) {
    return <String, int>{
      for (final key in tracked) key: (after[key] ?? 0) - (before[key] ?? 0),
    };
  }

  probe.run(100); // warm up
  final c0 = await counts();
  probe.run(0);
  final c1 = await counts();
  final stopwatch = Stopwatch()..start();
  probe.run(probeIterations);
  stopwatch.stop();
  final c2 = await counts();
  await socket.close();
  return <String, Object?>{
    'note':
        'Volatile VM-service observation; counters and timing vary per run. '
        'This report is written to stderr and is not part of the deterministic '
        'stdout artifact.',
    'available': true,
    'iterations': probeIterations,
    'operationsPerIteration': _ReuseProbe.operationsPerIteration,
    'poseConversionsPerIteration': _ReuseProbe.poseConversionsPerIteration,
    'poseConversionsTotal':
        probeIterations * _ReuseProbe.poseConversionsPerIteration,
    'countersC0': c0,
    'countersC1': c1,
    'countersC2': c2,
    'baselineDelta': diff(c1, c0),
    'measuredDelta': diff(c2, c1),
    'elapsedMilliseconds': stopwatch.elapsedMicroseconds / 1000,
    'identitiesPreserved': probe.identitiesPreserved(),
  };
}
