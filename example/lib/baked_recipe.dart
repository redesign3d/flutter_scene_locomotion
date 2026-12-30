import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';

import 'recipes.dart';

/// Decodes a pose database produced by the offline baker.
///
/// Passing the current [rig], the expected feature [expected] layout and the
/// clip [revisions] validated against the installed clips rejects stale
/// skeleton, feature-schema and content-id combinations before a graph can
/// search them.
PoseDatabase decodeBakedDatabase(
  Uint8List bytes, {
  required SkeletonDefinition rig,
  FeatureSchema? expected,
  Map<String, String>? revisions,
}) => PoseDatabase.decode(
  bytes,
  skeleton: rig,
  expected: expected,
  revisions: revisions,
);

/// Budget charge of one clip as accounted by [MotionLibrary].
///
/// The charge is the larger of the verified encoded payload and the decoded
/// numeric arrays held in memory.
int bakedClipCharge(MotionClip clip, {Uint8List? encoded}) {
  final bytes = encoded ?? MotionClipCodec.encode(clip);
  var decoded = 0;
  for (final track in clip.tracks) {
    decoded += track.times.lengthInBytes + track.values.lengthInBytes;
  }
  for (final curve in clip.curves) {
    decoded += curve.times.lengthInBytes + curve.values.lengthInBytes;
  }
  final root = clip.rootTrack;
  if (root != null) {
    decoded +=
        root.times.lengthInBytes +
        root.translations.lengthInBytes +
        root.rotations.lengthInBytes;
  }
  return math.max(bytes.length, decoded);
}

/// Resident budget that fits any two of at least three clips, but not all of
/// them. Cycling through those clips then forces LRU eviction and reload while
/// keeping the incoming clip alongside the pinned one.
int bakedRecipeResidentBudget(Iterable<MotionClip> clips) {
  final charges = [for (final clip in clips) bakedClipCharge(clip)]..sort();
  if (charges.isEmpty) {
    throw ArgumentError.value(clips, 'clips', 'Expected at least one clip');
  }
  if (charges.length < 3) return charges.fold<int>(0, (sum, c) => sum + c);
  return charges[charges.length - 1] + charges[charges.length - 2];
}

/// One intent step driven through the same `MotionMatch` node in both the
/// streamed baker-output player and the direct in-memory reference player.
final class BakedRecipeQuery {
  BakedRecipeQuery({
    this.localVelocity = const V3(1, 0, 0),
    this.heading = 0,
    this.phase,
    this.contacts,
    this.tags,
    this.exclude,
    this.subsets,
    this.requireContacts,
    this.dt = 1 / 30,
  }) {
    if (!dt.isFinite || dt <= 0) {
      throw ArgumentError.value(dt, 'dt', 'Expected a finite positive step');
    }
    if (!heading.isFinite ||
        !localVelocity.x.isFinite ||
        !localVelocity.y.isFinite ||
        !localVelocity.z.isFinite ||
        phase != null && !phase!.isFinite ||
        contacts != null && (contacts! < 0 || contacts! > 3) ||
        requireContacts != null &&
            (requireContacts! < 0 || requireContacts! > 3)) {
      throw ArgumentError('Invalid baked recipe query');
    }
  }

  final V3 localVelocity;
  final double heading;
  final double? phase;
  final int? contacts;
  final Set<String>? tags;
  final Set<String>? exclude;
  final Set<String>? subsets;
  final int? requireContacts;
  final double dt;

  void applyTo(AnimationInstance player) {
    player.matchIntent(
      'search',
      localVelocity: localVelocity,
      heading: heading,
      phase: phase,
      contacts: contacts,
      tags: tags,
      exclude: exclude,
      subsets: subsets,
      requireContacts: requireContacts,
    );
  }
}

/// Accounting and selections observed while driving a baked recipe.
final class BakedRecipeResult {
  const BakedRecipeResult({
    required this.databaseFingerprint,
    required this.selectedClips,
    required this.switches,
    required this.steps,
    required this.evictionsBefore,
    required this.evictionsAfter,
    required this.readsBefore,
    required this.readsAfter,
    required this.cacheHitsAfter,
    required this.pressureEventsAfter,
  });

