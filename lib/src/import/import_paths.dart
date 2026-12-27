/// Small dependency-free path and glob helpers for the authoring import layer.
///
/// `lib/src/import/**` is not allowed to import external packages, so path
/// normalization and traversal checks live here. Paths are normalized to
/// forward slashes; `.` segments are removed and `..` segments are resolved
/// lexically.
library;

import 'dart:io';

/// Returns `true` when [path] is absolute (POSIX root or Windows drive).
bool importIsAbsolutePath(String path) {
  final normalized = path.replaceAll('\\', '/');
  if (normalized.startsWith('/')) return true;
  if (normalized.length >= 3 &&
      normalized[1] == ':' &&
      normalized[2] == '/' &&
      _isAsciiLetter(normalized.codeUnitAt(0))) {
    return true;
  }
  return false;
}

/// Lexically normalizes [path], optionally resolving relative paths against
/// [baseDirectory].
String importNormalizePath(String path, {String? baseDirectory}) {
  var raw = path.replaceAll('\\', '/');
  if (!importIsAbsolutePath(raw) && baseDirectory != null) {
    raw = '${baseDirectory.replaceAll('\\', '/')}/$raw';
  }
  String prefix = '';
  if (raw.startsWith('/')) {
    prefix = '/';
  } else if (raw.length >= 3 &&
      raw[1] == ':' &&
      raw[2] == '/' &&
      _isAsciiLetter(raw.codeUnitAt(0))) {
    prefix = raw.substring(0, 3).toUpperCase();
    raw = raw.substring(3);
  }
  final parts = <String>[];
  for (final part in raw.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (parts.isNotEmpty && parts.last != '..') {
        parts.removeLast();
      } else if (prefix.isEmpty) {
        parts.add('..');
      }
      continue;
    }
    parts.add(part);
  }
  if (prefix == '/') return '/${parts.join('/')}';
  return '$prefix${parts.join('/')}';
}

/// Joins [relative] onto [base] and normalizes the result.
String importJoinPath(String base, String relative) {
  if (importIsAbsolutePath(relative)) return importNormalizePath(relative);
  return importNormalizePath('$base/$relative', baseDirectory: base);
}

/// Last path segment of a normalized path.
String importPathBasename(String path) {
  final normalized = path.replaceAll('\\', '/');
  final trimmed = normalized.endsWith('/') && normalized.length > 1
      ? normalized.substring(0, normalized.length - 1)
      : normalized;
  final index = trimmed.lastIndexOf('/');
  return index == -1 ? trimmed : trimmed.substring(index + 1);
}

/// Parent directory of a normalized path, or `.` when there is no parent.
String importPathDirname(String path) {
  final normalized = path.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/');
  if (index == -1) return '.';
  if (index == 0) return '/';
  final candidate = normalized.substring(0, index);
  if (candidate.length == 2 && candidate[1] == ':') return '$candidate/';
  return candidate;
}

/// Base file name without its final extension.
String importPathStem(String path) {
  final base = importPathBasename(path);
  final dot = base.lastIndexOf('.');
  return dot <= 0 ? base : base.substring(0, dot);
}

/// Lowercase extension including the leading dot, or an empty string.
String importPathExtension(String path) {
  final base = importPathBasename(path);
  final dot = base.lastIndexOf('.');
  return dot <= 0 ? '' : base.substring(dot).toLowerCase();
}

/// Relative path from directory [fromDirectory] to [toPath], using `/`.
String importRelativePath(String fromDirectory, String toPath) {
  final from = importNormalizePath(fromDirectory);
  final to = importNormalizePath(toPath);
  if (from == to) return '.';
  final fromParts = from.split('/').where((part) => part.isNotEmpty).toList();
  final toParts = to.split('/').where((part) => part.isNotEmpty).toList();
  final fromAbsolute = from.startsWith('/');
  final toAbsolute = to.startsWith('/');
  if (fromAbsolute != toAbsolute) return to;
  var common = 0;
  while (common < fromParts.length &&
      common < toParts.length &&
      fromParts[common] == toParts[common]) {
    common++;
  }
  final out = <String>[
    for (var i = common; i < fromParts.length; i++) '..',
    for (var i = common; i < toParts.length; i++) toParts[i],
  ];
  return out.isEmpty ? '.' : out.join('/');
}

