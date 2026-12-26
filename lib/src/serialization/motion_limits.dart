/// Hard limits applied before any payload-sized allocation.
///
/// The encoder writes at most [motionMaxPayloadBytes] and both the manifest and
/// clip decoders reject declared sizes above it. These bounds are part of the
/// v1 format contract.
const int motionMaxPayloadBytes = 256 * 1024 * 1024;

/// Maximum number of sections in a clip payload (core plus optional extension
/// sections). Extension section IDs set bit 31 to mark themselves optional.
const int motionMaxSectionCount = 64;

/// Maximum UTF-8 metadata JSON or string-table length.
const int motionMaxMetadataBytes = 16 * 1024 * 1024;

/// Upper bound for JSON metadata nesting depth.
const int motionMaxMetadataDepth = 64;

/// Maximum clips in one manifest. A catalog of 500 clips is a normal case.
const int motionMaxManifestClips = 1000000;

/// Maximum manifest-relative path length.
const int motionMaxPathLength = 1024;

/// Per-clip descriptor limits checked before allocating record lists.
const int motionMaxTrackRecords = 65536;
const int motionMaxCurveRecords = 65536;
const int motionMaxMarkerRecords = 262144;
const int motionMaxContactRecords = 65536;

/// Maximum keys in one channel array (track, scalar curve or root track).
const int motionMaxTrackKeys = 1000000;

/// Maximum clip id length in manifests and clip META, and maximum scalar
/// curve, marker and contact-window id length. Shared by encoder and decoder.
const int motionMaxClipIdLength = 512;

/// Maximum skeleton fingerprint length in manifests and clip META.
const int motionMaxFingerprintLength = 1024;

/// Fixed header layout for clip payloads.
const int motionClipHeaderBytes = 72;
const int motionClipSectionDescriptorBytes = 32;
const int motionClipTrackRecordBytes = 48;
const int motionClipCurveRecordBytes = 40;
const int motionClipMarkerRecordBytes = 48;
const int motionClipContactRecordBytes = 40;
const int motionClipRootRecordBytes = 48;
