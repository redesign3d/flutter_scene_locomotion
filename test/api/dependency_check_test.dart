import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

final RegExp _directivePattern = RegExp(
  r'''^[ \t]*(import|export|part)[ \t]+['"]([^'"]+)['"]''',
  multiLine: true,
);

const Set<String> _portableDartLibraries = <String>{
  'dart:core',
  'dart:async',
  'dart:math',
  'dart:typed_data',
  'dart:convert',
  'dart:collection',
};

const Set<String> _allowedRuntimePackages = <String>{
  'flutter_scene_locomotion',
  'flutter',
  'flutter_scene',
};

const List<String> _forbiddenCrossCheckoutTokens = <String>[
  'flutter_scene_lightveil',
  'flutter_scene_locomotion_contract',
];

String? _normalize(String path) {
  final parts = <String>[];
  for (final part in path.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (parts.isEmpty) return null;
      parts.removeLast();
    } else {
      parts.add(part);
    }
  }
  return parts.join('/');
}

String _join(String baseDir, String relative) =>
    baseDir.isEmpty ? relative : '$baseDir/$relative';

bool _isPortablePath(String path) {
  if (path.startsWith('lib/src/core/')) return true;
  if (path.startsWith('lib/src/skeleton/')) return true;
  if (path.startsWith('lib/src/serialization/')) return true;
  for (final dir in [
    'animation',
    'controllers',
    'ik',
    'physics',
    'motion_matching',
    'motion_warping',
    'retargeting',
    'root_motion',
    'graph',
    'montage',
    'events',
    'state_machine',
    'blend_spaces',
  ]) {
    if (path.startsWith('lib/src/$dir/')) return true;
  }
  return false;
}

bool _isPortableTarget(String path) => _isPortablePath(path);

List<({String directive, String uri})> _directives(String source) {
  return _directivePattern.allMatches(source).map((match) {
    return (directive: match.group(1)!, uri: match.group(2)!);
  }).toList();
}

/// Structural import-boundary check for one package source file.
///
/// Returns human-readable violations; an empty list means the file satisfies
/// the boundary rules. [verifyTargets] additionally requires package-relative
/// targets to exist on disk.
List<String> checkSource(
  String relativePath,
  String source, {
  bool verifyTargets = false,
}) {
  final violations = <String>[];
  final portable = _isPortablePath(relativePath);
  final baseDir = relativePath.contains('/')
      ? relativePath.substring(0, relativePath.lastIndexOf('/'))
      : '';

  for (final entry in _directives(source)) {
    final uri = entry.uri;
    for (final token in _forbiddenCrossCheckoutTokens) {
      if (uri.contains(token)) {
        violations.add(
          '$relativePath: ${entry.directive} "$uri" references another checkout',
        );
      }
    }
    if (uri.startsWith('file://') || uri.startsWith('/')) {
      violations.add('$relativePath: absolute import "$uri" is forbidden');
      continue;
    }
    if (uri.startsWith('dart:')) {
      if (portable && !_portableDartLibraries.contains(uri)) {
        violations.add('$relativePath: portable core cannot import "$uri"');
      }
      continue;
    }
    if (uri.startsWith('package:')) {
      final rest = uri.substring('package:'.length);
      final slash = rest.indexOf('/');
      final package = slash == -1 ? rest : rest.substring(0, slash);
      if (!_allowedRuntimePackages.contains(package)) {
        violations.add(
          '$relativePath: package "$package" is not an allowed runtime '
          'dependency ("$uri")',
        );
        continue;
      }
      if (rest.startsWith('flutter_scene/src/')) {
        violations.add('$relativePath: import "$uri" reaches engine internals');
        continue;
      }
      if (rest.startsWith('flutter/src/')) {
        violations.add(
          '$relativePath: import "$uri" reaches Flutter framework internals',
        );
        continue;
      }
      if (package != 'flutter_scene_locomotion') {
        if (portable) {
          violations.add('$relativePath: portable core cannot import "$uri"');
        }
        continue;
      }
      final target =
          'lib/${rest.substring('flutter_scene_locomotion/'.length)}';
      final targetName = rest.substring('flutter_scene_locomotion/'.length);
      if (targetName.startsWith('src/import/') ||
          targetName.startsWith('import/') ||
          targetName.startsWith('src/blender/') ||
          targetName.startsWith('bin/')) {
        violations.add(
          '$relativePath: runtime library cannot import authoring/CLI code '
          '"$uri"',
        );
      }
      if (portable && !_isPortableTarget(target)) {
        violations.add(
          '$relativePath: portable core cannot depend on non-portable '
          'library "$target"',
        );
      }
      if (verifyTargets && !File(target).existsSync()) {
        violations.add('$relativePath: missing import target "$target"');
      }
      continue;
    }
    // Relative import.
    if (uri.contains('://')) {
      violations.add('$relativePath: unsupported URI scheme "$uri"');
      continue;
    }
    final resolved = _normalize(_join(baseDir, uri));
    if (resolved == null || !resolved.startsWith('lib/')) {
      violations.add('$relativePath: relative import "$uri" escapes lib/');
      continue;
    }
    if (portable && !_isPortableTarget(resolved)) {
      violations.add(
        '$relativePath: portable core cannot depend on non-portable library '
        '"$resolved"',
      );
    }
    if (verifyTargets && !File(resolved).existsSync()) {
      violations.add('$relativePath: missing import target "$resolved"');
    }
  }
  return violations;
}