  final String databaseFingerprint;
  final List<String?> selectedClips;
  final int switches;
  final int steps;
  final int evictionsBefore;
  final int evictionsAfter;
  final int readsBefore;
  final int readsAfter;
  final int cacheHitsAfter;
  final int pressureEventsAfter;

  int get evictionsAdded => evictionsAfter - evictionsBefore;
  int get readsAdded => readsAfter - readsBefore;
  int get distinctSelectedClips =>
      selectedClips.whereType<String>().toSet().length;

  /// Payload reads beyond the first resident load of each selected clip.
  int get reloads => math.max(0, readsAdded - distinctSelectedClips);
  bool get evicted => evictionsAdded > 0;
  bool get reloaded => reloads > 0;

  Map<String, Object?> toJson() => <String, Object?>{
    'databaseFingerprint': databaseFingerprint,
    'selectedClips': selectedClips,
    'switches': switches,
    'steps': steps,
    'evictionsBefore': evictionsBefore,
    'evictionsAfter': evictionsAfter,
    'evictionsAdded': evictionsAdded,
    'readsBefore': readsBefore,
    'readsAfter': readsAfter,
    'readsAdded': readsAdded,
    'distinctSelectedClips': distinctSelectedClips,
    'reloads': reloads,
    'evicted': evicted,
    'reloaded': reloaded,
    'cacheHitsAfter': cacheHitsAfter,
    'pressureEventsAfter': pressureEventsAfter,
  };
}

/// Drives the public [streamedDatabaseSearch] recipe with a database decoded
/// from [bakerBytes] and compares every accepted step against a direct
/// in-memory player using [inMemory] and [clips].
///
/// The [library] remains caller-owned: this function creates and disposes its
/// two players, never the library. The caller disposes [library] after no
/// player using it remains.
Future<BakedRecipeResult> driveBakedRecipe({
  required SkeletonDefinition rig,
  required MotionClip fallback,
  required MotionLibrary library,
  required Uint8List bakerBytes,
  required PoseDatabase inMemory,
  required List<MotionClip> clips,
  required List<BakedRecipeQuery> queries,
}) async {
  final decoded = decodeBakedDatabase(
    bakerBytes,
    rig: rig,
    expected: inMemory.schema,
    revisions: inMemory.revisions,
  );
  final before = library.stats;
  final streamed = streamedDatabaseSearch(rig, fallback, decoded, library);
  AnimationInstance? direct;
  try {
    direct = _directDatabaseSearch(rig, fallback, inMemory, clips);
    final selected = <String?>[];
    var switches = 0;
    for (var i = 0; i < queries.length; i++) {
      final query = queries[i];
      query.applyTo(streamed);
      await _advanceWhenLoaded(streamed, query.dt);
      query.applyTo(direct);
      direct.step(query.dt);
      final streamedStatus = streamed.matchStatus('search');
      final directStatus = direct.matchStatus('search');
      _requireSameSelection(i, streamedStatus, directStatus);
      switches = (streamedStatus['switches'] as int?) ?? switches;
      selected.add(streamedStatus['clip'] as String?);
    }
    final after = library.stats;
    return BakedRecipeResult(
      databaseFingerprint: decoded.fingerprint,
      selectedClips: List<String?>.unmodifiable(selected),
      switches: switches,
      steps: queries.length,
      evictionsBefore: before.evictions,
      evictionsAfter: after.evictions,
      readsBefore: before.reads,
      readsAfter: after.reads,
      cacheHitsAfter: after.cacheHits,
      pressureEventsAfter: after.pressureEvents,
    );
  } finally {
    direct?.dispose();
    streamed.dispose();
  }
}

/// Convenience wrapper that bakes [sources] in memory, encodes the baker
/// output and drives [driveBakedRecipe] against the same in-memory database.
Future<BakedRecipeResult> bakeAndDriveBakedRecipe({
  required SkeletonDefinition rig,
  required List<PoseSource> sources,
  required MotionClip fallback,
  required MotionLibrary library,
  required List<BakedRecipeQuery> queries,
  FeatureSchema? schema,
}) {
  final inMemory = PoseDatabase.bake(rig, sources, schema: schema);
  return driveBakedRecipe(
    rig: rig,
    fallback: fallback,
    library: library,
    bakerBytes: inMemory.encode(),
    inMemory: inMemory,
    clips: [for (final source in sources) source.clip],
    queries: queries,
  );
}

