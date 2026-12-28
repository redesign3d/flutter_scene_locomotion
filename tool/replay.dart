/// Read an exported timeline locally. Use --graph/--rig/--clip to also replay
/// a portable graph, or AnimationTrace.verify for custom host bindings.
library;

import 'dart:convert';
import 'dart:io';
import 'package:args/args.dart';
import 'package:flutter_scene_locomotion/src/core/lifecycle.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_clip_codec.dart';
import 'package:flutter_scene_locomotion/src/skeleton/skeleton_definition.dart';

GraphData _read(String path) => jsonDecode(File(path).readAsStringSync());

void main(List<String> args) {
  final parser = ArgParser()
    ..addOption('step', help: 'Simulation step')
    ..addOption('event', help: 'Break at the first event with this ID')
    ..addOption(
      'transition',
      help: 'Break at the first winning transition with this ID',
    )
    ..addOption(
      'start',
      help: 'Zero-based first row to inspect',
      defaultsTo: '0',
    )
    ..addOption('graph', help: 'JSON graph for deterministic verification')
    ..addOption('rig', help: 'Matching skeleton JSON')
    ..addMultiOption('clip', help: 'Motion payload file, repeat for each clip')
    ..addMultiOption('database', help: 'MotionMatch binding as NODE=FILE.slp')
    ..addOption('checkpoint', help: 'Checkpoint preceding a partial recording')
    ..addFlag('help', abbr: 'h', negatable: false);
  try {
    final o = parser.parse(args);
    if (o.flag('help') || o.rest.length != 1) {
      stdout.writeln(
        'dart run tool/replay.dart TRACE.json [options]\n${parser.usage}',
      );
      if (!o.flag('help')) exitCode = 64;
      return;
    }
    final trace = AnimationTrace.fromJson(_read(o.rest.single));
    final step = o.option('step'),
        event = o.option('event'),
        edge = o.option('transition');
    final select = step != null || event != null || edge != null;
    final row = trace.find(
      start: int.parse(o.option('start')!),
      event: event,
      transition: edge,
      step: step == null ? null : int.parse(step),
    );
    if (select && row == null) {
      stderr.writeln('No matching breakpoint');
      exitCode = 1;
      return;
    }
    final result = <String, dynamic>{
      'seed': trace.seed,
      'rows': trace.length,
      'pending': trace.waitingFor,
      if (row != null) 'selected': trace[row],
    };
    final graphPath = o.option('graph');
    if (graphPath != null) {
      final rigPath = o.option('rig');
      if (rigPath == null) throw FormatException('Verification needs --rig');
      final rig = SkeletonDefinition.fromJson(_read(rigPath));
      final graph = AnimationGraph.fromJson(_read(graphPath)).compile(
        skeleton: rig,
        clips: [
          for (final path in o.multiOption('clip'))
            MotionClipCodec.decode(File(path).readAsBytesSync(), skeleton: rig),
        ],
      );
      final checkpoint = o.option('checkpoint');
      final difference = trace.verify(
        graph,
        configure: (actor) {
          for (final option in o.multiOption('database')) {
            final split = option.indexOf('=');
            if (split < 1) {
              throw const FormatException('Expected NODE=FILE.slp');
            }
            actor.attachDatabase(
              option.substring(0, split),
              PoseDatabase.decode(
                File(option.substring(split + 1)).readAsBytesSync(),
                skeleton: rig,
              ),
            );
          }
        },
        checkpoint: checkpoint == null ? null : _read(checkpoint),
        throughStep: row == null ? null : trace[row]['step'],
      );
      result['divergence'] = difference?.toString();
      if (difference != null) exitCode = 1;
    }
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(result));
  } catch (e) {
    stderr.writeln(e);
    exitCode = 64;
  }
}