/// Transitive runtime graph reachable from `lib/flutter_scene_locomotion.dart`.
Set<String> reachableFromBarrel() {
  final start = File('lib/flutter_scene_locomotion.dart');
  final seen = <String>{};
  final queue = <String>['lib/flutter_scene_locomotion.dart'];
  while (queue.isNotEmpty) {
    final path = queue.removeLast();
    if (!seen.add(path)) continue;
    final source = File(path).readAsStringSync();
    final baseDir = path.substring(0, path.lastIndexOf('/'));
    for (final entry in _directives(source)) {
      final uri = entry.uri;
      String? target;
      if (uri.startsWith('package:flutter_scene_locomotion/')) {
        target =
            'lib/${uri.substring('package:flutter_scene_locomotion/'.length)}';
      } else if (!uri.contains(':')) {
        target = _normalize(_join(baseDir, uri));
      }
      if (target == null || !target.startsWith('lib/')) continue;
      if (File(target).existsSync()) {
        queue.add(target);
      } else {
        throw StateError('Missing reachable target $target from $path');
      }
    }
  }
  expect(start.existsSync(), isTrue);
  return seen;
}

List<String> _filesUnder(String directory) {
  return Directory(directory)
      .listSync(recursive: true)
      .whereType<File>()
      .map((file) => file.path.replaceAll('\\', '/'))
      .where((path) => path.endsWith('.dart'))
      .toList()
    ..sort();
}

Map<String, String> _pubspecDirectDependencies(String pubspec) {
  final lines = pubspec.split('\n');
  final deps = <String, String>{};
  var section = '';
  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    if (!line.startsWith(' ') && trimmed.endsWith(':')) {
      section = trimmed.substring(0, trimmed.length - 1);
      continue;
    }
    if (section == 'dependencies' &&
        line.startsWith('  ') &&
        !line.startsWith('    ')) {
      final match = RegExp(r'^  ([A-Za-z0-9_]+):\s*(.*)$').firstMatch(line);
      if (match != null) {
        deps[match.group(1)!] = match.group(2)!;
      }
    }
  }
  return deps;
}

