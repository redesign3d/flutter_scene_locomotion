import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

import 'fbx_test_support.dart';

void main() {
  group('SL-010 FBX fixture manifest', () {
    test('manifest records provenance, axes, units and matching hashes', () {
      final manifest = loadFixtureManifest();
      expect(manifest['schemaVersion'], 1);
      expect(manifest['generator'], 'tool/blender/generate_fbx_fixtures.py');
      expect(
        File(
          '$repositoryRoot/tool/blender/generate_fbx_fixtures.py',
        ).existsSync(),
        isTrue,
      );
      expect(manifest['rights'], contains('CC0-1.0'));
      final basis = SourceBasis.fromJson(
        (manifest['axes']! as Map).cast<String, Object?>(),
      );
      expect(basis.rightAxis, '+X');
      expect(basis.upAxis, '+Z');
      expect(basis.forwardAxis, '+Y');
      expect(basis.rightHanded, isTrue);
      expect(basis.unitScaleMetres, 1.0);

      final fixtures = manifest['fixtures']! as List;
      expect(fixtures.length, 12);
      for (final raw in fixtures) {
        final entry = (raw as Map).cast<String, Object?>();
        final id = entry['id']! as String;
        final file = entry['file']! as String;
        final path = fixturePath(file);
        expect(File(path).existsSync(), isTrue, reason: id);
        expect(entry['source'], 'tool/blender/generate_fbx_fixtures.py');
        expect(entry['rights'], contains('CC0-1.0'));
        expect(entry['axes'], isNotNull);
        expect(entry['units'], isNotNull);
        expect(entry['bytes'], File(path).lengthSync(), reason: id);
        expect(entry['sha256'], sha256OfFile(path), reason: id);
      }
    });

    test('fixtures cover skinned character and two distinct takes', () {
      final skinned = fixtureEntry('skinned_character');
      expect(skinned['kind'], 'skinned');
      expect(skinned['joints'], 14);
      expect(skinned['materials'], <String>['BodyMat', 'AccentMat']);
      final skinnedActions = skinned['actions']! as List;
      expect(skinnedActions, hasLength(1));
      final embedded = (skinnedActions.first as Map).cast<String, Object?>();
      expect(embedded['name'], 'SkinnedWave');
      expect(embedded['embedded'], isTrue);

      final plain = fixtureEntry('take_plain_30fps');
      final fractional = fixtureEntry('take_fractional_fps');
      expect(plain['kind'], 'animation_only');
      expect(fractional['kind'], 'animation_only');
      final plainFps = (plain['fps']! as num).toDouble();
      final fractionalFps = (fractional['fps']! as num).toDouble();
      expect(plainFps, 30.0);
      expect(fractionalFps, isNot(fractionalFps.roundToDouble()));
      expect(fractionalFps, closeTo(30 / 1.001, 1e-9));
      final plainDuration = (plain['duration']! as num).toDouble();
      final fractionalDuration = (fractional['duration']! as num).toDouble();
      expect(plainDuration, 1.5);
      expect(fractionalDuration, isNot(plainDuration));
      expect(fractionalDuration, closeTo(48 / (30 / 1.001), 1e-9));
      expect(plain['frameCount'], 46);
      expect(fractional['frameCount'], 49);
      // No fixture depends on a 62-frame minimum or fixed FPS.
      for (final entry in loadFixtureManifest()['fixtures']! as List) {
        final map = (entry as Map).cast<String, Object?>();
        final count = map['frameCount'];
        if (count is int) expect(count, isNot(62), reason: map['id'] as String);
      }
    });

    test(
      'pre/post-rotation metadata and object animation fixtures are recorded',
      () {
        final base = fixtureEntry('prepost_base');
        final rotation = fixtureEntry('prepost_rotation');
        expect(base['prePostRotation'], isNull);
        final expectedPrePost = (rotation['prePostRotation']! as Map)
            .cast<String, Object?>();
        expect(expectedPrePost['bone'], 'Mid');
        expect(expectedPrePost['rotationActive'], isTrue);
        expect(expectedPrePost['preRotationDegrees'], <double>[0, 0, 30]);
        expect(expectedPrePost['postRotationDegrees'], <double>[0, 0, -20]);
        expect(expectedPrePost['rotationPivot'], <double>[0, 0, 0]);
        expect(rotation['frameCount'], base['frameCount']);
        expect(rotation['duration'], base['duration']);
        expect(base['joints'], 3);

        final baseProperties = readFbxModelProperties(
          fixturePath('prepost_base.fbx'),
        );
        expect(baseProperties, isEmpty);
        expect(baseProperties.containsKey('Mid'), isFalse);
        final rotationProperties = readFbxModelProperties(
          fixturePath('prepost_rotation.fbx'),
        );
        final mid = rotationProperties['Mid']!;
        expect(mid['RotationActive'], isTrue);
        expect(mid['PreRotation'], <double>[0, 0, 30]);
        expect(mid['PostRotation'], <double>[0, 0, -20]);
        expect(mid['RotationPivot'], <double>[0, 0, 0]);
        expect(rotationProperties.containsKey('Root'), isFalse);
        expect(rotationProperties.containsKey('Tip'), isFalse);

        final objectAnimated = fixtureEntry('object_animated');
        expect(objectAnimated['kind'], 'object_animation');
        expect(objectAnimated['objectAnimated'], isTrue);
        expect(objectAnimated['objectLevelChannels'], <String>[
          'location',
          'rotation_euler',
        ]);
        expect(objectAnimated['objectLocationPeakSource'], <double>[
          0.4,
          0.2,
          0.05,
        ]);
        expect(objectAnimated['objectRotationPeakRadiansZ'], 0.35);
        expect(objectAnimated['fps'], 24.0);
        expect(objectAnimated['frameCount'], 13);
        expect(objectAnimated['duration'], 0.5);
        expect(objectAnimated['joints'], 3);
      },
    );

    test('manifest landmarks cover endpoints, extrema and >=20 interiors', () {
      for (final id in <String>[
        'skinned_character',
        'take_plain_30fps',
        'take_fractional_fps',
      ]) {
        final fixture = fixtureEntry(id);
        final landmarks = (fixture['landmarks']! as Map)
            .cast<String, Object?>();
        final endpoints = (landmarks['endpoints']! as List).cast<int>();
        final extrema = (landmarks['extrema']! as List).cast<int>();
        final interior = (landmarks['interior']! as List).cast<int>();
        final frameCount = fixture['frameCount']! as int;
        expect(endpoints, <int>[0, frameCount - 1]);
        expect(extrema, isNotEmpty);
        expect(interior.length, greaterThanOrEqualTo(20));
        for (final frame in <int>[...endpoints, ...extrema, ...interior]) {
          expect(frame, inInclusiveRange(0, frameCount - 1));
        }
      }
    });
  });
}
