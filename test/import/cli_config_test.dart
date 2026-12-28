import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/core/diagnostics.dart';
import 'package:flutter_scene_locomotion/src/import/import_config.dart';
import 'package:flutter_scene_locomotion/src/import/import_paths.dart';
import 'package:flutter_scene_locomotion/src/import/source_model.dart';

void main() {
  group('import path and glob helpers', () {
    test('normalizes, joins, relativizes and rejects traversal', () {
      expect(importNormalizePath('a/./b/../c'), 'a/c');
      expect(importNormalizePath('/root/x/../../y'), '/y');
      expect(importJoinPath('/root/dir', '../other'), '/root/other');
      expect(
        importRelativePath('/root/out', '/root/out/clips/a.motion'),
        'clips/a.motion',
      );
      expect(importRelativePath('/root/out', '/root/other/x'), '../other/x');
      expect(importBasenameForTest('/a/b c/d.glB'), 'd.glB');
      expect(importPathExtension('/a/b c/d.glB'), '.glb');
      expect(importIsSafeRelativePath('clips/a.motion'), isTrue);
      expect(importIsSafeRelativePath('../escape'), isFalse);
      expect(importIsSafeRelativePath('/abs'), isFalse);
      expect(importIsSafeRelativePath('clips/../a'), isFalse);
      expect(importIsSafeRelativePath(r'clips\a'), isFalse);
    });

    test('matches includes/excludes globs deterministically', () {
      expect(importGlobMatches('*.glb', 'walk.glb'), isTrue);
      expect(importGlobMatches('*.glb', 'sub/walk.glb'), isFalse);
      expect(importGlobMatches('**/*.glb', 'sub/deep/walk.glb'), isTrue);
      expect(importGlobMatches('**/*.glb', 'walk.glb'), isTrue);
      expect(importGlobMatches('sub/*.bvh', 'sub/jump.bvh'), isTrue);
      expect(importGlobMatches('sub/*.bvh', 'sub/deep/jump.bvh'), isFalse);
      expect(importGlobMatches(r'sub\*.glb', 'sub/a.glb'), isTrue);
      expect(importGlobMatches('walk.GLB', 'walk.glb'), isFalse);
    });
  });

  group('ImportConfig resolution', () {
    late Directory temp;
    late String root;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('sl009 config café ');
      root = importNormalizePath(temp.path);
    });

    tearDown(() {
      if (temp.existsSync()) temp.deleteSync(recursive: true);
    });

    test('resolves config paths from the config file directory', () async {
      final configDir = Directory('$root/config dir')..createSync();
      final configFile = File('${configDir.path}/import.json');
      configFile.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schemaVersion': 1,
          'skeleton': '../assets/char acter.glb',
          'animations': ['../assets/anims', '../assets/extra.glb'],
          'output': '../out dir',
          'profile': 'mixamo',
          'strict': false,
          'force': false,
          'report': '../out dir/custom report.json',
          'includes': ['*.glb'],
          'excludes': ['**/raw/**'],
          'takes': ['Walk'],
          'excludeTakes': ['Jump'],
          'sourceRigOverrides': {'bone_a': 'Hips'},
          'basis': SourceBasis.runtime.toJson(),
          'clips': [
            {
              'source': '../assets/anims/walk.glb',
              'take': 'Walk',
              'clipId': 'walk_loop',
              'loop': true,
              'trim': {'startSeconds': 0.1, 'endSeconds': 0.9},
              'sourceRigOverride': {'arm_a': 'LeftArm'},
              'semanticTags': ['locomotion', 'walk'],
              'rootPolicy': {'policy': 'inPlace', 'extractPlanar': true},
              'contactPolicy': {
                'enabled': true,
                'settings': {'suppliedStrideMetres': 1.77},
                'overrides': {'strideMetres': 1.77},
              },
            },
          ],
        }),
      );

      final config = await resolveImportConfig(
        cli: const ImportCliOverrides(configPath: 'config dir/import.json'),
        workingDirectory: root,
      );

      expect(config.configPath, '$root/config dir/import.json');
      expect(config.skeletonPath, '$root/assets/char acter.glb');
      expect(config.animationPaths, <String>[
        '$root/assets/anims',
        '$root/assets/extra.glb',
      ]);
      expect(config.outputDirectory, '$root/out dir');
      expect(config.reportPath, '$root/out dir/custom report.json');
      expect(config.profile, 'mixamo');
      expect(config.strict, isFalse);
      expect(config.force, isFalse);
      expect(config.includes, <String>['*.glb']);
      expect(config.takes, <String>['Walk']);
      expect(config.takeExcludes, <String>['Jump']);
      expect(config.sourceRigOverrides, <String, String>{'bone_a': 'Hips'});
      expect(config.basis!.unitScaleMetres, 1);
      expect(config.clipOverrides, hasLength(1));
      final override = config.clipOverrides.single;
      expect(override.source, '../assets/anims/walk.glb');
      expect(override.take, 'Walk');
      expect(override.clipId, 'walk_loop');
      expect(override.loop, isTrue);
      expect(override.trim!.startSeconds, 0.1);
      expect(override.trim!.endSeconds, 0.9);
      expect(override.semanticTags, <String>['locomotion', 'walk']);
      expect(override.sourceRigOverride, <String, String>{'arm_a': 'LeftArm'});
      expect(override.rootPolicy!.policy, 'inPlace');
      expect(override.contactPolicy!.enabled, isTrue);
      expect(override.contactPolicy!.settings['suppliedStrideMetres'], 1.77);
      // Source matching accepts config-relative paths and basenames.
      expect(override.matchesSource('$root/assets/anims/walk.glb'), isTrue);
      expect(override.matchesSource('$root/assets/anims/run.glb'), isFalse);
    });

    test(
      'explicit CLI flags override config and config overrides defaults',
      () async {
        final configFile = File('$root/import.json');
        configFile.writeAsStringSync(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'skeleton': 'cfg_skeleton.glb',
            'animations': ['cfg_anims'],
            'output': 'cfg_out',
            'profile': 'cfg_profile',
            'strict': false,
            'force': false,
            'dryRun': false,
          }),
        );

        final fromConfig = await resolveImportConfig(
          cli: const ImportCliOverrides(configPath: 'import.json'),
          workingDirectory: root,
        );
        expect(fromConfig.skeletonPath, '$root/cfg_skeleton.glb');
        expect(fromConfig.animationPaths, <String>['$root/cfg_anims']);
        expect(fromConfig.outputDirectory, '$root/cfg_out');
        expect(fromConfig.reportPath, '$root/cfg_out/import-report.json');
        expect(fromConfig.profile, 'cfg_profile');
        expect(fromConfig.strict, isFalse);
        expect(fromConfig.force, isFalse);
        expect(fromConfig.dryRun, isFalse);

        final overridden = await resolveImportConfig(
          cli: const ImportCliOverrides(
            configPath: 'import.json',
            skeleton: 'cli/char.glb',
            animations: ['cli/a.glb', 'cli/b.bvh'],
            output: 'cli_out',
            profile: 'custom',
            blender: 'tools/blender',
            strict: true,
            force: true,
            dryRun: true,
          ),
          workingDirectory: root,
        );
        expect(overridden.skeletonPath, '$root/cli/char.glb');
        expect(overridden.animationPaths, <String>[
          '$root/cli/a.glb',
          '$root/cli/b.bvh',
        ]);
        expect(overridden.outputDirectory, '$root/cli_out');
        expect(overridden.reportPath, '$root/cli_out/import-report.json');
        expect(overridden.profile, 'custom');
        expect(overridden.blenderExecutable, '$root/tools/blender');
        expect(overridden.strict, isTrue);
        expect(overridden.force, isTrue);
        expect(overridden.dryRun, isTrue);

        // Bare executable names are left for PATH resolution.
        final bare = await resolveImportConfig(
          cli: const ImportCliOverrides(
            skeleton: 's.glb',
            output: 'o',
            blender: 'blender',
          ),
          workingDirectory: root,
        );
        expect(bare.blenderExecutable, 'blender');
        expect(bare.profile, defaultImportProfile);
      },
    );

    test('documented defaults require skeleton and output', () async {
      await expectLater(
        resolveImportConfig(
          cli: const ImportCliOverrides(output: 'out'),
          workingDirectory: root,
        ),
        throwsA(
          isA<SceneLocomotionException>().having(
            (error) => error.diagnostics.single.code,
            'code',
            'import.config_missing_skeleton',
          ),
        ),
      );
      await expectLater(
        resolveImportConfig(
          cli: const ImportCliOverrides(skeleton: 'char.glb'),
          workingDirectory: root,
        ),
        throwsA(
          isA<SceneLocomotionException>().having(
            (error) => error.diagnostics.single.code,
            'code',
            'import.config_missing_output',
          ),
        ),
      );
    });

    test(
      'rejects unsupported schema, unknown fields and traversal ids',
      () async {
        final configFile = File('$root/bad.json');
        Future<SceneLocomotionException> failWith(
          Map<String, Object?> json,
        ) async {
          configFile.writeAsStringSync(jsonEncode(json));
          try {
            await resolveImportConfig(
              cli: const ImportCliOverrides(configPath: 'bad.json'),
              workingDirectory: root,
            );
          } on SceneLocomotionException catch (error) {
            return error;
          }
          fail('Expected config failure for $json');
        }

        var error = await failWith(<String, Object?>{
          'schemaVersion': 2,
          'skeleton': 's.glb',
          'output': 'o',
        });
        expect(
          error.diagnostics.single.code,
          'import.config_unsupported_version',
        );

        error = await failWith(<String, Object?>{
          'schemaVersion': 1,
          'skeleton': 's.glb',
          'output': 'o',
          'unknownSetting': true,
        });
        expect(error.diagnostics.single.code, 'import.config_unknown_field');

        error = await failWith(<String, Object?>{
          'schemaVersion': 1,
          'skeleton': 's.glb',
          'output': 'o',
          'clips': [
            {'take': 'Walk', 'clipId': '../escape'},
          ],
        });
        expect(error.diagnostics.single.code, 'import.config_invalid');
        expect(error.diagnostics.single.fieldPath, 'clips[0].clipId');

        error = await failWith(<String, Object?>{
          'schemaVersion': 1,
          'skeleton': 's.glb',
          'output': 'o',
          'clips': [
            {
              'take': 'Walk',
              'trim': {'startSeconds': 0.1, 'endFrame': 10},
            },
          ],
        });
        expect(error.diagnostics.single.code, 'import.config_invalid');
        expect(error.diagnostics.single.message, contains('mix seconds'));

        error = await failWith(<String, Object?>{
          'schemaVersion': 1,
          'skeleton': 's.glb',
          'output': 'o',
          'clips': [
            {'take': 'Walk', 'rootPolicy': 'bogus'},
          ],
        });
        expect(error.diagnostics.single.code, 'import.config_invalid');

        configFile.writeAsStringSync('{not json');
        try {
          await resolveImportConfig(
            cli: const ImportCliOverrides(configPath: 'bad.json'),
            workingDirectory: root,
          );
          fail('Expected invalid JSON failure');
        } on SceneLocomotionException catch (e) {
          expect(e.diagnostics.single.code, 'import.config_invalid_json');
        }

        try {
          await resolveImportConfig(
            cli: const ImportCliOverrides(configPath: 'missing.json'),
            workingDirectory: root,
          );
          fail('Expected missing config failure');
        } on SceneLocomotionException catch (e) {
          expect(e.diagnostics.single.code, 'import.config_not_found');
        }
      },
    );

    test('frame trims validate fps and negative ranges', () {
      expect(
        () => ImportTrim.fromJson(<String, Object?>{
          'startFrame': 5,
          'endFrame': 2,
        }, 'trim'),
        throwsA(
          isA<SceneLocomotionException>().having(
            (error) => error.diagnostics.single.code,
            'code',
            'import.config_invalid',
          ),
        ),
      );
      expect(
        () => ImportTrim.fromJson(<String, Object?>{
          'startFrame': 0,
          'endFrame': 10,
          'sourceFps': 0,
        }, 'trim'),
        throwsA(isA<SceneLocomotionException>()),
      );
      final trim = ImportTrim.fromJson(<String, Object?>{
        'startFrame': 2,
        'endFrame': 10,
        'sourceFps': 30,
        'sourceFrameInclusiveEnd': false,
      }, 'trim');
      expect(trim.usesFrames, isTrue);
      expect(trim.usesSeconds, isFalse);
      expect(trim.sourceFrameInclusiveEnd, isFalse);
    });
  });

  group('canonical source model', () {
    test('basis round-trips and validates axes, handedness and units', () {
      expect(SourceBasis.runtime.toJson(), <String, Object?>{
        'rightAxis': '+X',
        'upAxis': '+Y',
        'forwardAxis': '-Z',
        'rightHanded': true,
        'unitScaleMetres': 1,
        'facingOffsetRadians': 0,
      });
      final parsed = SourceBasis.fromJson(SourceBasis.runtime.toJson());
      expect(parsed.rightAxis, '+X');
      expect(parsed.upAxis, '+Y');
      expect(parsed.forwardAxis, '-Z');
      expect(parsed.rightHanded, isTrue);
      expect(parsed.unitScaleMetres, 1);
      expect(parsed.facingOffsetRadians, 0);

      expect(
        () => const SourceBasis(
          rightAxis: '+X',
          upAxis: '+Y',
          forwardAxis: '+Z',
          rightHanded: true,
          unitScaleMetres: 1,
        ).validate(),
        throwsA(
          isA<SceneLocomotionException>().having(
            (error) => error.diagnostics.single.code,
            'code',
            'source.invalid_basis',
          ),
        ),
      );
      expect(
        () => const SourceBasis(
          rightAxis: '+X',
          upAxis: '+Y',
          forwardAxis: '-Z',
          rightHanded: true,
          unitScaleMetres: 0,
        ).validate(),
        throwsA(isA<SceneLocomotionException>()),
      );
      expect(
        () => const SourceBasis(
          rightAxis: '+X',
          upAxis: '-X',
          forwardAxis: '-Z',
          rightHanded: true,
          unitScaleMetres: 1,
        ).validate(),
        throwsA(isA<SceneLocomotionException>()),
      );
    });

    test('joints default bind TRS to rest and skeleton lookups work', () {
      const joint = SourceJoint(
        id: 'hips',
        name: 'Hips',
        path: 'Root/Hips',
        parentId: 'root',
        restTranslation: <double>[0, 1, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      );
      expect(joint.bindTranslation, joint.restTranslation);
      expect(joint.bindRotation, joint.restRotation);
      expect(joint.bindScale, joint.restScale);

      final skeleton = SourceSkeleton(
        name: 'rig',
        joints: <SourceJoint>[
          const SourceJoint(
            id: 'root',
            name: 'Root',
            path: 'Root',
            restTranslation: <double>[0, 0, 0],
            restRotation: <double>[0, 0, 0, 1],
            restScale: <double>[1, 1, 1],
          ),
          joint,
        ],
        metadata: const <String, Object?>{'source': 'test'},
      );
      expect(skeleton.indexOfId('hips'), 1);
      expect(skeleton.indexOfId('missing'), isNull);
      expect(skeleton.byId('hips')!.name, 'Hips');
      expect(skeleton.byPath('Root/Hips')!.id, 'hips');
      expect(skeleton.byPath('Root/Missing'), isNull);

      final copy = skeleton.copyWith(name: 'renamed');
      expect(copy.name, 'renamed');
      expect(copy.joints.length, 2);
      expect(() => copy.joints.add(joint), throwsA(isA<UnsupportedError>()));
      expect(copy.metadata['source'], 'test');

      final rt = SourceSkeleton.fromJson(skeleton.toJson());
      expect(rt.joints.map((item) => item.id).toList(), <String>[
        'root',
        'hips',
      ]);
      expect(rt.joints[1].parentId, 'root');
      expect(() => rt.joints.add(joint), throwsA(isA<UnsupportedError>()));
      expect(() => rt.metadata['x'] = 1, throwsA(isA<UnsupportedError>()));
    });
  });
}

String importBasenameForTest(String path) => importPathBasename(path);
