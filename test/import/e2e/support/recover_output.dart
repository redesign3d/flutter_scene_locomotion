/// Prints the production `ImportStaging.recover` action for an output
/// directory, used by verification evidence runs.
library;

import 'dart:io';

import 'package:flutter_scene_locomotion/src/import/import_cache.dart';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run recover_output.dart OUTPUT_DIR');
    exit(2);
  }
  final action = ImportStaging.recover(args.first);
  stdout.writeln('recover:${action.name}');
}
