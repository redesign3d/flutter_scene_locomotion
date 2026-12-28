import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/animation/motion_library.dart';
import 'package:flutter_scene_locomotion/src/flutter_scene/asset_source.dart';

import 'library_test_support.dart';

final class _MemoryAssetBundle extends CachingAssetBundle {
  _MemoryAssetBundle(this.files);

  final Map<String, Uint8List> files;
  final List<String> loaded = <String>[];

  @override
  Future<ByteData> load(String key) async {
    loaded.add(key);
    final bytes = files[key];
    if (bytes == null) {
      throw StateError('Missing bundle asset "$key"');
    }
    return ByteData.sublistView(Uint8List.fromList(bytes));
  }
}

void main() {
  group('MotionByteSource implementations', () {
    test('MemoryMotionByteSource copies bytes on add and load', () async {
      final original = Uint8List.fromList(<int>[1, 2, 3]);
      final source = MemoryMotionByteSource(<String, Uint8List>{
        'a.bin': original,
      });
      original[0] = 9;
      final first = await source.load('a.bin');
      expect(first, <int>[1, 2, 3]);
      first[1] = 7;
      expect(await source.load('a.bin'), <int>[1, 2, 3]);

      source.add('b.bin', Uint8List.fromList(<int>[4, 5]));
      expect(await source.load('b.bin'), <int>[4, 5]);

      await expectLater(source.load('missing.bin'), throwsA(isA<StateError>()));
    });

    test(
      'MotionLibrary opens and acquires through MemoryMotionByteSource',
      () async {
        final fixture = LibraryFixture.standard();
        final source = MemoryMotionByteSource(fixture.files);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        final lease = await library.acquire('Walk');
        expect(lease.id, 'Walk');
        expect(lease.clip.id, 'Walk');
        expect(library.stats.reads, 1);
        expect(library.stats.residentClipCount, 1);
        lease.release();
        library.dispose();
      },
    );

    test(
      'FlutterAssetMotionByteSource loads copied bytes from an AssetBundle',
      () async {
        final bundle = _MemoryAssetBundle(<String, Uint8List>{
          'assets/motion.mcl': Uint8List.fromList(<int>[5, 6, 7, 8]),
        });
        final source = FlutterAssetMotionByteSource(bundle: bundle);
        final bytes = await source.load('assets/motion.mcl');
        expect(bytes, <int>[5, 6, 7, 8]);
        expect(bundle.loaded, <String>['assets/motion.mcl']);

        bytes[0] = 99;
        expect(await source.load('assets/motion.mcl'), <int>[5, 6, 7, 8]);
      },
    );

    test(
      'MotionLibrary opens and acquires through FlutterAssetMotionByteSource',
      () async {
        final fixture = LibraryFixture.standard();
        final bundle = _MemoryAssetBundle(fixture.files);
        final source = FlutterAssetMotionByteSource(bundle: bundle);
        final library = await MotionLibrary.open(
          skeleton: fixture.skeleton,
          source: source,
          manifestPath: fixture.manifestPath,
        );
        expect(bundle.loaded, <String>[fixture.manifestPath]);

        final lease = await library.acquire('walk_cycle');
        expect(lease.id, 'Walk');
        expect(lease.clip.id, 'Walk');
        expect(lease.clip.duration, 1);
        expect(bundle.loaded, <String>[
          fixture.manifestPath,
          fixture.assetPathFor('Walk'),
        ]);
        expect(library.stats.reads, 1);
        expect(library.stats.residentClipCount, 1);
        lease.release();
        library.dispose();
      },
    );
  });
}
