import 'package:flutter/services.dart';

import '../animation/byte_source.dart';
export '../animation/byte_source.dart';

/// Loads assets from a Flutter [AssetBundle], defaulting to the root bundle.
final class FlutterAssetMotionByteSource implements MotionByteSource {
  FlutterAssetMotionByteSource({AssetBundle? bundle})
    : _bundle = bundle ?? rootBundle;

  final AssetBundle _bundle;

  @override
  Future<Uint8List> load(String path) async {
    final data = await _bundle.load(path);
    return Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  }
}
