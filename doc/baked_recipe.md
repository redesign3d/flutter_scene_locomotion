# Baked motion-matching recipe

`example/lib/baked_recipe.dart` drives the public `streamedDatabaseSearch`
recipe with a `PoseDatabase` decoded from offline baker output. It shows how to
keep a caller-owned `MotionLibrary`, force budget eviction and payload reload,
compare streamed selection with direct in-memory selection, and reject stale
rig, feature-schema and clip-revision combinations.

## Related formats and commands

- `doc/formats/pose_database.md` describes the `.slp` database format and
  `bin/build_pose_database.dart`.
- `example/lib/recipes.dart` provides `streamedDatabaseSearch`, which attaches
  a decoded database to a `MotionMatch` node and leaves the shared library
  caller-owned.
- `doc/formats/graph.md` covers frame ownership, asynchronous library loading
  and `MotionLibrary` lifetime rules.

The baker can be run as:

```sh
dart run bin/build_pose_database.dart build <recipe.json> <out.slp>
dart run bin/build_pose_database.dart inspect <out.slp>
dart run bin/build_pose_database.dart validate <out.slp>
```

At runtime, read those `.slp` bytes from a file or asset and pass them to
`decodeBakedDatabase` or `driveBakedRecipe`.

## Public helpers in `example/lib/baked_recipe.dart`

### `decodeBakedDatabase`

```dart
PoseDatabase decodeBakedDatabase(
  Uint8List bytes, {
  required SkeletonDefinition rig,
  FeatureSchema? expected,
  Map<String, String>? revisions,
});
```

This is a thin, guarded wrapper around `PoseDatabase.decode`. Always pass the
current skeleton and, where available, the expected schema and clip content
revisions. It rejects, with `SceneLocomotionException`:

- a skeleton fingerprint or joint range that does not match the database
  (`stale rig or feature layout`);
- a feature schema signature that differs from `expected`;
- a clip revision (content id) that differs from the clip currently installed
  in the graph or library.

`MotionMatch.attachDatabase` performs the same database-to-rig and
database-to-library revision checks when the database is attached, reporting
`database skeleton mismatch` or `stale or absent motion`. Do not bypass these
checks by decoding with `skeleton: null` or attaching a database from another
bake.

### `driveBakedRecipe`

```dart
Future<BakedRecipeResult> driveBakedRecipe({
  required SkeletonDefinition rig,
  required MotionClip fallback,
  required MotionLibrary library,
  required Uint8List bakerBytes,
  required PoseDatabase inMemory,
  required List<MotionClip> clips,
  required List<BakedRecipeQuery> queries,
});
```

The driver:

1. Decodes `bakerBytes` with `decodeBakedDatabase`, guarding the current `rig`,
   `inMemory.schema` and `inMemory.revisions` (or the caller's explicit guards
   when `decodeBakedDatabase` is used directly).
2. Creates the streamed player through the real public
   `streamedDatabaseSearch` recipe and attaches the decoded database.
3. Creates a direct in-memory comparison player with the same graph nodes and
   the same database, but with `inMemory` and all `clips` compiled directly so
   every selection is immediately resident.
4. Applies each `BakedRecipeQuery` to both players. A streamed step that is
   waiting for a clip lease yields to the event loop and retries without
   advancing the direct player, so both players advance exactly once per
   accepted step.
5. Compares `clip`, `time`, `mirrored`, `reason`, `switches` and `cost` from
   `matchStatus('search')` after every accepted step. Any divergence throws
   `StateError`.
6. Disposes both players in a `finally` block. It **never disposes `library`**.

`BakedRecipeQuery` sets the same `MotionMatch` intent on both players:
`localVelocity`, `heading`, `phase`, `contacts`, `tags`, `exclude`, `subsets`,
`requireContacts` and the fixed step `dt`. The default step is `1 / 30` s.

`BakedRecipeResult` records the decoded fingerprint, selected clips, switch
count, and `MotionLibraryStats` deltas (`evictions`, payload `reads`,
`cacheHits`, `pressureEvents`). Its getters expose `evictionsAdded`,
`readsAdded`, `distinctSelectedClips`, `reloads`, `evicted` and `reloaded`.

For the common case where the in-memory database and each clip are already in
hand, `bakeAndDriveBakedRecipe` bakes `sources`, encodes the database and calls
`driveBakedRecipe` with those same objects:

```dart
Future<BakedRecipeResult> bakeAndDriveBakedRecipe({
  required SkeletonDefinition rig,
  required List<PoseSource> sources,
  required MotionClip fallback,
  required MotionLibrary library,
  required List<BakedRecipeQuery> queries,
  FeatureSchema? schema,
});
```