AnimationInstance _directDatabaseSearch(
  SkeletonDefinition rig,
  MotionClip fallback,
  PoseDatabase database,
  List<MotionClip> clips,
) {
  final plan = AnimationGraph(
    id: 'in-memory-baked',
    nodes: [
      Clip('fallback', fallback.id),
      MotionMatch(
        'search',
        fallback: 'fallback',
        hold: 0,
        threshold: 0,
        cooldown: 0,
        reward: 0,
      ),
    ],
    output: 'search',
  );
  final player = plan
      .compile(
        skeleton: rig,
        clips: [fallback, for (final clip in clips) if (clip.id != fallback.id) clip],
      )
      .createInstance();
  try {
    player.attachDatabase('search', database);
    return player;
  } catch (_) {
    player.dispose();
    rethrow;
  }
}

Future<void> _advanceWhenLoaded(AnimationInstance player, double dt) async {
  final before = player.snapshot().stepCount;
  for (var attempt = 0; attempt < 1024; attempt++) {
    player.step(dt);
    if (player.snapshot().stepCount > before) return;
    await Future<void>.delayed(Duration.zero);
  }
  throw StateError(
    'Baked recipe player did not finish loading within 1024 event-loop turns',
  );
}

void _requireSameSelection(
  int step,
  GraphData streamed,
  GraphData direct,
) {
  if (streamed['clip'] != direct['clip'] ||
      streamed['mirrored'] != direct['mirrored'] ||
      streamed['reason'] != direct['reason'] ||
      streamed['switches'] != direct['switches']) {
    throw StateError(
      'Baked recipe selection diverged at step $step: '
      'streamed=$streamed direct=$direct',
    );
  }
  for (final key in ['time', 'cost']) {
    final a = streamed[key], b = direct[key];
    if (a == null && b == null) continue;
    if (a is! num || b is! num || (a - b).abs() > 1e-9) {
      throw StateError(
        'Baked recipe $key diverged at step $step: '
        'streamed=$a direct=$b',
      );
    }
  }
}