/// Resolves symlinks for the existing prefix of [path], appending any
/// non-existent tail lexically. This lets containment checks compare paths
/// like `/var/folders/.../new-output` with `/private/var/folders/.../input`.
String importCanonicalPath(String path) {
  final normalized = importNormalizePath(path);
  final tail = <String>[];
  var current = normalized;
  while (true) {
    final type = FileSystemEntity.typeSync(current, followLinks: true);
    if (type != FileSystemEntityType.notFound) {
      String resolved;
      try {
        resolved = normalizeExisting(current);
      } on FileSystemException {
        resolved = current;
      }
      if (tail.isEmpty) return resolved;
      final suffix = tail.reversed.join('/');
      if (resolved == '/') return '/$suffix';
      return '$resolved/$suffix';
    }
    final parent = importPathDirname(current);
    if (parent == current || parent == '.') {
      return importNormalizePath(path);
    }
    tail.add(importPathBasename(current));
    current = parent;
  }
}

/// Resolves symlinks for an existing path; exported separately for callers
/// that already validated the path.
String normalizeExisting(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: true);
  if (type == FileSystemEntityType.directory) {
    return Directory(path).resolveSymbolicLinksSync();
  }
  if (type == FileSystemEntityType.file) {
    return File(path).resolveSymbolicLinksSync();
  }
  return importNormalizePath(path);
}

/// Returns `true` when [relativePath] is a non-empty relative path without
/// `.`/`..` segments, backslashes or control characters.
bool importIsSafeRelativePath(String relativePath) {
  if (relativePath.isEmpty || relativePath.contains('\\')) return false;
  if (relativePath.startsWith('/') || relativePath.contains(':')) return false;
  for (final unit in relativePath.codeUnits) {
    if (unit < 0x20 || unit == 0x7f) return false;
  }
  for (final segment in relativePath.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') return false;
  }
  return true;
}

/// Matches a shell-style glob pattern against a `/`-separated candidate.
///
/// `**` matches any number of characters including `/`; `*` and `?` do not
/// cross `/`. Character classes such as `[a-z]` are supported.
bool importGlobMatches(String pattern, String candidate) {
  var normalizedPattern = pattern.replaceAll('\\', '/');
  while (normalizedPattern.startsWith('./')) {
    normalizedPattern = normalizedPattern.substring(2);
  }
  final normalizedCandidate = candidate.replaceAll('\\', '/');
  final buffer = StringBuffer('^');
  var i = 0;
  while (i < normalizedPattern.length) {
    final char = normalizedPattern[i];
    if (char == '*') {
      if (i + 1 < normalizedPattern.length && normalizedPattern[i + 1] == '*') {
        i += 2;
        if (i < normalizedPattern.length && normalizedPattern[i] == '/') {
          buffer.write('(?:.*/)?');
          i++;
        } else {
          buffer.write('.*');
        }
      } else {
        buffer.write('[^/]*');
        i++;
      }
      continue;
    }
    if (char == '?') {
      buffer.write('[^/]');
      i++;
      continue;
    }
    if (char == '[') {
      final close = normalizedPattern.indexOf(']', i + 1);
      if (close != -1) {
        var body = normalizedPattern.substring(i + 1, close);
        if (body.startsWith('!')) body = '^${body.substring(1)}';
        buffer.write('[$body]');
        i = close + 1;
        continue;
      }
    }
    buffer.write(RegExp.escape(char));
    i++;
  }
  buffer.write(r'$');
  return RegExp(buffer.toString()).hasMatch(normalizedCandidate);
}

/// Returns the first symbolic-link component under [root] along [target], or
/// `null` when no component below [root] is a symlink. Both paths are treated
/// as lexical absolute paths; [target] must lie under [root].
String? importFirstSymlinkComponent(String root, String target) {
  final normalizedRoot = importNormalizePath(root);
  final normalizedTarget = importNormalizePath(target);
  final relative = importRelativePath(normalizedRoot, normalizedTarget);
  if (relative == '.' || relative == '..' || relative.startsWith('../')) {
    return null;
  }
  var current = normalizedRoot;
  for (final segment in relative.split('/')) {
    current = importJoinPath(current, segment);
    if (FileSystemEntity.typeSync(current, followLinks: false) ==
        FileSystemEntityType.link) {
      return current;
    }
  }
  return null;
}

/// Returns `true` when [path] is lexically equal to or below [root].
bool importPathIsWithin(String root, String path) {
  final normalizedRoot = importNormalizePath(root);
  final normalizedPath = importNormalizePath(path);
  if (normalizedRoot == '/') return normalizedPath.startsWith('/');
  return normalizedPath == normalizedRoot ||
      normalizedPath.startsWith('$normalizedRoot/');
}

bool _isAsciiLetter(int unit) =>
    (unit >= 0x41 && unit <= 0x5a) || (unit >= 0x61 && unit <= 0x7a);