## Driven usage

A consumer using baker output on disk (or in an asset bundle) keeps the
manifest and clip payloads aligned with the database. The library must be
opened by the caller with a budget that permits the desired residency.

```dart
// Bake or load the database and the matching clip manifest. The in-memory
// database below is only the reference used to prove selections agree.
final inMemory = PoseDatabase.bake(rig, sources);
final bakerBytes = inMemory.encode(); // or File(...).readAsBytesSync()

final library = await MotionLibrary.open(
  skeleton: rig,
  source: source,
  manifestPath: 'baked/manifest.json',
  options: const MotionLibraryOptions(
    maxResidentBytes: 2 * clipCharge, // two clips resident, not three
  ),
);
try {
  final result = await driveBakedRecipe(
    rig: rig,
    fallback: fallback,
    library: library,
    bakerBytes: bakerBytes,
    inMemory: inMemory,
    clips: [for (final source in sources) source.clip],
    queries: [
      for (final id in ['a', 'b', 'c', 'a', 'b', 'c'])
        BakedRecipeQuery(tags: {id}, phase: .25, contacts: 0),
    ],
  );
  // result.evicted and result.reloaded describe the forced cache churn;
  // result.evictionsAdded / result.reloads are available for assertions/logs.
} finally {
  library.dispose(); // caller owns the library, after all players are disposed
}
```

Each clip in the manifest must point at the clip payload whose `contentId`
matches the database revision and whose `byteLength` matches the encoded
payload. `MotionClipCodec.inspect(bytes)['contentId']` and `bytes.length` are
the values to place in `MotionClipEntry`.

## Forcing eviction and reload

An LRU eviction is observed only when loading a new clip would exceed
`MotionLibraryOptions.maxResidentBytes` while the currently playing clip is
pinned by its lease. With direct replacement in `MotionMatch`, the incoming
clip must be able to publish alongside the pinned outgoing clip:

- use at least three clips in the cycle (`a -> b -> c -> a -> ...`);
- choose a resident budget that fits any two clips but not all three;
- do not preload the whole cycle, and do not raise the budget beyond the sum of
  the cycle's charges.

`bakedClipCharge(clip)` computes the same `max(encoded bytes, decoded numeric
arrays)` charge used by `MotionLibrary`. `bakedRecipeResidentBudget(clips)`
returns the sum of the two largest charges when at least three clips are
supplied. Cycling through those clips then evicts the least-recently-used
unpinned resident and causes the next visit to that clip to read and decode its
payload again (`MotionLibraryStats.reads` increases, `evictions` increases, and
`BakedRecipeResult.reloads` is positive).

If `MotionLibraryOptions.deferPublication` is enabled, the player's step pumps
`publishPending` before evaluation. The driver's event-loop retry loop is
intended for asynchronous `MotionByteSource` implementations; it does not
cancel loaded leases or dispose the library. A library `reset()` invalidates
pending loads with `stale_generation` and is not part of this recipe's eviction
path.

## Stale guards and error handling

- **Stale rig:** decode with the current `SkeletonDefinition`. A foreign rig
  fails `decodeBakedDatabase` and `attachDatabase`.
- **Stale feature layout:** pass `expected: inMemory.schema` or the schema
  recorded for the baker output. A changed offset/joint layout fails decode.
- **Stale revision:** pass `revisions` matching the installed manifest clips.
  A clip whose content id changed since the bake fails decode and
  `attachDatabase`.
- **Wrong library lifetime:** both recipe players are disposed before
  `driveBakedRecipe` returns. The library remains usable; only the caller
  disposes it. Disposing the library while a player still holds leases is a
  caller error (`stale_generation`/pending-load failures).

The driver does not swallow exceptions. Decode/attach/library failures remain
`SceneLocomotionException` with diagnostics; a selection mismatch throws
`StateError` with both status maps in the message.

## Self-contained check

`runBakedRecipeSelfCheck()` in `example/lib/baked_recipe.dart` runs the whole
scenario with a small synthetic two-joint rig and three tagged clips:

- bakes the database, encodes the baker bytes, and decodes with guards;
- asserts stale rig, stale feature schema and stale revision are rejected;
- opens a caller-owned library whose budget holds two of the three clips;
- drives `a -> b -> c -> a -> b -> c` through `driveBakedRecipe`;
- asserts the selected clip order, at least one eviction and at least one
  payload reload, while every accepted step matches the direct in-memory
  selection;
- acquires and releases a clip after both players are disposed to confirm the
  library was not disposed by the recipe, then disposes it itself.

It throws `StateError` if any invariant is not observed and returns the
`BakedRecipeResult` otherwise.
