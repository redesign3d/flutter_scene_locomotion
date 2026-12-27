part of '../core/lifecycle.dart';

/// Position/derivative channels use the same local basis offline and live.
/// Unknown channels carry NaN internally, never a plausible zero measurement.
class FeatureSchema {
  FeatureSchema({
    List<int> joints = const [],
    List<double> offsets = const [-.4, -.2, 0, .2, .4, .6],
    this.hz = 30,
    this.profile = 'local',
    Map<String, double> weights = const {},
    Map<int, int> mirror = const {},
    this.floor = .05,
  }) : joints = List.unmodifiable(joints),
       offsets = List.unmodifiable(offsets),
       weights = Map.unmodifiable(weights),
       mirror = Map.unmodifiable(mirror) {
    if (!(hz >= 1 && hz <= 480 && floor > 0 && floor.isFinite) ||
        profile.trim().isEmpty ||
        offsets.length > 64 ||
        !offsets.contains(0) ||
        joints.length > 256 ||
        joints.toSet().length != joints.length ||
        joints.any((i) => i < 0) ||
        weights.entries.any(
          (e) => !groups.contains(e.key) || !e.value.isFinite || e.value < 0,
        )) {
      _bad('features', 'invalid feature layout');
    }
    for (int i = 0; i < offsets.length; i++) {
      if (!(offsets[i].abs() <= 10) || i > 0 && offsets[i] <= offsets[i - 1]) {
        _bad('offsets', 'expected strictly increasing seconds');
      }
    }
    for (final e in mirror.entries) {
      if (e.key < 0 || mirror[e.value] != e.key) {
        _bad('mirror', 'mapping must be an involution');
      }
    }
  }
  static const groups = [
    'velocity',
    'angular',
    'phase',
    'contacts',
    'position',
    'pathVelocity',
    'heading',
    'joint',
    'jointVelocity',
  ];
  final List<int> joints;
  final List<double> offsets;
  final double hz, floor;
  final String profile;
  final Map<String, double> weights;
  final Map<int, int> mirror;
  int get width => 8 + offsets.length * 8 + joints.length * 6;
  int group(int i) {
    if (i < 8) {
      return i < 3
          ? 0
          : i == 3
          ? 1
          : i < 6
          ? 2
          : 3;
    }
    final j = i - 8;
    if (j >= offsets.length * 8) {
      return (j - offsets.length * 8) % 6 < 3 ? 7 : 8;
    }
    return j % 8 < 3
        ? 4
        : j % 8 < 6
        ? 5
        : 6;
  }

  GraphData toJson() => {
    'version': 1,
    'basis': 'Y-up/-Z/m/s/rad',
    'preprocess': 'backward-sd-v1',
    'profile': profile,
    'joints': joints,
    'offsets': offsets,
    'hz': hz,
    'floor': floor,
    'weights': weights,
    'mirror': {for (final k in mirror.keys) '$k': mirror[k]},
  };
  late final String signature = _digest(toJson());
  factory FeatureSchema.fromJson(GraphData j) {
    final s = FeatureSchema(
      profile: _id(j['profile'], 'profile'),
      hz: _positive(j['hz'], 'hz'),
      floor: _positive(j['floor'], 'floor'),
      weights: {
        for (final e in _map(j['weights'], 'weights').entries)
          e.key: _num(e.value, e.key),
      },
      offsets: [
        for (final v in _list(j['offsets'], 'offsets')) _num(v, 'offsets'),
      ],
      joints: List<int>.from(j['joints']),
      mirror: {
        for (final e in _map(j['mirror'], 'mirror').entries)
          int.parse(e.key): e.value as int,
      },
    );
    if (_digest(j) != s.signature) {
      _bad('features', 'unsupported units, fields or schema version');
    }
    return s;
  }
  PoseFeatures describe(
    List<PathSample> path, {
    double? angularVelocity,
    double? phase,
    int? contacts,
    List<V3> joints = const [],
    List<V3>? speeds,
  }) {
    if (joints.isNotEmpty && joints.length != this.joints.length ||
        speeds != null && speeds.length != this.joints.length ||
        contacts != null && (contacts < 0 || contacts > 3)) {
      _bad('query', 'invalid joints or contacts');
    }
    final f = Float64List(width)..fillRange(0, width, double.nan);
    for (int i = 0; i < path.length; i++) {
      final a = path[i];
      if (!a.seconds.isFinite ||
          i > 0 && path[i - 1].seconds >= a.seconds ||
          !a.velocity.length.isFinite ||
          !a.position.length.isFinite ||
          !a.heading.isFinite) {
        _bad('trajectory', 'invalid sample order or vector');
      }
    }
    final root = PathSample.at(path, 0);
    if (root != null) f.setAll(0, root.velocity.xyz);
    if (angularVelocity != null) f[3] = _num(angularVelocity, 'turn');
    if (phase != null) {
      _num(phase, 'phase');
      f[4] = sin(phase * 2 * pi);
      f[5] = cos(phase * 2 * pi);
    }
    if (contacts != null) {
      f[6] = (contacts & 1).toDouble();
      f[7] = (contacts >> 1).toDouble();
    }
    int i = 8;
    for (final t in offsets) {
      final a = PathSample.at(path, t);
      if (a != null) {
        f.setAll(i, [
          ...a.position.xyz,
          ...a.velocity.xyz,
          sin(a.heading),
          cos(a.heading),
        ]);
      }
      i += 8;
    }
    for (int k = 0; k < this.joints.length; k++) {
      if (joints.isNotEmpty) f.setAll(i, joints[k].xyz);
      if (speeds != null) f.setAll(i + 3, speeds[k].xyz);
      i += 6;
    }
    return PoseFeatures._(signature, f);
  }
}

