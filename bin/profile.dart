import 'dart:convert';
import 'dart:io';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

void main(List<String> args) {
  try {
    if (args.length < 2) {
      throw ArgumentError('profile skeleton.json family [paths.json]');
    }
    final rig = SkeletonDefinition.fromJson(
      jsonDecode(File(args.first).readAsStringSync()),
    );
    final map = args.length > 2
        ? Map<String, String>.from(jsonDecode(File(args[2]).readAsStringSync()))
        : <String, String>{};
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert(
        HumanoidSkeleton.resolve(
          rig,
          RigFamily.values.byName(args[1]),
          overrides: map,
        ).report(),
      ),
    );
  } catch (e) {
    stderr.writeln(
      jsonEncode({
        'error': '$e',
        'patch':
            'Use a canonical role to unique skeleton path map as argument 3.',
      }),
    );
    exitCode = 64;
  }
}
