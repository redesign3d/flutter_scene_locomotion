import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
// The consumer depends on this package. A dev dependency back would form a cycle.
// ignore: avoid_relative_lib_imports
import '../../example/lib/scenarios/actions.dart';

void main() {
  test('export public data graph', () {
    final data = makeGraph().toJson();
    File('example/assets/graphs/workshop.json').writeAsStringSync(
      '${const JsonEncoder.withIndent("  ").convert(data)}\n',
    );
  });
}