class PoseFeatures {
  PoseFeatures._(this.signature, this.values);
  final String signature;
  final Float64List values;
  int? get contacts =>
      values[6].isNaN ? null : values[6].round() + 2 * values[7].round();
}

typedef PoseWindow = ({double start, double end});
bool _inside(List<PoseWindow> ranges, double t) =>
    ranges.isEmpty || ranges.any((w) => w.start <= t && t < w.end);

/// Author-supplied local velocity is used only for in-place clips without
/// extracted root curves. Entry and exit windows are half-open in seconds.
class PoseSource {
  const PoseSource(
    this.clip, {
    this.velocity = V3.zero,
    this.tags = const {},
    this.subset = 'default',
    this.loop = true,
    this.mirrored = false,
    this.asymmetric = false,
    this.entries = const [],
    this.exits = const [],
    this.contentId,
    this.before,
    this.after,
  });
  final MotionClip clip;
  final V3 velocity;
  final String? contentId;
  final Set<String> tags;
  final String subset;
  final bool loop, mirrored, asymmetric;
  final List<PoseWindow> entries, exits;

  /// Optional continuation clips, in matching basis and rig, meeting this take
  /// at its first and last frame respectively.
  final MotionClip? before, after;
}

class PoseCandidate {
  const PoseCandidate._(
    this.clip,
    this.time,
    this.mirrored,
    this.contacts,
    this.canEnter,
    this.canExit,
    this._source,
  );
  final String clip;
  final double time;
  final bool mirrored, canEnter, canExit;
  final int contacts, _source;
  String get key => '$clip@$time${mirrored ? "~" : ""}';
}

class _Take {
  _Take(
    this.id,
    this.content,
    this.duration,
    this.loop,
    this.tags,
    this.subset,
    this.mirrored,
    this.first,
    this.count,
    this.context,
  );
  final String id, content, subset;
  final double duration;
  final bool loop, mirrored;
  final Set<String> tags;
  final int first, count;
  final List<String> context;
  GraphData json() => {
    'id': id,
    'content': content,
    'duration': duration,
    'loop': loop,
    'tags': tags.toList()..sort(),
    'subset': subset,
    'mirror': mirrored,
    'first': first,
    'count': count,
    'context': context,
  };
}

V3 _reflect(V3 a) => V3(-a.x, a.y, a.z);
int _feet(MotionClip c, double time) {
  int result = 0;
  for (final w in c.contactWindows) {
    if (!w.loaded) continue;
    final on = w.startTime <= w.endTime
        ? time >= w.startTime && time < w.endTime ||
              time < w.endTime - c.duration
        : time >= w.startTime || time < w.endTime;
    if (on) {
      result |= switch (w.side.toLowerCase()) {
        'left' || 'l' => 1,
        'right' || 'r' => 2,
        _ => 0,
      };
    }
  }
  return result;
}

int _flipFeet(int bits) => ((bits & 1) << 1) | (bits >> 1);
String _clipContent(MotionClip c) =>
    MotionClipCodec.inspect(MotionClipCodec.encode(c))['contentId'] as String;

