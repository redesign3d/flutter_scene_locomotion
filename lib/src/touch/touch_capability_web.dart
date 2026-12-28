import 'dart:js_interop';

@JS('navigator.maxTouchPoints')
external JSNumber? get _maxTouchPoints;

bool get browserHasTouch => (_maxTouchPoints?.toDartDouble ?? 0) > 0;
