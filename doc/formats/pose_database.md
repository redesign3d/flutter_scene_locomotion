# Motion matching and the SLP v1 database

Use an authored state machine for rules such as a locked interaction. Use a
`MotionMatch` node for motion where several clips can satisfy the same intent.
The authored graph is still the fallback. See the [complete
consumer](../../example/lib/scenarios/session.dart), [graph](../../example/lib/scenarios/showcase.dart)
and [fixtures](../../test/motion_matching/matching_test.dart).

## Bake offline and stream at runtime

Use `package:flutter_scene_locomotion/pose_database.dart` for Dart command-line
tools. This entry point keeps Flutter services and scene bindings out of the
baker. Use the main package entry point for the Flutter player.

Pass the decoded database, an authored fallback clip and an open motion
library to [streamedDatabaseSearch](../../example/lib/recipes.dart). The
graph checks skeleton and clip revisions against the manifest before
playback. It can start with the fallback and retain the current clip while
a selected replacement loads. Dispose the player before the library.

## Build from clips

Run these commands at the repository root after `flutter pub get`. The test
writes a reproducible one-second clip, skeleton and recipe under `build/fg`.

```sh
flutter test test/motion_matching
dart run bin/build_pose_database.dart build build/fg/recipe.json build/fg/walk.slp
dart run bin/build_pose_database.dart inspect build/fg/walk.slp
dart run bin/build_pose_database.dart validate build/fg/recipe.json build/fg/walk.slp
```

The fixture yields 60 rows × 62 floats including a reflected take. For your own
recipe use the skeleton JSON and individual encoded clips from the
[importer](../import.md). Paths resolve relative to the recipe. A recipe
contains `rig`, a nonempty `sources` array and an optional `schema` from
`FeatureSchema.toJson()`. Each source needs `file`. Other source fields are

| Field | Meaning |
| --- | --- |
| `velocity` | Local XYZ in m/s for in-place travel. Defaults to zero. Supply the actual stride velocity. |
| `tags`, `subset` | Set of required or excluded labels at query time and a named partition. The default partition is `default`. |
| `loop` | Defaults to true. Cycles accumulate root travel. Use false for actions. |
| `before`, `after` | Adjacent clip files providing missing context for a non-loop. Unavailable trajectory windows exclude boundary rows. |
| `entry`, `exit` | Arrays of [start, end] in seconds limiting legal switches. |
| `mirror`, `asymmetric` | Add a reflected version using the schema's reciprocal joint mapping. Do not reflect asymmetric takes. |

Changing the skeleton, clip content, sampling rate, feature profile, weights
or preprocessing requires a fresh bake. The validation command rebakes and
compares the result. Inspect and search can read just the database. Keep
source motion bytes in the separate library. Attach only after registering
matching clip IDs, including newly imported motions.

## Coordinate and time contract

Use metres, seconds, radians, +Y up, forward −Z. Observe the actual
collision-resolved placement and pre-IK pose in `TrajectoryHistory.observe`.
A foot contact bit describes the source pose (left 1, right 2).
Solved contacts are separate. Pass attachment identity and teleport flags
so a new platform or discontinuity cannot introduce a velocity spike.
The default ring retains 96 samples with a 0.25 s maximum gap.

Use `TrajectoryPredictor.predict` with a detached collision world for moving
supports, or supply future `PathSample` values relative to the present.
The predictor steps a copy of the motor. Interpolate angles on the short arc.
The default profile samples at 30 Hz and specifies offsets −0.4, −0.2, 0,
0.2, 0.4, 0.6 s. The descriptor uses the current actor basis.

| Channels in order | Width |
| --- | --- |
| Linear velocity, yaw rate, phase sine/cosine, left/right contact | 8 |
| Position, velocity and heading sine/cosine for each offset | 8 per offset |
| Position and velocity per selected joint | 6 per joint |

Offline values must be finite. A missing live channel is NaN internally.
Normalize with the baked mean and standard deviation (default floor 0.05).
Skip missing channels and reject coverage below 10% of enabled weight by
default. Set weights per group using `FeatureSchema.groups`. A filter
override replaces that group's default. Weight each squared difference once.

## Binary layout

Numbers are little endian. Offsets below start at zero.

| Offset | Payload |
| --- | --- |
| 0 | Three ASCII bytes SLP followed by byte 1 |
| 4 | Unsigned 32-bit header byte length H |
| 8 | H bytes canonical UTF-8 JSON with rig fingerprint, schema, mean, sd and ordered takes. Takes contain clip revisions and contiguous row ranges. |
| 8 + H | N × 5 bytes, each an unsigned 32-bit sample tick followed by one flag byte. Left 1, right 2, entry 4, exit 8. Divide tick by Hz for seconds. |
| 8 + H + 5N | N × width normalized binary32 values in row order |
| Last 32 bytes | SHA-256 of preceding bytes |

`PoseDatabase.decode` checks layout, integrity, schema, bounds, statistics
and rows. Pass `skeleton`, `expected` and `revisions` to enforce application
expectations. Treat corrupt or incompatible content as a load failure. Keep
the fallback graph available and rebuild from the trusted source recipe.

## Query and integrate

`PoseSearch.find` returns ranked hits, component costs, eligibility counts,
visited/pruned counts and a nullable best hit. Filter tags, subset, legal
entry and required contacts before scoring. Add contact mismatch, switch and
recent-use penalties. Subtract the reward only for the continuing row.
The default 32-row block index bounds the squared distance with per-channel
ranges. All omitted penalties are nonnegative. The continuation block stays
eligible for inspection. Equal costs sort by clip ID, time, then original
before reflected. `exhaustive: true` disables pruning.

1. Add `MotionMatch('search', fallback: 'gait')` as a normal graph node.
   Reference it from the required state or blend. Compile once per rig.
2. Call `instance.attachDatabase('search', db)` outside the update loop.
   The instance validates source revisions. A plain graph needs no database.
3. Before stepping, pass `matchIntent` with observed history, actor-local
   velocity, planned path and constraints. Use `locked` for actions with
   movement authority, `teleport` for a discontinuity and `enabled` to
   compare against the fallback. Default interval 0.1 s, horizon 0.6 s,
   minimum hold 0.2 s, cooldown 0.2 s, inertia 0.15 s.
4. Inspect `matchStatus` for the selected offset, reason and scores. Keep
   advancing a legal previous choice while the selected payload loads.
   Empty filters or absent data use the authored path. Apply root travel
   once through the [world controller](../world.md).
5. Reattach the same database before restoring a matching checkpoint. Save
   the host motor and any external world state alongside the instance.
   Dispose the instance before its shared graph and asset library.

See [search measurements](../../docs/performance.md) for what the index
saves on clustered data and what happens when all costs tie.
