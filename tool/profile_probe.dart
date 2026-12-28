import 'dart:convert';
import 'dart:io';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

void main(List<String> args) {
  final rows = jsonDecode(File(args[0]).readAsStringSync()) as List;
  final parents = {for (final j in rows) j['name']: j['parent']};
  String path(String name) =>
      parents[name] == null ? name : '${path(parents[name])}/$name';
  final rig = SkeletonDefinition.build(
    joints: [
      for (final j in rows)
        SkeletonJointInput(
          id: j['name'],
          name: j['name'],
          path: path(j['name']),
          parentId: j['parent'],
          restTranslation: List<double>.from(j['position']),
          restRotation: List<double>.from(j['rotation']),
          restScale: List<double>.from(j['scale']),
        ),
    ],
  );
  final h = HumanoidSkeleton.resolve(rig, RigFamily.values.byName(args[1]));
  final report = h.report();
  File('${args[0]}.report.json').writeAsStringSync(jsonEncode(report));
  if (report['capabilities'].values.contains(false)) {
    throw StateError('missing leg or arm');
  }
  for (final side in ['left', 'right']) {
    final chain = h.limb(side);
    final p = h.reference();
    final endpoint = p.frame(chain.last).position;
    final result = solveLimb(
      p,
      chain,
      endpoint + V3.up * .03,
      pole: p.frame(chain[1]).position + V3.forward,
    );
    if (result.error > .005) {
      throw StateError('${args[1]} $side ${result.error}');
    }
  }
  stdout.writeln(
    jsonEncode({
      'family': args[1],
      'count': rig.jointCount,
      'mapped': h.roles.length,
      'capabilities': report['capabilities'],
      'warnings': h.warnings,
    }),
  );
}
