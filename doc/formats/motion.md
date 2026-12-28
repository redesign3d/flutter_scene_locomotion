# Motion storage format (v1.0)

`flutter_scene_locomotion` stores reusable animation samples in two animation-only
artifacts:

1. a versioned UTF-8 JSON **manifest** (`MotionManifest`), and
2. one little-endian binary **clip payload** per motion (`MotionClipCodec`).

Mesh, material, texture, skin palette and character placement data are never
written into either artifact; those stay in the character asset. The manifest
only lists relative payload paths and metadata, so a library is inspectable
without decoding any pose tracks.

Implementation:

- `lib/src/serialization/motion_manifest.dart` — `MotionManifest`,
  `MotionClipEntry`
- `lib/src/serialization/motion_clip_codec.dart` — `MotionClipCodec`
- `bin/inspect_motion.dart` — human-readable inspection command

All multi-byte integers are unsigned little-endian unless a field is a signed
IEEE-754 `binary64` float (`f64le`). All text is strict UTF-8 (invalid byte
sequences are rejected, not replaced).

## Canonical controls

| Field | Value |
|---|---|
| Units | `time: seconds`, `length: metres`, `angle: radians`; quaternions `[x, y, z, w]`; basis right-handed `+Y` up, `-Z` forward |
| Clip magic | ASCII `SLMOTION` (8 bytes) |
| Clip version | major `1`, minor `0` |
| Manifest schema | `schemaVersion: 1` |
| Deterministic content ID | SHA-256 of the complete clip payload with the 32-byte content ID field zeroed, formatted as 64 lowercase hex characters; also embedded in the header |
| Codec IDs | `1` — canonical codec for each section kind; `2` — compressed quantized clip codec in the `COMPRESSED` section (id 9), see [Compressed clip codec](#compressed-clip-codec-codec-id-2) |
| Alignment | Desktop offsets are 8-byte aligned; section descriptors and tables are fixed stride |

`codec = 1` means, by section:

| Section | Codec `1` meaning |
|---|---|
| `META` | UTF-8 compact JSON object |
| `TRACKS`, `CURVES`, `MARKERS`, `CONTACTS`, `ROOT` | fixed-record table described below |
| `STRINGS` | concatenated UTF-8 bytes referenced by offset/length |
| `DATA` | raw IEEE-754 `f64le` arrays |

Track, curve and root descriptors carry explicit `timeCodec` and value codec
fields; only codec `1` (`f64le`, eight bytes per value) is defined in the
canonical track/curve/root codecs. Unknown codec IDs are rejected. Codec `2` is
defined only for the optional-addition required section `COMPRESSED` (id 9);
when present, the payload is a codec 2 compressed clip payload (below). Codec 1
payloads (no `COMPRESSED` section) remain byte-identical.

## Limits enforced before allocation

| Limit | Value |
|---|---|
| Maximum clip payload size | 256 MiB (`motionMaxPayloadBytes`) |
| Maximum sections per clip | 64 |
| Maximum tracks per clip | 65,536 |
| Maximum scalar curves per clip | 65,536 |
| Maximum markers per clip | 262,144 |
| Maximum contact windows per clip | 65,536 |
| Maximum keys per channel array (track, curve or root track) | 1,000,000 |
| Maximum META JSON or STRINGS table | 16 MiB |
| Maximum manifest clips | 1,000,000 |
| Maximum manifest path length | 1,024 characters |
| Maximum clip, curve, marker and contact-window ID length | 512 characters |
| Maximum skeleton fingerprint length | 1,024 characters |

Every count and byte range is checked against the actual payload length and
these bounds before a descriptor list or `Float64List` is allocated. Declared
sizes or counts above the limits fail with a `motion.unsafe_size` diagnostic.
The encoder enforces the same record, key-count, payload-size and ID bounds
before writing bytes: a clip the decoder would reject for exceeding any of
these limits also fails `MotionClipCodec.encode` with `motion.unsafe_size` (or
`motion.invalid_field` for an over-long or non-printable ID), so accepted
clips round-trip.

---

## Clip payload layout (v1.0)

### Fixed header — 72 bytes

| Offset | Size | Field | Value / meaning |
|---:|---:|---|---|
| 0 | 8 | `magic` | ASCII `SLMOTION` |
| 8 | 2 | `major` | `1` |
| 10 | 2 | `minor` | `0` |
| 12 | 4 | `headerBytes` | `72` |
| 16 | 4 | `flags` | bit 0 = has root track; bits 1..31 must be `0` (unknown required feature) |
| 20 | 8 | `totalLength` | exact payload byte length including header, tables, sections and padding; encoded as two little-endian 32-bit words (low word at 20, high word at 24) so web/dart2js builds never use 64-bit `ByteData` accessors; high word must be zero for v1.0 |
| 28 | 4 | `sectionCount` | `1..64`; canonical writer emits `8` |
| 32 | 4 | `sectionTableOffset` | `72` |
| 36 | 4 | `sectionTableBytes` | `sectionCount * 32` |
| 40 | 32 | `contentId` | raw SHA-256 digest, computed with these 32 bytes treated as zero |
| 72 | — | end of fixed header | section table starts here |

### Section descriptor — 32 bytes each

The table starts at byte 72 and has `sectionCount` records. Canonical section
order is ascending ID: `META(1)`, `TRACKS(2)`, `CURVES(3)`, `MARKERS(4)`,
`CONTACTS(5)`, `ROOT(6)`, `STRINGS(7)`, `DATA(8)`.

| Offset | Size | Field | Meaning |
|---:|---:|---|---|
| 0 | 4 | `id` | section ID; unknown IDs without bit 31 set are required extensions and rejected |
| 4 | 4 | `codec` | `1` for the canonical codec of that section |
| 8 | 4 | `flags` | must be `0` |
| 12 | 4 | `offset` | absolute byte offset from payload start; 8-byte aligned |
| 16 | 4 | `length` | section content bytes, excluding alignment padding |
| 20 | 4 | `count` | record count, or byte/element count for META/STRINGS/DATA |
| 24 | 4 | `stride` | fixed record size in bytes (`0` for non-record sections) |
| 28 | 4 | `reserved` | must be `0` |

Section content starts at or after `72 + sectionTableBytes`; ranges must be
inside `totalLength`, 8-byte aligned at the start, and non-overlapping.
Sections are padded to the next 8-byte boundary; `totalLength` includes the
final padding. Unknown section IDs with bit 31 (`0x80000000`) set are optional
extensions: their range is validated and their bytes are skipped. All eight
canonical sections (`META(1)`..`DATA(8)`) must be present exactly once, even
when empty. Section `COMPRESSED` (id 9, codec `2`) is an additive known required
section; a payload containing it is a compressed codec 2 clip payload and its
`TRACKS` section must be empty.

### Section `META` (id 1)

`count = 1`, `length = 1..16 MiB`. Content is compact UTF-8 JSON with object
keys sorted recursively (the same canonical JSON used by `toJsonString`).
Required fields:

| Field | Type | Constraint |
|---|---|---|
| `id` | string | non-empty printable, <= 512 characters |
| `skeletonFingerprint` | string | non-empty printable, <= 1,024 characters, must equal `SkeletonDefinition.fingerprint` at decode |
| `duration` | number | finite, `>= 0`, seconds |
| `units` | object | exactly `{"time":"seconds","length":"metres","angle":"radians"}` |
| `sourceTimebase` | object | `kind` is `seconds`, `frames` (requires positive finite `fps`) or `ticks` (requires positive finite `ticksPerSecond`); extra finite JSON fields are preserved |
| `rootPolicy` | string | `inPlace` (no root track) or `rootTrack` (root track present); must match `ROOT` section |
| `metadataReferences` | object | optional (default `{}`); reference values must be relative, platform-neutral strings/hashes, never absolute POSIX/Windows paths or backslash paths |
| `metadata` | object | optional (default `{}`); authored JSON metadata; round-trips unchanged |

`requiredExtensions`, when present, is a list of feature identifiers. v1.0
supports none, so any entry fails with
`motion.unsupported_required_extension`. Unknown JSON keys are optional and
ignored. If `metadata` contains `rootPolicy`, `sourceTimebase` or
`metadataReferences`, it must equal the corresponding META field so decode →
encode is stable.

`sourceTimebase`, `rootPolicy` and `metadataReferences` are carried in the
clip's `metadata` map when supplied by the caller; defaults (`{"kind":
"seconds"}`, derived from the root track, `{}`) are materialised only in META
and are not injected into decoded metadata.

### Section `TRACKS` (id 2)

`length = count * 48`. Tracks must be strictly sorted by `jointIndex`, then
channel code (`translation=0`, `rotation=1`, `scale=2`), with no duplicate
channel per joint. Each record:

| Offset | Size | Field | Meaning |
|---:|---:|---|---|
| 0 | 4 | `jointIndex` | runtime skeleton joint index, validated `< skeleton.jointCount` in `decode` |
| 4 | 1 | `channel` | `0 translation`, `1 rotation`, `2 scale` |
| 5 | 1 | `interpolation` | `0 constant`, `1 step`, `2 linear`, `3 cubicSpline` |
| 6 | 2 | `reserved` | `0` |
| 8 | 4 | `keyCount` | keys; `>= 1` |
| 12 | 4 | `valueCount` | `keyCount * components * (cubic ? 3 : 1)` |
| 16 | 4 | `componentCount` | `3` for translation/scale, `4` for rotation |
| 20 | 4 | `timeCodec` | `1` (`f64le`) |
| 24 | 4 | `valueCodec` | `1` (`f64le`) |
| 28 | 4 | `timeOffset` | absolute offset into `DATA`, 8-byte aligned |
| 32 | 4 | `timeLength` | `keyCount * 8` |
| 36 | 4 | `valueOffset` | absolute offset into `DATA`, 8-byte aligned |
| 40 | 4 | `valueLength` | `valueCount * 8` |
| 44 | 4 | `reserved` | `0` |

Times are seconds, finite, non-negative and strictly increasing. Values are finite; cubic
layout per key is in-tangent, value, out-tangent with `componentCount`
components each (glTF CUBICSPLINE order, as in SL-005).

### Section `CURVES` (id 3)

`length = count * 40`. Scalar control curves, in source order. Each record:

| Offset | Size | Field | Meaning |
|---:|---:|---|---|
| 0 | 4 | `idOffset` | absolute offset into `STRINGS` |
| 4 | 4 | `idLength` | UTF-8 byte length |
| 8 | 1 | `interpolation` | `0..3` |
| 9 | 3 | `reserved` | `0, 0, 0` |
| 12 | 4 | `keyCount` | `>= 1` |
| 16 | 4 | `timeCodec` | `1` |
| 20 | 4 | `valueCodec` | `1` |
| 24 | 4 | `timeOffset` | absolute `DATA` offset, 8-byte aligned |
| 28 | 4 | `timeLength` | `keyCount * 8` |
| 32 | 4 | `valueOffset` | absolute `DATA` offset, 8-byte aligned |
| 36 | 4 | `valueLength` | `keyCount * (cubic ? 3 : 1) * 8` |

Scalar curves have one component per key (three values per key for cubic:
in-tangent, value, out-tangent). Times are non-negative, strictly increasing
and all values finite. Curve IDs must be non-empty printable strings of at
most 512 characters, matching `MotionClipCodec.encode`.

### Section `MARKERS` (id 4)

`length = count * 48`. Markers, in source order. Each record:

| Offset | Size | Field | Meaning |
|---:|---:|---|---|
| 0 | 4 | `idOffset` | absolute `STRINGS` offset |
| 4 | 4 | `idLength` | UTF-8 byte length |
| 8 | 4 | `boneOffset` | `0` when `bone == null` |
| 12 | 4 | `boneLength` | `0xFFFFFFFF` sentinel for `null`, else byte length |
| 16 | 4 | `sideOffset` | `0` when `side == null` |
| 20 | 4 | `sideLength` | `0xFFFFFFFF` sentinel for `null`, else byte length |
| 24 | 8 | `time` | `f64le`, finite seconds |
| 32 | 8 | `confidence` | `f64le`, finite |
| 40 | 4 | `metadataOffset` | absolute `STRINGS` offset of canonical JSON object |
| 44 | 4 | `metadataLength` | UTF-8 byte length (at least 2, `{}` when empty) |

Marker IDs must be non-empty printable strings of at most 512 characters
(shared encoder/decoder limit).

### Section `CONTACTS` (id 5)

`length = count * 40`. Contact windows, in source order. Each record:

| Offset | Size | Field | Meaning |
|---:|---:|---|---|
| 0 | 4 | `idOffset` | absolute `STRINGS` offset |
| 4 | 4 | `idLength` | UTF-8 byte length |
| 8 | 4 | `sideOffset` | absolute `STRINGS` offset |
| 12 | 4 | `sideLength` | UTF-8 byte length |
| 16 | 8 | `startTime` | `f64le`, finite seconds |
| 24 | 8 | `endTime` | `f64le`, finite seconds |
| 32 | 1 | `loaded` | `0` or `1` |
| 33 | 7 | `reserved` | `0` |

Windows must satisfy finite `0 <= startTime <= endTime`; SL-005 validation does not constrain the end to the clip duration. Contact-window IDs must be non-empty printable strings of at most 512 characters.

### Section `ROOT` (id 6)

`count` is `0` or `1`, matching header flag bit 0. When present,
`length = 48`:

| Offset | Size | Field | Meaning |
|---:|---:|---|---|
| 0 | 4 | `jointIndex` | runtime skeleton joint index |
| 4 | 4 | `reserved` | `0` |
| 8 | 4 | `keyCount` | `>= 1` |
| 12 | 4 | `timeCodec` | `1` |
| 16 | 4 | `translationCodec` | `1` |
| 20 | 4 | `rotationCodec` | `1` |
| 24 | 4 | `timeOffset` | absolute `DATA` offset, 8-byte aligned |
| 28 | 4 | `timeLength` | `keyCount * 8` |
| 32 | 4 | `translationOffset` | absolute `DATA` offset, 8-byte aligned |
| 36 | 4 | `translationLength` | `keyCount * 3 * 8` |
| 40 | 4 | `rotationOffset` | absolute `DATA` offset, 8-byte aligned |
| 44 | 4 | `rotationLength` | `keyCount * 4 * 8` |

### Section `STRINGS` (id 7)

`count == length`, `length <= 16 MiB`. A concatenation of strict UTF-8 string
bytes. Writer order is deterministic and deduplicated:
curve IDs, marker IDs/bone/side/metadata JSON, contact IDs/sides. Offsets in
records are absolute payload offsets inside this section. Empty strings have
length `0`; `null` uses the `0xFFFFFFFF` length sentinel with offset `0`.

### Section `DATA` (id 8)

`length` is a multiple of 8, `count = length / 8`. Raw IEEE-754 `f64le`
values referenced by absolute offset from `TRACKS`, `CURVES` and `ROOT`.
Canonical writer order: for each track in order `times` then `values`; for each
curve in order `times` then `values`; for the root track `times`,
`translations`, `rotations`.

### Encoding order and determinism

The canonical writer emits fixed section order, sorted META JSON keys, deduped
string order as above, descriptor order as the clip lists are supplied
(TRACKS must already be sorted; CURVES/MARKERS/CONTACTS preserve list order),
and writes no platform paths or run timestamps. Encoding the same `MotionClip`
twice produces byte-identical output. Changing one clip's content never changes
another clip's payload; the manifest entry for an unrelated clip stays
byte-identical. The character asset is a separate file and is never opened or
modified by clip encoding.

---

## Compressed clip codec (codec id 2)

A codec 2 clip payload keeps the exact 72-byte `SLMOTION` header (magic, major
`1`, minor `0`, `headerBytes = 72`, flags bit 0 = has root track, other flag
bits `0`), the same `contentId` rule (SHA-256 of the complete payload with bytes
40..72 zeroed) and the same `META`, `CURVES`, `MARKERS`, `CONTACTS`, `ROOT`,
`STRINGS` and `DATA` layouts as codec 1. It differs only by adding the
`COMPRESSED` section:

| Section | ID | Codec | Count | Stride | Content |
|---|---:|---:|---|---:|---|
| `COMPRESSED` | 9 | 2 | byte length | 0 | compact quantized track body (`SLQ1`) |

The canonical writer emits sections in ascending ID order `1..9`, an empty
`TRACKS` section (`count = 0`, `length = 0`) and the `COMPRESSED` body after
`DATA`. `META` carries the same fields and metadata as codec 1, so markers,
curves, contact windows, root track and metadata round-trip unchanged. All
absolute `STRINGS`/`DATA` offsets inside `CURVES`, `MARKERS`, `CONTACTS` and
`ROOT` records point at the codec 2 payload's own sections. Codec 1 readers
reject the unknown required section id 9 with
`motion.unsupported_required_feature`; codec 2 readers accept both codecs
transparently (`MotionClipCodec.decode`, `MotionLibrary`, `inspect`).

### Compressed body (`SLQ1`)

All integers are unsigned little-endian; floats are IEEE-754 `f64le`.

| Offset | Size | Field | Meaning |
|---:|---:|---|---|
| 0 | 4 | `magic` | ASCII `SLQ1` |
| 4 | 2 | `bodyVersion` | `1` |
| 6 | 2 | `reserved` | `0` |
| 8 | 8 | `duration` | finite, `>= 0`, seconds; equals META `duration` |
| 16 | 4 | `skeletonFingerprintLength` | `1..1024` UTF-8 bytes |
| 20 | 4 | `clipIdLength` | `1..512` UTF-8 bytes |
| 24 | 4 | `trackCount` | `0..65536` (`motionMaxTrackRecords`) |
| 28 | 4 | `reserved` | `0` |
| 32 | ... | strings | strict UTF-8 `skeletonFingerprint`, then `clipId` |
| ... | ... | tracks | `trackCount` variable-length track records, sorted strictly by `jointIndex` then channel | 

Each track record:

| Size | Field | Meaning |
|---:|---|---|
| 4 | `jointIndex` | runtime joint index, validated `< skeleton.jointCount` at decode |
| 1 | `channel` | `0 translation`, `1 rotation`, `2 scale` |
| 1 | `interpolation` | `0 constant`, `1 step`, `2 linear`, `3 cubicSpline` |
| 1 | `quantMode` | `0 f64`, `1 u16`, `2 u32` |
| 1 | `flags` | `0` (reserved) |
| 4 | `keyCount` | `>= 1`, `<= 1,000,000` |
| 4 | `valueStride` | `components * (cubicSpline ? 3 : 1)` |
| `8 * 2 * components` | `bounds` | present when `quantMode != 0`: `[min, max]` per component, finite, `min <= max` |
| `8 * keyCount` | `times` | `f64le` seconds, finite, non-negative, strictly increasing |
| `values` | values | `keyCount * valueStride` values: `f64le` (`quantMode 0`), `u16le` (`quantMode 1`) or `u32le` (`quantMode 2`) |

Rules:

- `cubicSpline` tracks use `quantMode 0` (`f64`) and retain all keys/tangents
  unchanged; `constant` and zero-duration tracks require exactly one key.
- Quantized value at component `c` with code `i` in `0..maxCode` (65535 for
  `u16`, 4294967295 for `u32`) is
  `min_c + (max_c - min_c) * (i / maxCode)`, with code `0` returning `min_c`
  and code `maxCode` returning `max_c` exactly. Rotation keys are normalized
  and sign-continued along the track before quantization and normalized again
  when materialized; sampling uses the same shortest-arc slerp and cubic
  Hermite semantics as codec 1. Translation/scale keys are component-wise
  bounded per track.
- Bodies are rejected (`motion.truncated`, `motion.invalid_times`,
  `motion.invalid_track_order`, `motion.invalid_descriptor`,
  `motion.unsafe_size`, `motion.non_finite`, `motion.invalid_range`) for any
  range, count, order, finiteness, stride, quant code or trailing-byte
  violation before allocating value arrays. `inspect` validates the body
  structurally without a skeleton; `decode` and `CompressedClipDecoder` check
  `skeletonFingerprint` and joint index ranges.
- `CompressedClipDecoder` (`lib/src/animation/motion_clip_decode.dart`) samples
  the `SLQ1` body directly into caller `PoseBuffer` slots with one binary search
  per track (`O(tracks * log keys)`) and no full pose-track expansion; its
  materialized tracks equal `MotionClipCodec.decode` output.
- The direct decoder (`CompressedClipDecoder`, `MotionClipDecode.decode`,
  `MotionClipDecode.readBody`) validates the same codec 2 envelope rules as
  full `MotionClipCodec.decode` before sampling: header/version/flags/limits,
  content ID, section table and per-section codec/stride/count/length ranges,
  required sections, section overlap, META required fields/consistency,
  `TRACKS` empty requirement, ROOT-policy consistency and body
  clip-id/fingerprint/duration equality with META. It does not parse
  curve/marker/contact payload contents (those are not needed for pose
  sampling); full decode validates them too.

## Manifest layout (schemaVersion 1)

UTF-8 JSON object, compact and canonical on write (keys sorted recursively):

```json
{
  "schemaVersion": 1,
  "skeletonFingerprint": "…",
  "clips": [
    {
      "id": "idle",
      "path": "clips/idle.motion",
      "contentId": "…64 lowercase hex…",
      "byteLength": 1234,
      "duration": 2.0,
      "metadata": {}
    }
  ],
  "metadata": {}
}
```

Rules:

- `skeletonFingerprint` is required, non-empty, printable and at most 1,024
  characters.
- `clips` is required. IDs must be unique within the manifest. Entries keep
  manifest order on round-trip.
- `path` is required, manifest-relative, `/` separated, `1..1024` characters,
  with no leading `/`, no `\`, no `:`, no empty/`.`/`..` segments. The reader
  never resolves absolute or platform paths.
- `contentId` is required, printable non-whitespace ASCII up to 256 characters.
  Codec-written manifests use the payload's embedded SHA-256 hex digest.
- `byteLength` is required, positive, and no greater than the 256 MiB payload
  limit; `duration` is finite and non-negative.
- Entry `metadata` is optional (default `{}`) and must be finite JSON.
- `requiredExtensions` at the top level or entry level is rejected when it
  names a feature the reader does not support (v1.0 supports none).
- Unknown top-level and entry fields are optional extensions: they are ignored
  safely and not preserved across a v1 write. Unknown *required* fields are
  represented by `requiredExtensions` (and in payloads by header flags, section
  IDs without bit 31, or META `requiredExtensions`), which are rejected.
- Reading `MotionManifest.fromJson` / `fromJsonString` allocates only catalog
  metadata. It never reads a payload path, so it decodes zero pose tracks.

### Migration of schemaVersion 0

Schema 0 is the pre-freeze legacy manifest layout:

```json
{
  "version": 0,
  "rig": {"fingerprint": "…"},
  "tracks": [
    {
      "id": "idle",
      "file": "clips/idle.motion",
      "hash": "sha256:…",
      "size": 1234,
      "length": 2.0,
      "meta": {}
    }
  ],
  "meta": {}
}
```

`MotionManifest.fromJson` migrates it in memory to the v1 object model:
`version` → `schemaVersion: 1`, `rig.fingerprint` →
`skeletonFingerprint`, `tracks` → `clips`, `file` → `path`, `hash` (an
optional `sha256:` prefix is stripped) → `contentId`, `size` → `byteLength`,
`length` → `duration`, `meta` → `metadata` (top-level and per entry). All v1
validation rules apply after mapping; missing or malformed fields fail with a
structured diagnostic. `toJson`/`toJsonString` always write canonical schema 1.

Schema versions below 0 or above 1 are rejected with
`motion.unsupported_version`; there is no silent downgrade.

### Binary version policy

Major version must be `1`; minor must be `<= 0` in this reader. Other major or
newer minor versions fail with `motion.unsupported_version` before section
parsing. The schema versioning mechanism for future revisions is additive:
optional unknown sections (bit 31 set), optional unknown JSON keys, and
optional fields are ignored, while unknown required flags, required section
IDs, required extensions and incompatible codecs are rejected.

---

## Failure diagnostics

Format errors throw `SceneLocomotionException` with stage `serialization` and
one `Diagnostic` (severity `error`). Stable codes include:

`motion.truncated`, `motion.bad_magic`, `motion.unsupported_version`,
`motion.unsupported_required_feature`, `motion.unsupported_required_extension`,
`motion.checksum_mismatch`, `motion.invalid_header`,
`motion.invalid_descriptor`, `motion.invalid_range`, `motion.unsafe_size`,
`motion.invalid_length`, `motion.non_finite`, `motion.invalid_times`,
`motion.invalid_track_order`, `motion.invalid_track`,
`motion.invalid_root_policy`, `motion.invalid_utf8`, `motion.invalid_json`,
`motion.invalid_metadata`, `motion.invalid_path`, `motion.fingerprint_mismatch`,
`motion.invalid_joint_index`, `motion.invalid_field`, `motion.not_compressed`,
`motion.manifest_invalid_json`, `motion.manifest_invalid_field`,
`motion.duplicate_clip_id`, `motion.metadata_too_deep`.

All structure, checksum, range, count, overflow, alignment, UTF-8/JSON,
finiteness, ordering and metadata checks run before `decode` constructs any
`Float64List`, `MotionTrack`, `ScalarCurve`, `MotionMarker`, `ContactWindow`
or `RootMotionTrack`.

## Inspection command

```sh
fvm dart run bin/inspect_motion.dart <clip.motion | manifest.json> [--json]
```

- A clip payload (starts with `SLMOTION`) is validated with
  `MotionClipCodec.inspect`; both codec 1 and codec 2 payloads are accepted.
  The canonical JSON form (`--json`) contains the full inspect map, including
  top-level `codec` (`1` for canonical, `2` for compressed), a `compressed`
  body summary for codec 2, and per-track `storage` (`f64`/`u16`/`u32`/`omitted`)
  and `precisionBits`. The default human-readable form (`bin/inspect_motion.dart`,
  not part of the codec module) prints file, format, contentId, byteLength, id,
  skeletonFingerprint, duration, units, sourceTimebase, rootPolicy,
  metadataReferences, metadata, counts, the section table (where a codec 2
  `COMPRESSED` section is visible with `codec=2`), track descriptors
  (`jointIndex`/`channel`/`interpolation`/`keys`/`components`) and rootTrack;
  it does not print the top-level `codec` field, `compressed` summary, or
  per-track `storage`/`precisionBits` — use `--json` for those.
- A manifest JSON is parsed with `MotionManifest.fromJsonString` and printed as
  catalog metadata plus per-clip id/path/contentId/byteLength/duration. It does
  not open any clip payload, so running it on a manifest decodes zero tracks.
- Invalid files exit non-zero with the diagnostic code and message.

## Imported bundle references

For imported bundles, the optional manifest metadata strings
`skeletonPath` and `characterPath` resolve relative to the manifest using the
same path restrictions as clips. Defaults are `skeleton.json` and
`character.glb`. During a publish the old manifest can point to immutable
copies under `.import-objects/`. A normal completed import needs no extra
files or schema migration. Consumers should start with
[`MotionLibrary.openImported`](../api.md#opening-an-imported-character).
Use `MotionClipCodec.decode(expectedEntry: ...)` to bind a standalone decode
to an entry. Library loads always perform that check.