/// Offline bake retains a dense, immutable Float32 matrix and references.
/// Motion curves, skin data and samplers never enter the database.
class PoseDatabase {
  PoseDatabase._(
    this.rig,
    this.schema,
    this._takes,
    this.candidates,
    this._data,
    this.mean,
    this.deviation,
  ) {
    for (final t in _takes) {
      (_byId[t.id] ??= {})[t.mirrored] = t;
    }
  }
  final FeatureSchema schema;
  final String rig;
  final List<PoseCandidate> candidates;
  final List<_Take> _takes;
  final _byId = <String, Map<bool, _Take>>{};
  final Float32List _data;
  final List<double> mean, deviation;
  int get matrixBytes => _data.lengthInBytes;
  late final String fingerprint = motionSha256Hex(encode());
  Map<String, String> get revisions => {
    for (final t in _takes) t.id: t.content,
  };
  GraphData inspect() => {
    'fingerprint': fingerprint,
    'rig': rig,
    'schema': schema.toJson(),
    'rows': candidates.length,
    'columns': schema.width,
    'matrixBytes': matrixBytes,
    'takes': [for (final t in _takes) t.json()],
  };
  PoseFeatures features(int row) => PoseFeatures._(
    schema.signature,
    Float64List.fromList(
      List.generate(
        schema.width,
        (k) => _data[row * schema.width + k] * deviation[k] + mean[k],
      ),
    ),
  );
  factory PoseDatabase.bake(
    SkeletonDefinition rig,
    Iterable<PoseSource> sources, {
    FeatureSchema? schema,
    Set<String>? subsets,
    Set<String> requiredTags = const {},
    Set<String> exclude = const {},
  }) {
    final s = schema ?? FeatureSchema(), w = s.width, step = 1 / s.hz;
    if ([...s.joints, ...s.mirror.keys].any((j) => j >= rig.jointCount)) {
      _bad('features', 'joint outside skeleton');
    }
    final items =
        sources
            .where(
              (a) =>
                  (subsets == null || subsets.contains(a.subset)) &&
                  a.tags.containsAll(requiredTags) &&
                  !exclude.any(a.tags.contains),
            )
            .toList()
          ..sort((a, b) => a.clip.id.compareTo(b.clip.id));
    final takes = <_Take>[],
        rows = <PoseCandidate>[],
        vectors = <Float64List>[];
    final pose = PoseBuffer(rig), prev = PoseBuffer(rig);
    final means = Float64List(w),
        squares = Float64List(w),
        counts = Uint32List(w);
    for (final a in items) {
      final c = a.clip, d = c.duration;
      final digest = a.contentId ?? _clipContent(c);
      if (d <= 0 ||
          !d.isFinite ||
          d * s.hz > 10000000 ||
          a.mirrored && a.asymmetric ||
          a.mirrored && s.mirror.isEmpty ||
          takes.isNotEmpty && takes.last.id == c.id ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
        _bad(c.id, 'invalid, duplicate or asymmetric mirror source');
      }
      _id(a.subset, 'subset');
      for (final tag in a.tags) {
        _id(tag, 'tag');
      }
      for (final r in [...a.entries, ...a.exits]) {
        if (!(r.start >= 0 && r.start < r.end && r.end <= d)) {
          _bad(c.id, 'invalid entry or exit range');
        }
      }
      final sampler = ClipSampler(c, skeleton: rig);
      final before = a.before == null
          ? null
          : ClipSampler(a.before!, skeleton: rig);
      if (a.after != null) validateMotionClip(a.after!, skeleton: rig);
      final first = max(-s.offsets.first + step, step);
      final last = s.offsets.last;
      RootMotionDelta delta(double t) {
        if (!a.loop && t < 0 && a.before != null) {
          final b = a.before!;
          return b.movement(b.duration, b.duration + t);
        }
        if (!a.loop && t > d && a.after != null) {
          return delta(d).followedBy(a.after!.movement(0, t - d));
        }
        if (c.rootTrack == null) {
          return RootMotionDelta(
            x: a.velocity.x * t,
            y: a.velocity.y * t,
            z: a.velocity.z * t,
          );
        }
        return c.movement(0, t);
      }

      for (final flip in [false, if (a.mirrored) true]) {
        final start = rows.length;
        V3 reflect(V3 v) => flip ? _reflect(v) : v;
        for (int frame = 0; frame < d * s.hz - 1e-9; frame++) {
          final t = frame * step;
          if (!a.loop &&
              (t - first < -(a.before?.duration ?? 0) - 1e-9 ||
                  t + last > d + (a.after?.duration ?? 0) + 1e-9)) {
            continue;
          }
          if ((rows.length + 1) * w > 64000000) {
            _bad('database', 'feature budget exceeded');
          }
          final origin = delta(t).inverse;
          RootMotionDelta local(double at) => origin.followedBy(delta(at));
          V3 point(RootMotionDelta v) => reflect(V3(v.x, v.y, v.z));
          final path = <PathSample>[];
          for (final off in s.offsets) {
            final cur = local(t + off), old = local(t + off - step);
            path.add(
              PathSample(
                off,
                point(cur),
                point(cur - old) * s.hz,
                flip ? -cur.yaw : cur.yaw,
              ),
            );
          }
          if (s.joints.isNotEmpty) {
            sampler.sampleAt(pose, t);
            if (!a.loop && t < step - 1e-9) {
              before!.sampleAt(prev, a.before!.duration + t - step);
            } else {
              sampler.sampleAt(prev, max(a.loop ? -step : 0.0, t - step));
            }
          }
          final js = <V3>[], vs = <V3>[];
          for (final k in s.joints) {
            final j = flip ? s.mirror[k] ?? k : k;
            final p = reflect(pose.frame(j).position);
            js.add(p);
            vs.add((p - reflect(prev.frame(j).position)) * s.hz);
          }
          final feet = _feet(c, t), bits = flip ? _flipFeet(feet) : feet;
          final f = s
              .describe(
                path,
                angularVelocity: (flip ? 1 : -1) * local(t - step).yaw * s.hz,
                phase: t / d + (flip ? .5 : 0),
                contacts: bits,
                joints: js,
                speeds: vs,
              )
              .values;
          for (int k = 0; k < w; k++) {
            if (!f[k].isFinite) _bad(c.id, 'nonfinite baked feature');
            final diff = f[k] - means[k];
            means[k] += diff / (++counts[k]);
            squares[k] += diff * (f[k] - means[k]);
          }
          vectors.add(f);
          rows.add(
            PoseCandidate._(
              c.id,
              t,
              flip,
              bits,
              _inside(a.entries, t),
              _inside(a.exits, t),
              takes.length,
            ),
          );
        }
        if (start == rows.length) {
          _bad(c.id, 'no valid samples with required context');
        }
        takes.add(
          _Take(
            c.id,
            digest,
            d,
            a.loop,
            Set.unmodifiable(a.tags),
            a.subset,
            flip,
            start,
            rows.length - start,
            [
              if (a.before != null) _clipContent(a.before!),
              if (a.after != null) _clipContent(a.after!),
            ],
          ),
        );
      }
    }
    final sd = List.generate(
      w,
      (k) => max(s.floor, sqrt(max(0.0, squares[k] / max(1, counts[k])))),
    );
    final data = Float32List(rows.length * w);
    for (int i = 0; i < rows.length; i++) {
      for (int k = 0; k < w; k++) {
        data[i * w + k] = (vectors[i][k] - means[k]) / sd[k];
      }
    }
    return PoseDatabase._(
      rig.fingerprint,
      s,
      takes,
      List.unmodifiable(rows),
      data,
      List.unmodifiable(means),
      List.unmodifiable(sd),
    );
  }

