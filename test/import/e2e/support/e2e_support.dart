/// Shared helpers for the SL-016 end-to-end tests.
///
/// These helpers only orchestrate production entry points: the real CLI
/// (`bin/import.dart`), `SkeletonDefinition.fromJson`, `MotionLibrary`,
/// `Node.fromGlbBytes`, `FlutterSceneBinding`, `ClipSampler` and `PoseBuffer`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:scene_locomotion/scene_locomotion.dart';
import 'package:scene_locomotion/src/import/import_cache.dart';

/// Locates the Dart executable of the active Flutter SDK without assuming FVM.
String dartExecutable() {
  final executableName = Platform.isWindows ? 'dart.exe' : 'dart';
  String candidate(String sdkRoot) => <String>[
    sdkRoot,
    'bin',
    'cache',
    'dart-sdk',
    'bin',
    executableName,
  ].join(Platform.pathSeparator);

  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null && flutterRoot.isNotEmpty) {
    final path = candidate(flutterRoot);
    if (File(path).existsSync()) return path;
  }
  var directory = File(Platform.resolvedExecutable).parent;
  while (true) {
    final path = candidate(directory.path);
    if (File(path).existsSync()) return path;
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }
  return 'dart';
}

/// Repository root of the current test process.
String repoRoot() => Directory.current.path;

