import 'dart:convert';
import 'dart:io';
import 'trials.dart';

Future<void> main(List<String> args) async {
  final results = await profile(bounded: args.contains('--bounded'));
  stdout.writeln(
    jsonEncode({'peakProcessBytes': ProcessInfo.maxRss, ...results}),
  );
}
