import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart' as fs;
import 'package:scene_locomotion/scene_locomotion.dart';
import '../actor.dart';
import 'actions.dart';
import 'gameplay.dart';

/// Insert search only inside grounded locomotion, leaving transient actions,
/// inertial edges, additive aim and concurrent montage slots intact.
AnimationGraph showcaseGraph(AnimationGraph base, Iterable<String> ids) {
  final preview = {for (final id in ids) id: 'preview.$id'};
  return AnimationGraph(
    id: 'showcase',
    inputs: [
      ...base.inputs,
      Parameter(
        'preview',
        ParameterKind.choice,
        'graph',
        choices: ['graph', ...ids],
      ),
    ],
    groups: base.groups,
    masks: base.masks.cast<String, Object>(),
    actions: base.actions,
    nodes: [
      for (final n in base.nodes)
        if (n.id == 'motion')
          PoseNode(n.id, n.type, {
            ...n.data,
            'states': {...n.data['states'] as GraphData, 'move': 'search'},
          })
        else
          n,
      MotionMatch('search', fallback: 'gait'),
      for (final e in preview.entries) Clip(e.value, e.key),
      BlendByEnum('display', 'preview', {
        'graph': base.output!,
        ...preview,
      }, fade: .12),
    ],
    output: 'display',
  );
}

PoseDatabase showcaseDatabase(SkeletonDefinition rig, List<MotionClip> clips) {
  final sources = <PoseSource>[];
  for (final clip in clips) {
    final parts = clip.id.split('.');
    final speed = speeds[parts.first];
    if (clip.id == 'idle') {
      sources.add(PoseSource(clip, velocity: V3.zero, tags: {'idle'}));
    } else if (speed != null &&
        (parts.length == 1 || parts.last != 'forward')) {
      final direction = parts.length == 1
          ? 0
          : LocomotionGraph.directions.indexOf(parts.last);
      sources.add(
        PoseSource(
          clip,
          velocity: (V3.forward * speed).turn(direction * pi / 4),
          tags: {parts.first},
        ),
      );
    }
  }
  return PoseDatabase.bake(
    rig,
    sources,
    schema: FeatureSchema(
      // A stalled pose must not outweigh a new direction. Position and velocity
      // predictions lead, while joints break ties within the desired gait.
      weights: const {
        'position': 4,
        'pathVelocity': 3,
        'joint': .22,
        'jointVelocity': .08,
        'contacts': .25,
      },
      joints: [
        for (final key in ['LeftFoot', 'RightFoot', 'Hips'])
          rig.resolveName(key),
      ],
    ),
  );
}

/// Private bundles use the exact paths emitted by the importer under a
/// temporary host asset prefix. No file picker or desktop-only IO at runtime.
class _LocalAssets implements MotionByteSource {
  final assets = FlutterAssetMotionByteSource();
  @override
  Future<Uint8List> load(String path) => assets.load('assets/local/$path');
}

/// Presents a canonical workshop pose on the selected proportions/profile.
/// The imported model has no dependency on the demo's short joint names.
class ProfileBinding implements PoseBinding {
  ProfileBinding(this.destination, this.remap)
    : targetPose = PoseBuffer(destination.skeleton);
  final FlutterSceneBinding destination;
  final SkeletonRetargeter remap;
  final PoseBuffer targetPose;
  @override
  SkeletonDefinition get skeleton => remap.source.rig;
  @override
  bool get isAttached => destination.isAttached;
  @override
  void detach() => destination.detach();
  @override
  void commitPose(PoseBuffer pose) {
    remap.apply(pose, targetPose);
    destination.commitPose(targetPose);
  }
}

enum Body {
  standard('Standard'),
  tall('Long legs'),
  private('Local Mixamo');

  const Body(this.label);
  final String label;
}

class Showcase {
  Showcase._(
    this.scene,
    this.model,
    this.workshop,
    this.body,
    this.clips,
    this.database,
  );
  final fs.Scene scene;
  final fs.Node model;
  final Workshop workshop;
  final Body body;
  final List<MotionClip> clips;
  final PoseDatabase database;