void main() {
  group('dependency boundary scanner', () {
    test('rejects engine internals, other checkouts and escapes', () {
      expect(
        checkSource(
          'lib/src/core/fake.dart',
          "import 'package:flutter_scene/src/core/scene.dart';",
        ),
        contains(contains('engine internals')),
      );
      expect(
        checkSource(
          'lib/src/core/fake.dart',
          "import 'package:flutter/src/widgets/framework.dart';",
        ),
        contains(contains('Flutter framework internals')),
      );
      expect(
        checkSource(
          'lib/src/core/fake.dart',
          "import 'package:flutter_scene_lightveil/player.dart';",
        ),
        contains(contains('not an allowed runtime dependency')),
      );
      expect(
        checkSource(
          'lib/src/core/fake.dart',
          "import '/Users/simon/development/flutter_scene_lightveil/lib/x.dart';",
        ),
        contains(contains('absolute import')),
      );
      expect(
        checkSource(
          'lib/src/core/fake.dart',
          "import '../../../flutter_scene_lightveil/lib/x.dart';",
        ),
        contains(contains('escapes lib/')),
      );
    });

    test('rejects non-portable imports from portable core', () {
      for (final line in <String>[
        "import 'dart:io';",
        "import 'dart:ui';",
        "import 'package:flutter/widgets.dart';",
        "import 'package:flutter_scene/scene.dart';",
        "import 'package:flutter_scene_locomotion/src/flutter_scene/asset_source.dart';",
      ]) {
        expect(
          checkSource('lib/src/core/fake.dart', line),
          isNotEmpty,
          reason: line,
        );
      }
      expect(
        checkSource(
          'lib/src/core/fake.dart',
          "import 'dart:math';\nimport '../skeleton/skeleton_definition.dart';\n"
              "import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';",
        ),
        isEmpty,
      );
    });
  });

  group('repository import graph', () {
    test('all lib sources respect the allowed import graph', () {
      final violations = <String>[];
      for (final path in _filesUnder('lib')) {
        final source = File(path).readAsStringSync();
        violations.addAll(checkSource(path, source, verifyTargets: true));
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    });

    test('runtime barrel does not transitively import IO or process code', () {
      final reachable = reachableFromBarrel();
      expect(reachable, contains('lib/flutter_scene_locomotion.dart'));
      expect(reachable, contains('lib/src/core/diagnostics.dart'));
      expect(reachable, contains('lib/src/core/lifecycle.dart'));

      final violations = <String>[];
      for (final path in reachable) {
        final source = File(path).readAsStringSync();
        for (final entry in _directives(source)) {
          if (entry.uri == 'dart:io' ||
              entry.uri == 'dart:ffi' ||
              entry.uri.startsWith('dart:io/') ||
              entry.uri.startsWith('dart:ffi/')) {
            violations.add('$path: runtime imports "${entry.uri}"');
          }
        }
        if (RegExp(r'Process\.(start|run|runSync)\s*\(').hasMatch(source)) {
          violations.add('$path: runtime references a desktop process runner');
        }
        if (path.startsWith('lib/src/import/') ||
            path.startsWith('lib/src/blender/') ||
            path.contains('/bin/')) {
          violations.add('$path: authoring/CLI code is reachable from barrel');
        }
      }
      expect(violations, isEmpty, reason: violations.join('\n'));
    });

    test('public consumer test imports only the public barrel', () {
      final source = File(
        'test/api/public_surface_test.dart',
      ).readAsStringSync();
      final packageImports = _directives(source)
          .where((entry) => entry.directive == 'import')
          .map((entry) => entry.uri)
          .where((uri) => uri.startsWith('package:'))
          .toSet();
      expect(packageImports, <String>{
        'package:flutter_test/flutter_test.dart',
        'package:flutter_scene_locomotion/flutter_scene_locomotion.dart',
      });
      final dartImports = _directives(source)
          .where((entry) => entry.directive == 'import')
          .map((entry) => entry.uri)
          .where((uri) => uri.startsWith('dart:'))
          .toSet();
      expect(dartImports, <String>{'dart:convert', 'dart:typed_data'});
    });

    test('direct dependencies cover lib imports and stay local', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final deps = _pubspecDirectDependencies(pubspec);
      expect(deps.keys, containsAll(<String>['flutter_scene', 'flutter']));
      expect(pubspec, isNot(contains('dependency_overrides')));
      expect(pubspec, isNot(contains('path:')));
      expect(pubspec, isNot(contains('git:')));
      for (final token in _forbiddenCrossCheckoutTokens) {
        expect(pubspec, isNot(contains(token)));
      }

      final importedPackages = <String>{};
      for (final path in _filesUnder('lib')) {
        final source = File(path).readAsStringSync();
        for (final entry in _directives(source)) {
          if (!entry.uri.startsWith('package:')) continue;
          final rest = entry.uri.substring('package:'.length);
          final slash = rest.indexOf('/');
          final package = slash == -1 ? rest : rest.substring(0, slash);
          if (package != 'flutter_scene_locomotion')
            importedPackages.add(package);
        }
      }
      for (final package in importedPackages) {
        expect(
          deps.keys,
          contains(package),
          reason: 'lib imports package:$package without a direct dependency',
        );
      }
    });
  });
}
