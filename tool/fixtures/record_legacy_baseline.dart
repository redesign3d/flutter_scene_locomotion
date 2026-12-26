import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../test/legacy/legacy_harness.dart';

/// Records the pre-refactor `LocomotionMixer` baseline trace.
///
/// Run from the repository root:
///   fvm flutter test --no-pub tool/fixtures/record_legacy_baseline.dart
///
/// `flutter_test` is used because the fixture loads through Flutter Scene's
/// public GLB importer. The tool does not run during normal `flutter test`
/// discovery; `test/legacy/legacy_baseline_test.dart` replays the committed
/// trace and fails on any regression.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('record legacy baseline trace', () async {
    final trace = await buildBaselineTrace();
    final file = File(baselineTracePath);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('${jsonEncode(trace)}\n', flush: true);
    final samples = (trace['samples'] as List).length;
    stdout.writeln(
      'Wrote $baselineTracePath ($samples samples, '
      '${file.lengthSync()} bytes)',
    );
  });
}
