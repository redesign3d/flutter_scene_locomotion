import 'dart:convert';
import 'dart:io';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

/// Paths in the recipe are relative to the recipe itself.
PoseDatabase bakeRecipe(File recipe) {
  final GraphData options = jsonDecode(recipe.readAsStringSync());
  File input(String path) => File.fromUri(recipe.absolute.uri.resolve(path));
  final rig = SkeletonDefinition.fromJson(
    jsonDecode(input(options['rig']).readAsStringSync()),
  );
  final schema = options['schema'] == null
      ? FeatureSchema()
      : FeatureSchema.fromJson(options['schema']);
  List<PoseWindow> ranges(dynamic rows) => [
    for (final pair in rows ?? [])
      (start: (pair[0] as num).toDouble(), end: (pair[1] as num).toDouble()),
  ];
  final sources = <PoseSource>[];
  for (final entry in options['sources'] as List) {
    final bytes = input(entry['file']).readAsBytesSync();
    final clip = MotionClipCodec.decode(bytes, skeleton: rig);
    final content = MotionClipCodec.inspect(bytes)['contentId'] as String;
    sources.add(
      PoseSource(
        clip,
        contentId: content,
        subset: entry['subset'] ?? 'default',
        tags: Set<String>.from(entry['tags'] ?? []),
        mirrored: entry['mirror'] ?? false,
        asymmetric: entry['asymmetric'] ?? false,
        loop: entry['loop'] ?? true,
        velocity: V3.read(List<num>.from(entry['velocity'] ?? [0, 0, 0])),
        entries: ranges(entry['entry']),
        exits: ranges(entry['exit']),
        before: entry['before'] == null
            ? null
            : MotionClipCodec.decode(
                input(entry['before']).readAsBytesSync(),
                skeleton: rig,
              ),
        after: entry['after'] == null
            ? null
            : MotionClipCodec.decode(
                input(entry['after']).readAsBytesSync(),
                skeleton: rig,
              ),
      ),
    );
  }
  if (sources.isEmpty) throw const FormatException('No motion sources');
  return PoseDatabase.bake(rig, sources, schema: schema);
}

void main(List<String> args) {
  try {
    final PoseDatabase db;
    switch (args) {
      case ['build', final config, final output]:
        db = bakeRecipe(File(config));
        final bytes = db.encode();
        PoseDatabase.decode(bytes);
        File(output).writeAsBytesSync(bytes, flush: true);
      case ['inspect', final path]:
        db = PoseDatabase.decode(File(path).readAsBytesSync());
      case ['validate', final config, final path]:
        final reference = bakeRecipe(File(config));
        db = PoseDatabase.decode(
          File(path).readAsBytesSync(),
          expected: reference.schema,
          revisions: reference.revisions,
        );
        if (reference.fingerprint != db.fingerprint) {
          throw const FormatException('Stale recipe or payload');
        }
      default:
        throw const FormatException(
          'build RECIPE OUT | inspect DATABASE | validate RECIPE DATABASE',
        );
    }
    stdout.writeln(jsonEncode(db.inspect()));
  } catch (error) {
    stderr.writeln(
      jsonEncode({'error': 'pose_database', 'message': error.toString()}),
    );
    exitCode = 65;
  }
}