/// Resolves the Blender executable used by the FBX end-to-end test.
///
/// Order: `BLENDER_BIN` environment variable, then the two locally tested
/// macOS application paths (4.2.2 LTS and 5.3.0). Returns `null` when absent;
/// the FBX test fails with a clear diagnostic rather than skipping.
String? resolveBlenderExecutable() {
  final env = Platform.environment['BLENDER_BIN'];
  if (env != null && env.isNotEmpty && File(env).existsSync()) return env;
  for (final candidate in <String>[
    '/Applications/Blender.app/Contents/MacOS/Blender',
    '/Applications/Blender 2.app/Contents/MacOS/Blender',
  ]) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

/// Waits long enough for a rewritten file to receive a different mtime even
/// on filesystems with coarse timestamp resolution.
Future<void> timestampTick() =>
    Future<void>.delayed(const Duration(milliseconds: 1100));

Map<String, DateTime> fileMtimes(Directory directory) {
  final out = <String, DateTime>{};
  if (!directory.existsSync()) return out;
  final root = directory.path;
  for (final file in directory.listSync(recursive: true).whereType<File>()) {
    final relative = file.path.substring(root.length).replaceAll('\\', '/');
    out[relative.startsWith('/') ? relative.substring(1) : relative] = file
        .lastModifiedSync();
  }
  return out;
}

/// CLI entry script of the package under test.
String cliScriptPath() => '${repoRoot()}/bin/import.dart';

/// Result of one CLI process invocation.
final class CliRun {
  const CliRun({
    required this.exitCode,
    required this.out,
    required this.err,
    required this.command,
  });

  final int exitCode;
  final String out;
  final String err;
  final List<String> command;

  @override
  String toString() =>
      'CliRun(exit=$exitCode, command=${command.join(' ')})\n'
      'STDOUT:\n$out\nSTDERR:\n$err';
}

/// Runs the production CLI in a child Dart process.
///
/// When [consumerPackageDirectory] is set, the command runs from that
/// directory using `dart run scene_locomotion:import`, proving standalone
/// package resolution outside the repository checkout.
Future<CliRun> runImportCliProcess(
  List<String> args, {
  required String workingDirectory,
  String? consumerPackageDirectory,
}) async {
  final List<String> command;
  if (consumerPackageDirectory != null) {
    command = <String>[
      dartExecutable(),
      'run',
      'scene_locomotion:import',
      ...args,
    ];
  } else {
    command = <String>[dartExecutable(), 'run', cliScriptPath(), ...args];
  }
  final result = await Process.run(
    command.first,
    command.sublist(1),
    workingDirectory: consumerPackageDirectory ?? workingDirectory,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  return CliRun(
    exitCode: result.exitCode,
    out: result.stdout as String,
    err: result.stderr as String,
    command: command,
  );
}

/// File-backed [MotionByteSource]. Absolute asset paths resolved by
/// [MotionLibrary] load directly; relative paths resolve against [baseDir].
final class FileMotionByteSource implements MotionByteSource {
  FileMotionByteSource(this.baseDir);

  final String baseDir;

  @override
  Future<Uint8List> load(String path) async {
    final resolved = path.startsWith('/') ? path : '$baseDir/$path';
    return File(resolved).readAsBytes();
  }
}

/// Hash inventory of every file under [directory]: relative path to
/// `{bytes, sha256}`.
Map<String, ({int bytes, String sha256})> fileInventory(Directory directory) {
  final out = <String, ({int bytes, String sha256})>{};
  if (!directory.existsSync()) return out;
  final root = directory.path;
  final files = directory.listSync(recursive: true).whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    var relative = file.path;
    if (relative.startsWith(root)) {
      relative = relative.substring(root.length);
    }
    relative = relative.replaceAll('\\', '/');
    while (relative.startsWith('/')) {
      relative = relative.substring(1);
    }
    final bytes = file.readAsBytesSync();
    out[relative] = (bytes: bytes.length, sha256: importBytesSha256Hex(bytes));
  }
  return out;
}

/// Parsed `library.json` manifest summary used for diffs.
final class ManifestSummary {
  const ManifestSummary({
    required this.skeletonFingerprint,
    required this.clipIds,
    required this.contentIds,
    required this.byteLengths,
  });

  final String skeletonFingerprint;
  final List<String> clipIds;
  final Map<String, String> contentIds;
  final Map<String, int> byteLengths;

  static ManifestSummary fromFile(String outputDirectory) {
    final json =
        jsonDecode(File('$outputDirectory/library.json').readAsStringSync())
            as Map<String, Object?>;
    final clips = (json['clips']! as List).cast<Map<String, Object?>>();
    return ManifestSummary(
      skeletonFingerprint: json['skeletonFingerprint']! as String,
      clipIds: <String>[for (final clip in clips) clip['id']! as String],
      contentIds: <String, String>{
        for (final clip in clips)
          clip['id']! as String: clip['contentId']! as String,
      },
      byteLengths: <String, int>{
        for (final clip in clips)
          clip['id']! as String: clip['byteLength']! as int,
      },
    );
  }
}

/// Loads an imported output directory through the public runtime APIs.
final class LoadedImport {
  LoadedImport({
    required this.skeleton,
    required this.library,
    required this.model,
    required this.binding,
  });

  final SkeletonDefinition skeleton;
  final MotionLibrary library;
  final Node model;
  final FlutterSceneBinding binding;
}

/// Opens skeleton.json and library.json through the public runtime APIs
/// without loading the character GLB into Flutter Scene (no GPU required).
Future<({SkeletonDefinition skeleton, MotionLibrary library})>
openMotionLibrary(String outputDirectory) async {
  final skeletonJson =
      jsonDecode(File('$outputDirectory/skeleton.json').readAsStringSync())
          as Map<String, Object?>;
  final skeleton = SkeletonDefinition.fromJson(skeletonJson);
  final library = await MotionLibrary.open(
    skeleton: skeleton,
    source: FileMotionByteSource(outputDirectory),
    manifestPath: '$outputDirectory/library.json',
  );
  return (skeleton: skeleton, library: library);
}

Future<LoadedImport> loadImportedLibrary(String outputDirectory) async {
  final opened = await openMotionLibrary(outputDirectory);
  final model = await Node.fromGlbBytes(
    File('$outputDirectory/character.glb').readAsBytesSync(),
  );
  final binding = FlutterSceneBinding.bind(
    modelRoot: model,
    skeleton: opened.skeleton,
  );
  return LoadedImport(
    skeleton: opened.skeleton,
    library: opened.library,
    model: model,
    binding: binding,
  );
}

/// Samples [clip] at [time] into [pose] through the production sampler.
PoseBuffer sampleClip(
  MotionClip clip,
  SkeletonDefinition skeleton,
  double time, {
  PoseBuffer? pose,
}) {
  final buffer = pose ?? PoseBuffer(skeleton);
  final sampler = ClipSampler(clip, skeleton: skeleton);
  sampler.sampleAt(buffer, time);
  return buffer;
}

/// Global translation of the joint with [jointId] in the bound Flutter Scene
/// model after [binding] committed [pose].
List<double> jointWorldPosition(
  FlutterSceneBinding binding,
  SkeletonDefinition skeleton,
  String jointId,
) {
  final index = skeleton.indexOfId(jointId);
  if (index == null) {
    throw StateError('Skeleton has no joint "$jointId"');
  }
  final node = binding.nodeForJoint(index);
  if (node == null) {
    throw StateError('Binding has no node for "$jointId"');
  }
  final m = node.globalTransform.storage;
  return <double>[m[12], m[13], m[14]];
}

/// Creates a temporary consumer package outside the repository checkout that
/// resolves `scene_locomotion:import` through its own `.dart_tool` package
/// configuration (a path-style consumer without network access).
String createStandaloneConsumerPackage({
  String directoryPrefix = 'sl016 consumer café 空間 ',
}) {
  final dir = Directory.systemTemp.createTempSync(directoryPrefix);
  Directory('${dir.path}/.dart_tool').createSync(recursive: true);
  File('${dir.path}/pubspec.yaml').writeAsStringSync('''
name: sl016_consumer
description: Standalone consumer package for SL-016 end-to-end verification.
publish_to: none
environment:
  sdk: '>=3.10.0 <4.0.0'
dependencies:
  scene_locomotion:
    path: ${repoRoot()}
''');
  final packageConfigFile = File(
    '${repoRoot()}/.dart_tool/package_config.json',
  );
  final repoConfig = packageConfigFile.readAsStringSync();
  final repoRootUri = Uri.directory('${repoRoot()}/').toString();
  final decoded = jsonDecode(repoConfig) as Map<String, Object?>;
  final packages = (decoded['packages']! as List).cast<Map<String, Object?>>();
  final configDir = packageConfigFile.parent;
  for (final package in packages) {
    final rootUri = package['rootUri'];
    if (package['name'] == 'scene_locomotion' || rootUri is! String) {
      package['rootUri'] = repoRootUri;
      continue;
    }
    final parsed = Uri.parse(rootUri);
    if (!parsed.isAbsolute) {
      package['rootUri'] = configDir.uri.resolveUri(parsed).toString();
    }
  }
  final config = <String, Object?>{
    'configVersion': decoded['configVersion'],
    'packages': packages,
    'generator': 'sl016-standalone-consumer',
  };
  File(
    '${dir.path}/.dart_tool/package_config.json',
  ).writeAsStringSync('${jsonEncode(config)}\n');
  return dir.path;
}

/// Copies the committed e2e fixtures and sample configs into a temporary
/// workspace so tests can modify inputs without touching the repository.
String createFixtureWorkspace({String directoryPrefix = 'sl016_e2e_ws_'}) {
  final dir = Directory.systemTemp.createTempSync(directoryPrefix);
  void copyTree(Directory source, Directory target) {
    target.createSync(recursive: true);
    for (final entity in source.listSync(recursive: true)) {
      final relative = entity.path.substring(source.path.length + 1);
      final destination = '${target.path}/$relative';
      if (entity is Directory) {
        Directory(destination).createSync(recursive: true);
      } else if (entity is File) {
        File(destination).parent.createSync(recursive: true);
        entity.copySync(destination);
      }
    }
  }

  copyTree(
    Directory('${repoRoot()}/test/import/e2e/fixtures'),
    Directory('${dir.path}/fixtures'),
  );
  copyTree(
    Directory('${repoRoot()}/test/import/e2e/configs'),
    Directory('${dir.path}/configs'),
  );
  return dir.path;
}

/// Recursively copies every file/directory in [sourceRoot] into a new temp
/// workspace whose directory name contains spaces and non-ASCII characters.
/// Used to prove input/output relocation preserves cache hits and bytes.
String copyWorkspace(
  String sourceRoot, {
  String directoryPrefix = 'sl016 moved café 空間 ',
}) {
  final target = Directory.systemTemp.createTempSync(directoryPrefix);
  void copyTree(Directory source, Directory destination) {
    destination.createSync(recursive: true);
    for (final entity in source.listSync(followLinks: false)) {
      final name = entity.path.split(Platform.pathSeparator).last;
      final destPath = '${destination.path}${Platform.pathSeparator}$name';
      if (entity is Directory) {
        copyTree(entity, Directory(destPath));
      } else if (entity is File) {
        File(destPath).parent.createSync(recursive: true);
        entity.copySync(destPath);
      } else if (entity is Link) {
        Link(destPath).createSync(entity.targetSync());
      }
    }
  }

  copyTree(Directory(sourceRoot), target);
  return target.path;
}
