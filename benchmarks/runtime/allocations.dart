import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:isolate';
import 'workload.dart';

/// Local VM only. Sample the workload isolate, without including application
/// paths, VM service URLs, credentials or other isolates in the report.
Future<void> main() async {
  final uri = (await Service.getInfo()).serverUri;
  if (uri == null) throw StateError('Start Dart with --enable-vm-service=0');
  final client = HttpClient();
  try {
    Future<List> profile({bool reset = false}) async {
      final endpoint = uri
          .resolve('getAllocationProfile')
          .replace(
            queryParameters: {
              'isolateId': Service.getIsolateId(Isolate.current)!,
              if (reset) 'reset': 'true',
            },
          );
      final response = await (await client.getUrl(endpoint)).close();
      final data = jsonDecode(await response.transform(utf8.decoder).join());
      if (data['result'] == null) throw StateError(data['error'].toString());
      return data['result']['members'];
    }

    final library = await Corpus(makeRig(65), 5).open(5),
        actor = Playback(library, 3);
    for (int i = 0; i < 600; i++) {
      actor.advance();
    }
    await profile(reset: true);
    final baseline = {
      for (final row in await profile()) row['class']['id']: row,
    };
    for (int i = 0; i < 600; i++) {
      actor.advance();
    }
    final types = await profile(), classes = <String, Object>{};
    for (final entry in types) {
      final name = entry['class']['name'];
      if (const [
        'PoseBuffer',
        'ClipSampler',
        'V3',
        'Placement',
        'Rotation',
        '_RollbackPose',
        '_Float64List',
        '_State',
        'InspectionFrame',
        'InertialDecay',
        '_Map',
        '_GrowableList',
      ].contains(name)) {
        final start = baseline[entry['class']['id']];
        classes[name] = {
          'start': start?['instancesAccumulated'] ?? 0,
          'end': entry['instancesAccumulated'],
          'instances':
              entry['instancesAccumulated'] -
              (start?['instancesAccumulated'] ?? 0),
          'bytes': entry['accumulatedSize'] - (start?['accumulatedSize'] ?? 0),
        };
      }
    }
    actor.dispose();
    library.close();
    stdout.writeln(jsonEncode({'frames': 600, 'classes': classes}));
  } finally {
    client.close(force: true);
  }
}