  /// Header length and matrix are little endian. Candidate records are
  /// frame ticks plus flags. The header's contiguous ranges identify takes.
  Uint8List encode() {
    final header = utf8.encode(
      canonicalMotionJsonEncode({
        'rig': rig,
        'schema': schema.toJson(),
        'mean': mean,
        'sd': deviation,
        'takes': [for (final t in _takes) t.json()],
      }),
    );
    final size = 8 + header.length + candidates.length * 5 + matrixBytes;
    final b = Uint8List(size + 32), a = ByteData.sublistView(b);
    b.setAll(0, [83, 76, 80, 1]);
    a.setUint32(4, header.length, Endian.little);
    b.setAll(8, header);
    int p = 8 + header.length;
    for (final r in candidates) {
      a.setUint32(p, (r.time * schema.hz).round(), Endian.little);
      b[p + 4] = r.contacts | (r.canEnter ? 4 : 0) | (r.canExit ? 8 : 0);
      p += 5;
    }
    for (final v in _data) {
      a.setFloat32(p, v, Endian.little);
      p += 4;
    }
    b.setAll(size, motionSha256Bytes(Uint8List.sublistView(b, 0, size)));
    return b;
  }

  /// Inspection can omit expected revisions. Binding validates the installed
  /// catalog again before a graph may search.
  static PoseDatabase decode(
    Uint8List bytes, {
    SkeletonDefinition? skeleton,
    FeatureSchema? expected,
    Map<String, String>? revisions,
  }) {
    if (bytes.length < 40 || bytes.length > 300000000) {
      _bad('database', 'size out of range');
    }
    final b = ByteData.sublistView(bytes), end = bytes.length - 32;
    final p0 = 8 + b.getUint32(4, Endian.little);
    if (b.getUint32(0) != 0x534c5001 ||
        p0 > end ||
        p0 > 16000008 ||
        motionSha256Hex(Uint8List.sublistView(bytes, 0, end)) !=
            motionHex(bytes.sublist(end))) {
      _bad('database', 'bad version, lengths or digest');
    }
    final h = _map(jsonDecode(utf8.decode(bytes.sublist(8, p0))), 'header');
    _fields(h, 'rig schema mean sd takes', 'database');
    final rig = _id(h['rig'], 'rig'),
        s = FeatureSchema.fromJson(_map(h['schema'], 'schema'));
    if (skeleton != null &&
            (rig != skeleton.fingerprint ||
                [
                  ...s.joints,
                  ...s.mirror.keys,
                ].any((j) => j >= skeleton.jointCount)) ||
        expected != null && expected.signature != s.signature) {
      _bad('database', 'stale rig or feature layout');
    }
    final means = [for (final v in _list(h['mean'], 'mean')) _num(v, 'mean')],
        sd = [for (final v in _list(h['sd'], 'sd')) _positive(v, 'sd')];
    if (means.length != s.width ||
        sd.length != s.width ||
        sd.any((v) => v < s.floor)) {
      _bad('database', 'bad normalization');
    }
    final stride = 5 + s.width * 4;
    if ((end - p0) % stride != 0) _bad('database', 'truncated records');
    final n = (end - p0) ~/ stride;
    final takes = <_Take>[], rows = <PoseCandidate>[];
    int p = p0;
    for (final raw in _list(h['takes'], 'takes')) {
      final t = _map(raw, 'take');
      _fields(
        t,
        'id content duration loop tags subset mirror first count context',
        'take',
      );
      final id = _id(t['id'], 'clip'),
          content = _id(t['content'], 'content'),
          d = _positive(t['duration'], 'duration');
      final ctx = List<String>.from(t['context']);
      if ([
            content,
            ...ctx,
          ].any((x) => !RegExp(r'^[0-9a-f]{64}$').hasMatch(x)) ||
          revisions != null && revisions[id] != content ||
          t['first'] != rows.length ||
          t['count'] is! int ||
          t['count'] <= 0 ||
          t['count'] > n - rows.length ||
          t['loop'] is! bool ||
          t['mirror'] is! bool ||
          t['mirror'] == true &&
              (s.mirror.isEmpty ||
                  takes.isEmpty ||
                  takes.last.id != id ||
                  takes.last.content != content ||
                  takes.last.mirrored) ||
          t['mirror'] == false &&
              takes.isNotEmpty &&
              takes.last.id.compareTo(id) >= 0) {
        _bad(id, 'bad offsets, order or revisions');
      }
      final take = _Take(
        id,
        content,
        d,
        t['loop'],
        Set.unmodifiable([
          for (final v in _list(t['tags'], 'tags')) _id(v, 'tag'),
        ]),
        _id(t['subset'], 'subset'),
        t['mirror'],
        rows.length,
        t['count'],
        ctx,
      );
      int prev = -1;
      for (int i = 0; i < take.count; i++) {
        final frame = b.getUint32(p, Endian.little), flags = bytes[p + 4];
        p += 5;
        if (flags > 15 ||
            frame <= prev ||
            frame / s.hz >= d ||
            i != 0 && frame != prev + 1) {
          _bad(
            id,
            'bad candidate reference $frame at $i / $prev, flags=$flags, duration=$d, Hz=${s.hz}',
          );
        }
        rows.add(
          PoseCandidate._(
            id,
            frame * (1 / s.hz),
            take.mirrored,
            flags & 3,
            flags & 4 != 0,
            flags & 8 != 0,
            takes.length,
          ),
        );
        prev = frame;
      }
      takes.add(take);
    }
    if (n != rows.length) _bad('database', 'unowned rows');
    final data = Float32List(n * s.width);
    for (int i = 0; i < data.length; i++) {
      data[i] = _num(b.getFloat32(p, Endian.little), 'features');
      p += 4;
    }
    return PoseDatabase._(
      rig,
      s,
      takes,
      List.unmodifiable(rows),
      data,
      List.unmodifiable(means),
      List.unmodifiable(sd),
    );
  }
}