/// Runs a self-contained consumer scenario against public APIs:
///
/// * bakes three tagged clips, encodes the baker output and decodes it with
///   skeleton and revision guards;
/// * rejects a stale rig, stale feature schema and stale revision;
/// * cycles `a -> b -> c -> a -> b -> c` with a two-clip resident budget and
///   asserts that eviction and payload reload occur;
/// * compares every accepted step with the direct in-memory selection;
/// * verifies that the caller-owned library is still usable after both players
///   were disposed.
///
/// The caller owns the library created inside this check; it is disposed before
/// returning. Throws [StateError] if an invariant is not observed.
Future<BakedRecipeResult> runBakedRecipeSelfCheck() async {
  final rig = SkeletonDefinition.build(
    joints: const <SkeletonJointInput>[
      SkeletonJointInput(
        id: 'root',
        name: 'Root',
        path: 'Root',
        restTranslation: <double>[0, 0, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
      SkeletonJointInput(
        id: 'tip',
        name: 'Tip',
        path: 'Root/Tip',
        parentId: 'root',
        restTranslation: <double>[0, 1, 0],
        restRotation: <double>[0, 0, 0, 1],
        restScale: <double>[1, 1, 1],
      ),
    ],
  );
  final fallback = _checkClip(rig, 'fallback');
  final clips = [
    for (final id in const ['a', 'b', 'c']) _checkClip(rig, id),
  ];
  final sources = [
    for (final clip in clips)
      PoseSource(clip, velocity: const V3(1, 0, 0), tags: {clip.id}),
  ];
  final database = PoseDatabase.bake(rig, sources);
  final bakerBytes = database.encode();

  _expectRejected(
    () => decodeBakedDatabase(
      bakerBytes,
      rig: _otherRig(),
      expected: database.schema,
      revisions: database.revisions,
    ),
    'stale rig',
  );
  _expectRejected(
    () => decodeBakedDatabase(
      bakerBytes,
      rig: rig,
      expected: FeatureSchema(offsets: const [-.2, 0, .2]),
      revisions: database.revisions,
    ),
    'stale feature schema',
  );
  final staleRevisions = Map<String, String>.from(database.revisions)
    ..[clips.first.id] = '0' * 64;
  _expectRejected(
    () => decodeBakedDatabase(
      bakerBytes,
      rig: rig,
      expected: database.schema,
      revisions: staleRevisions,
    ),
    'stale revision',
  );

  final library = await _openCheckLibrary(
    rig: rig,
    clips: clips,
    maxResidentBytes: bakedRecipeResidentBudget(clips),
  );
  try {
    final queries = [
      for (final id in const ['a', 'b', 'c', 'a', 'b', 'c'])
        BakedRecipeQuery(
          localVelocity: const V3(1, 0, 0),
          phase: .25,
          contacts: 0,
          tags: {id},
        ),
    ];
    final result = await driveBakedRecipe(
      rig: rig,
      fallback: fallback,
      library: library,
      bakerBytes: bakerBytes,
      inMemory: database,
      clips: clips,
      queries: queries,
    );
    if (result.selectedClips.join(',') != 'a,b,c,a,b,c') {
      throw StateError(
        'Unexpected baked recipe selections: ${result.selectedClips}',
      );
    }
    if (!result.evicted) {
      throw StateError('Baked recipe did not force eviction: ${result.toJson()}');
    }
    if (!result.reloaded) {
      throw StateError('Baked recipe did not reload a clip: ${result.toJson()}');
    }
    // Both recipe players are disposed; the shared library remains callable.
    final lease = await library.acquire('a');
    lease.release();
    return result;
  } finally {
    library.dispose();
  }
}

SkeletonDefinition _otherRig() => SkeletonDefinition.build(
  joints: const <SkeletonJointInput>[
    SkeletonJointInput(
      id: 'root',
      name: 'Root',
      path: 'Root',
      restTranslation: <double>[0, 1, 0],
      restRotation: <double>[0, 0, 0, 1],
      restScale: <double>[1, 1, 1],
    ),
  ],
);

MotionClip _checkClip(SkeletonDefinition rig, String id) => MotionClip(
  id: id,
  skeletonFingerprint: rig.fingerprint,
  duration: 1,
  tracks: [
    MotionTrack(
      jointIndex: 0,
      channel: MotionChannel.translation,
      interpolation: MotionInterpolation.linear,
      times: Float64List.fromList([0, 1]),
      values: Float64List.fromList([0, 0, 0, 1, 0, 0]),
    ),
  ],
);

Future<MotionLibrary> _openCheckLibrary({
  required SkeletonDefinition rig,
  required List<MotionClip> clips,
  required int maxResidentBytes,
}) async {
  final files = <String, Uint8List>{};
  final entries = <MotionClipEntry>[];
  for (final clip in clips) {
    final bytes = MotionClipCodec.encode(clip);
    final path = 'clips/${clip.id}.slmotion';
    files['baked/$path'] = bytes;
    entries.add(
      MotionClipEntry(
        id: clip.id,
        path: path,
        contentId: MotionClipCodec.inspect(bytes)['contentId'] as String,
        byteLength: bytes.length,
        duration: clip.duration,
      ),
    );
  }
  final manifest = MotionManifest(
    skeletonFingerprint: rig.fingerprint,
    clips: entries,
  );
  files['baked/manifest.json'] = Uint8List.fromList(
    utf8.encode(manifest.toJsonString()),
  );
  return MotionLibrary.open(
    skeleton: rig,
    source: MemoryMotionByteSource(files),
    manifestPath: 'baked/manifest.json',
    options: MotionLibraryOptions(maxResidentBytes: maxResidentBytes),
  );
}

void _expectRejected(void Function() action, String label) {
  try {
    action();
  } on SceneLocomotionException {
    return;
  }
  throw StateError('Baked recipe did not reject $label');
}
