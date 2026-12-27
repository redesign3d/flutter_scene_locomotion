import 'dart:convert';
import 'dart:js_interop';

import 'trials.dart';

@JS('receiveProfile')
external void _receive(JSString result);
Future<void> main() async {
  try {
    final results = await profile(
      bounded: const bool.fromEnvironment('bounded'),
    );
    _receive(jsonEncode(results).toJS);
  } catch (e, s) {
    _receive(jsonEncode({'error': '$e\n$s'}).toJS);
  }
}