  static Future<Showcase> load({
    Body body = Body.standard,
    double move = .08,
    double turn = 1.2,
  }) async {
    final scene = fs.Scene();
    try {
      final source = FlutterAssetMotionByteSource();
      final paths = List<String>.from(
        jsonDecode(await rootBundle.loadString('assets/models/paths.json')),
      );
      final root = await fs.Node.fromGlbBytes(
        await source.load(
          body == Body.tall
              ? 'assets/models/actor-1.25.glb'
              : 'assets/models/actor-1.0.glb',
        ),
      );
      final rig = actorRig(root, paths);
      final clips = workshopTakes(rig);
      fs.Node model = root;
      var target = rig;
      SkeletonRetargeter? remap;
      if (body == Body.private) {
        final source = _LocalAssets();
        final library = await MotionLibrary.openImported(
          source: source,
          manifestPath: 'library.json',
        );
        try {
          model = await fs.Node.fromGlbBytes(
            await source.load(library.characterAssetPath),
          );
          target = library.skeleton;
          final imported = HumanoidSkeleton.resolve(target, RigFamily.mixamo);
          final authored = workshopProfile(rig);
          remap = SkeletonRetargeter(authored, imported);
          final toGraph = SkeletonRetargeter(imported, authored);
          for (final id in library.clipIds) {
            final lease = await library.acquire(id);
            try {
              final take = toGraph.bake(lease.clip, hz: 60);
              clips.add(
                MotionClip(
                  id: 'local.$id',
                  skeletonFingerprint: rig.fingerprint,
                  duration: take.duration,
                  tracks: take.tracks,
                  markers: take.markers,
                  contactWindows: take.contactWindows,
                  metadata: take.metadata,
                ),
              );
              // Retain the graph's authored heel-strike IDs if the imported
              // take has no side markers. Rescale times to the actual period.
              if (id == 'walk') {
                for (final key in ['walk', 'walk.forward']) {
                  final index = clips.indexWhere((c) => c.id == key);
                  final authored = clips[index];
                  final ratio = take.duration / authored.duration;
                  clips[index] = MotionClip(
                    id: key,
                    skeletonFingerprint: rig.fingerprint,
                    duration: take.duration,
                    tracks: take.tracks,
                    markers: [
                      for (final m in authored.markers)
                        MotionMarker(
                          id: m.id,
                          time: m.time * ratio,
                          bone: m.bone,
                        ),
                    ],
                    contactWindows: [
                      for (final w in authored.contactWindows)
                        ContactWindow(
                          id: w.id,
                          side: w.side,
                          startTime: w.startTime * ratio,
                          endTime: w.endTime * ratio,
                          loaded: w.loaded,
                        ),
                    ],
                  );
                }
              }
            } finally {
              lease.release();
            }
          }
        } finally {
          library.dispose();
        }
      } else if (body == Body.tall) {
        final short = await fs.Node.fromGlbBytes(
          await source.load('assets/models/actor-1.0.glb'),
        );
        final sourceRig = actorRig(short, paths);
        final map = SkeletonRetargeter(
          workshopProfile(sourceRig),
          workshopProfile(rig),
          travel: TravelPolicy.proportional,
        );
        for (final motion in workshopTakes(
          sourceRig,
        ).where((clip) => speeds.containsKey(clip.id))) {
          clips[clips.indexWhere((c) => c.id == motion.id)] = map.bake(
            motion,
            hz: 60,
          );
        }
      }
      final base = move == .08 && turn == 1.2
          ? AnimationGraph.fromJson(
              jsonDecode(
                await rootBundle.loadString('assets/graphs/workshop.json'),
              ),
            )
          : makeGraph(moveThreshold: move, turnThreshold: turn);
      final graph = showcaseGraph(base, clips.map((e) => e.id));
      final binding = FlutterSceneBinding.bind(
        modelRoot: model,
        skeleton: target,
        scene: scene,
      );
      scene.add(model);
      final db = showcaseDatabase(rig, clips);
      final instance =
          graph
              .compile(skeleton: rig, clips: clips)
              .createInstance(
                binding: remap == null
                    ? binding
                    : ProfileBinding(binding, remap),
              )
            ..attachDatabase('search', db);
      return Showcase._(scene, model, Workshop(instance), body, clips, db);
    } catch (_) {
      scene.dispose();
      rethrow;
    }
  }
}
