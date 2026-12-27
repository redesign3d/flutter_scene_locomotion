import 'dart:typed_data';

/// Reads raw motion asset bytes for a manifest-relative path.
///
/// Implementations must be web-safe and must not cache: the owning
/// `MotionLibrary` performs request coalescing and eviction.
abstract interface class MotionByteSource {
  Future<Uint8List> load(String path);
}

/// In-memory byte source used by tests, tools and embedded bundles.
final class MemoryMotionByteSource implements MotionByteSource {
  MemoryMotionByteSource([Map<String, Uint8List> files = const {}]) {
    files.forEach(add);
  }

  final Map<String, Uint8List> _files = <String, Uint8List>{};

  /// Registers or replaces [bytes] at [path]. The bytes are copied so later
  /// caller mutation cannot corrupt an in-flight or future read.
  void add(String path, Uint8List bytes) {
    _files[path] = Uint8List.fromList(bytes);
  }

  @override
  Future<Uint8List> load(String path) async {
    final bytes = _files[path];
    if (bytes == null) {
      throw StateError('No motion bytes registered for "$path"');
    }
    return Uint8List.fromList(bytes);
  }
}
