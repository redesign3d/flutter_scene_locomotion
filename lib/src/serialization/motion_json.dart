import 'dart:convert';

import 'motion_diagnostics.dart';
import 'motion_limits.dart';

/// Validates that [value] is JSON-compatible and finite, throwing a structured
/// format error at [fieldPath] otherwise.
void validateMotionJsonValue(
  Object? value, {
  required String fieldPath,
  int depth = 0,
  String? resourceId,
}) {
  if (depth > motionMaxMetadataDepth) {
    throwMotionFormatError(
      'motion.metadata_too_deep',
      'JSON metadata exceeds nesting depth $motionMaxMetadataDepth',
      fieldPath: fieldPath,
      resourceId: resourceId,
    );
  }
  if (value == null || value is bool || value is String) {
    return;
  }
  if (value is int) {
    return;
  }
  if (value is double) {
    if (!value.isFinite) {
      throwMotionFormatError(
        'motion.non_finite',
        'Non-finite number is not valid JSON metadata',
        fieldPath: fieldPath,
        resourceId: resourceId,
      );
    }
    return;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i++) {
      validateMotionJsonValue(
        value[i],
        fieldPath: '$fieldPath[$i]',
        depth: depth + 1,
        resourceId: resourceId,
      );
    }
    return;
  }
  if (value is Map) {
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is! String) {
        throwMotionFormatError(
          'motion.invalid_metadata',
          'JSON metadata object keys must be strings',
          fieldPath: fieldPath,
          resourceId: resourceId,
        );
      }
      validateMotionJsonValue(
        entry.value,
        fieldPath: '$fieldPath.$key',
        depth: depth + 1,
        resourceId: resourceId,
      );
    }
    return;
  }
  throwMotionFormatError(
    'motion.invalid_metadata',
    'Unsupported metadata value of type ${value.runtimeType}',
    fieldPath: fieldPath,
    resourceId: resourceId,
  );
}

Object? _canonicalize(Object? value) {
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return <String, Object?>{
      for (final key in keys) key: _canonicalize(value[key]),
    };
  }
  if (value is List) {
    return <Object?>[for (final item in value) _canonicalize(item)];
  }
  return value;
}

/// Validates and recursively sorts object keys so equal metadata yields equal
/// bytes.
Object? canonicalMotionJsonValue(
  Object? value, {
  String fieldPath = r'$',
  String? resourceId,
}) {
  validateMotionJsonValue(value, fieldPath: fieldPath, resourceId: resourceId);
  return _canonicalize(value);
}

/// Deterministic compact JSON: object keys sorted recursively, no whitespace.
String canonicalMotionJsonEncode(
  Object? value, {
  String fieldPath = r'$',
  String? resourceId,
}) {
  return jsonEncode(
    canonicalMotionJsonValue(
      value,
      fieldPath: fieldPath,
      resourceId: resourceId,
    ),
  );
}

/// Parses UTF-8 JSON strictly and returns the decoded value.
Object? decodeMotionJsonString(
  String source, {
  String code = 'motion.invalid_json',
  String fieldPath = r'$',
  String? resourceId,
  String? remediation,
}) {
  try {
    return jsonDecode(source);
  } on FormatException catch (error) {
    throwMotionFormatError(
      code,
      'Invalid JSON: ${error.message}',
      fieldPath: fieldPath,
      resourceId: resourceId,
      remediation: remediation,
    );
  }
}

/// Freeze validated JSON before sharing it between library clients.
/// Wrapping just the outer map would leave tags, aliases and marker data
/// mutable through another lease.
Map<String, Object?> freezeMotionMetadata(Map<String, Object?> value) =>
    Map<String, Object?>.unmodifiable({
      for (final entry in value.entries) entry.key: _freezeValue(entry.value),
    });

Object? _freezeValue(Object? value) {
  if (value is List) return List<Object?>.unmodifiable(value.map(_freezeValue));
  if (value is Map) return freezeMotionMetadata(value.cast<String, Object?>());
  return value;
}
