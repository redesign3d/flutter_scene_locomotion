"""Headless Blender bridge for the flutter_scene_locomotion FBX authoring importer.

Run by `lib/src/import/fbx_bridge.dart` as:

    Blender --background --factory-startup --disable-autoexec \
        --python-exit-code 1 --python tool/blender/fbx_bridge.py -- \
        <probe|import> --request <request.json> --out <result.json>

This script is the only place that talks to Blender. It enumerates rigs, mesh
associations and actions, samples the evaluated dependency graph and delegates
character export to Blender's glTF exporter. Results are written as JSON to
`--out`; bridge failures are reported as `{"ok": false, "error": ...}` with a
non-zero exit code so the Dart importer can surface structured diagnostics.

Supported Blender versions and probe semantics live in `fbx_bridge.dart`; this
script targets the Blender 4.2 LTS and 5.x Python APIs and uses the legacy
`import_scene.fbx` importer available in both.
"""

# ruff: noqa
# pyright: reportMissingImports=false
import json
import math
import os
import re
import sys
import traceback

import bpy  # type: ignore[import-not-found]
from mathutils import Matrix  # type: ignore[import-not-found]

BRIDGE_VERSION = 1

_BONE_PATH_RE = re.compile(r'^pose\.bones\["(.+)"\]\.')
_MIXAMO_NAMESPACE_RE = re.compile(r'^mixamorig\d*:')


class BridgeError(Exception):
    def __init__(self, code, message, remediation=None, details=None):
        super().__init__(message)
        self.code = code
        self.message = message
        self.remediation = remediation
        self.details = details or {}


def parse_args(argv):
    if '--' in argv:
        argv = argv[argv.index('--') + 1:]
    else:
        argv = []
    if not argv:
        raise BridgeError('invalid_request', 'Missing bridge subcommand.')
    command = argv[0]
    rest = argv[1:]
    options = {}
    index = 0
    while index < len(rest):
        key = rest[index]
        if not key.startswith('--') or index + 1 >= len(rest):
            raise BridgeError(
                'invalid_request',
                'Malformed bridge argument near "%s".' % key,
            )
        options[key[2:]] = rest[index + 1]
        index += 2
    if 'out' not in options:
        raise BridgeError('invalid_request', 'Bridge requires --out <path>.')
    return command, options


def write_json(path, payload):
    directory = os.path.dirname(os.path.abspath(path))
    if directory and not os.path.isdir(directory):
        os.makedirs(directory, exist_ok=True)
    with open(path, 'w', encoding='utf-8') as handle:
        json.dump(payload, handle, ensure_ascii=False, allow_nan=False)


def read_json(path):
    try:
        with open(path, 'r', encoding='utf-8') as handle:
            return json.load(handle)
    except OSError as error:
        raise BridgeError(
            'invalid_request',
            'Cannot read request "%s": %s' % (path, error),
        )


def clear_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def blender_version():
    return '.'.join(str(int(part)) for part in bpy.app.version[:3])


def do_probe():
    import_ok = False
    try:
        bpy.ops.import_scene.fbx.get_rna_type()
        import_ok = True
    except Exception:
        import_ok = False
    gltf_ok = False
    try:
        bpy.ops.export_scene.gltf.get_rna_type()
        gltf_ok = True
    except Exception:
        gltf_ok = False
    return {
        'bridgeVersion': BRIDGE_VERSION,
        'blenderVersion': blender_version(),
        'blenderVersionString': bpy.app.version_string,
        'blenderVersionTuple': [int(part) for part in bpy.app.version],
        'pythonVersion': sys.version.split()[0],
        'fbxImporter': 'import_scene.fbx' if import_ok else None,
        'hasGltfExporter': gltf_ok,
    }


def action_fcurves(action):
    fcurves = []
    try:
        fcurves = list(action.fcurves)
    except Exception:
        fcurves = []
    if fcurves:
        return fcurves
    for layer in getattr(action, 'layers', []):
        for strip in getattr(layer, 'strips', []):
            for channelbag in getattr(strip, 'channelbags', []):
                fcurves.extend(list(channelbag.fcurves))
    return fcurves


def action_targets(action):
    fcurves = action_fcurves(action)
    bones = []
    object_level = False
    for fcurve in fcurves:
        match = _BONE_PATH_RE.match(fcurve.data_path)
        if match:
            name = match.group(1)
            if name not in bones:
                bones.append(name)
        else:
            object_level = True
    return fcurves, bones, object_level


def ordered_bones(armature):
    bones = list(armature.data.bones)
    children = {bone.name: [] for bone in bones}
    roots = []
    for bone in bones:
        if bone.parent is not None:
            children[bone.parent.name].append(bone)
        else:
            roots.append(bone)
    roots.sort(key=lambda bone: bone.name)
    for name in children:
        children[name].sort(key=lambda bone: bone.name)
    ordered = []

    def visit(bone):
        ordered.append(bone)
        for child in children[bone.name]:
            visit(child)

    for root in roots:
        visit(root)
    return ordered


def strip_mixamo_namespace(name):
    match = _MIXAMO_NAMESPACE_RE.match(name)
    if not match:
        return name, None
    prefix = name[: match.end() - 1]
    return name[match.end():], prefix


def canonicalize_bones(armature, profile, overrides):
    if profile not in ('mixamo', 'raw', 'generic'):
        raise BridgeError(
            'unknown_profile',
            'Unknown FBX namespace profile "%s".' % profile,
            remediation='Use profile "mixamo" (strip mixamorig: prefixes), '
            '"generic" (pass-through canonical names), or "raw" (preserve '
            'raw bone names).',
            details={
                'profile': profile,
                'supportedProfiles': ['mixamo', 'generic', 'raw'],
            },
        )
    bones = ordered_bones(armature)
    raw_names = {bone.name for bone in bones}
    raw_paths = {}
    for bone in bones:
        if bone.parent is None:
            raw_paths[bone.name] = bone.name
        else:
            raw_paths[bone.name] = (
                raw_paths[bone.parent.name] + '/' + bone.name
            )
    path_to_raw = {path: raw for raw, path in raw_paths.items()}
    bone_overrides = {}
    for key, value in (overrides or {}).items():
        if key == 'armature':
            continue
        if not isinstance(value, str) or not value or '/' in value:
            raise BridgeError(
                'invalid_override',
                'Invalid sourceRigOverrides value for "%s": %r.' % (key, value),
                remediation='Map a raw bone name to a non-empty canonical '
                'joint name that contains no "/".',
                details={'key': key, 'value': value},
            )
        if key in raw_names:
            bone_overrides[key] = value
        elif key in path_to_raw:
            bone_overrides[path_to_raw[key]] = value
        else:
            raise BridgeError(
                'invalid_override',
                f'sourceRigOverrides key "{key}" does not match a bone name or '
                f'raw bone path in armature "{armature.name}". Available raw '
                f'paths: {", ".join(sorted(raw_paths.values()))}.',
                remediation='Use a raw bone name or raw bone path from the '
                'selected armature, or the reserved key "armature".',
                details={
                    'key': key,
                    'armature': armature.name,
                    'availableRawPaths': sorted(raw_paths.values()),
                },
            )
    canonical = {}
    namespace_prefixes = []
    for bone in bones:
        raw = bone.name
        stripped, namespace = strip_mixamo_namespace(raw)
        if profile in ('raw', 'generic'):
            stripped, namespace = raw, None
        elif namespace is not None:
            namespace_prefixes.append(namespace)
        override = bone_overrides.get(raw)
        canonical_name = override if override is not None else stripped
        canonical[raw] = {
            'id': canonical_name,
            'name': canonical_name,
            'rawName': raw,
            'rawPath': raw_paths[raw],
            'namespace': namespace,
            'override': override is not None,
        }
    for bone in bones:
        info = canonical[bone.name]
        if bone.parent is None:
            info['path'] = info['id']
        else:
            info['path'] = (
                canonical[bone.parent.name]['path'] + '/' + info['id']
            )
    by_id = {}
    by_path = {}
    for raw, info in canonical.items():
        by_id.setdefault(info['id'], []).append(raw)
        by_path.setdefault(info['path'], []).append(raw)
    collision_groups = []
    seen = set()
    for mapping in (by_id, by_path):
        for key, raws in mapping.items():
            if len(raws) < 2:
                continue
            group_key = tuple(sorted(raws))
            if group_key in seen:
                continue
            seen.add(group_key)
            collision_groups.append({
                'canonical': key,
                'rawNames': list(group_key),
                'rawPaths': [raw_paths[raw] for raw in group_key],
            })
    if collision_groups:
        rendered = ', '.join(
            ' + '.join(group['rawNames']) for group in collision_groups
        )
        raise BridgeError(
            'namespace_collision',
            'Joint names collide after profile "%s" namespace handling: %s.'
            % (profile, rendered),
            remediation='Provide sourceRigOverrides mapping colliding raw bone '
            'names to explicit unique canonical names (for example '
            '{"mixamorig1:Hips": "HipsAlt"}), or use profile "raw" or '
            '"generic".',
            details={'profile': profile, 'collisions': collision_groups},
        )
    return bones, canonical, namespace_prefixes


def decompose_matrix(matrix):
    location, rotation, scale = matrix.decompose()
    quat = [
        float(rotation.x),
        float(rotation.y),
        float(rotation.z),
        float(rotation.w),
    ]
    norm = math.sqrt(sum(component * component for component in quat))
    if norm > 0.0:
        quat = [component / norm for component in quat]
    else:
        quat = [0.0, 0.0, 0.0, 1.0]
    return (
        [float(location.x), float(location.y), float(location.z)],
        quat,
        [float(scale.x), float(scale.y), float(scale.z)],
    )


def matrix_column_major(matrix):
    return [
        float(matrix[row][column])
        for column in range(4)
        for row in range(4)
    ]


def associated_armature(mesh):
    for modifier in mesh.modifiers:
        if modifier.type == 'ARMATURE' and modifier.object is not None:
            return modifier.object
    parent = mesh.parent
    while parent is not None:
        if parent.type == 'ARMATURE':
            return parent
        parent = parent.parent
    return None


def is_skinned_mesh(mesh, armature):
    for modifier in mesh.modifiers:
        if modifier.type == 'ARMATURE' and modifier.object == armature:
            return True
    return False


def derived_take_name(raw_action_name, armature_name):
    name = raw_action_name
    prefix = armature_name + '|'
    while name.startswith(prefix) and len(name) > len(prefix):
        name = name[len(prefix):]
    return name if name else raw_action_name


def parse_takes(armatures, selected_armature, actions):
    """Return (enumeration, candidate entries for the selected armature)."""
    armature_names = {armature.name for armature in armatures}
    enumeration = {
        'rigs': [],
        'actions': [],
    }
    armature_bone_names = {
        armature.name: {bone.name for bone in armature.data.bones}
        for armature in armatures
    }
    action_infos = []
    for action in sorted(actions, key=lambda item: item.name):
        fcurves, target_bones, object_level = action_targets(action)
        info = {
            'action': action,
            'rawName': action.name,
            'fcurves': len(fcurves),
            'targetBones': list(target_bones),
            'objectLevel': object_level,
            'matchedRigs': [],
            'assignedRig': None,
        }
        for armature in armatures:
            if armature.animation_data and armature.animation_data.action == action:
                info['assignedRig'] = armature.name
        if fcurves:
            if target_bones:
                for armature in armatures:
                    if set(target_bones) <= armature_bone_names[armature.name]:
                        info['matchedRigs'].append(armature.name)
            elif object_level:
                if info['assignedRig'] is not None:
                    info['matchedRigs'].append(info['assignedRig'])
                elif len(armatures) == 1:
                    info['matchedRigs'].append(armatures[0].name)
        action_infos.append(info)

    def belongs_to(info, armature_name):
        if info['fcurves'] == 0:
            return False
        if info['targetBones']:
            return armature_name in info['matchedRigs']
        if info['objectLevel']:
            if info['assignedRig'] == armature_name:
                return True
            if info['assignedRig'] is None and len(armatures) == 1:
                return True
        return False

    for armature in sorted(armatures, key=lambda item: item.name):
        mesh_names = sorted(
            mesh.name
            for mesh in bpy.data.objects
            if mesh.type == 'MESH' and associated_armature(mesh) == armature
        )
        skinned = any(
            is_skinned_mesh(mesh, armature)
            for mesh in bpy.data.objects
            if mesh.type == 'MESH' and associated_armature(mesh) == armature
        )
        rig_actions = []
        for info in action_infos:
            if not belongs_to(info, armature.name):
                continue
            action = info['action']
            start, end = float(action.frame_range[0]), float(action.frame_range[1])
            span = int(round(end - start))
            rig_actions.append({
                'rawName': info['rawName'],
                'name': derived_take_name(info['rawName'], armature.name),
                'frameStart': int(round(start)),
                'frameEnd': int(round(start)) + span,
                'frameCount': span + 1,
                'embedded': skinned,
            })
        rig_actions.sort(key=lambda item: (item['name'], item['rawName']))
        enumeration['rigs'].append({
            'name': armature.name,
            'boneCount': len(armature.data.bones),
            'meshes': mesh_names,
            'skinned': skinned,
            'actions': rig_actions,
        })
    for info in action_infos:
        issues = []
        if info['fcurves'] == 0:
            issues.append('no_fcurves')
        elif info['targetBones'] and not info['matchedRigs']:
            issues.append('missing_target_bones')
        elif not info['targetBones'] and not info['objectLevel']:
            issues.append('unsupported_channels')
        enumeration['actions'].append({
            'rawName': info['rawName'],
            'fcurveCount': info['fcurves'],
            'targetBones': list(info['targetBones']),
            'objectLevel': info['objectLevel'],
            'matchedRigs': sorted(info['matchedRigs']),
            'assignedRig': info['assignedRig'],
            'valid': not issues,
            'issues': issues,
        })
    return enumeration, action_infos, belongs_to


def select_armature(armatures, overrides):
    if not armatures:
        raise BridgeError(
            'no_armature',
            'FBX file contains no armature.',
            remediation='Provide an FBX with a skeletal armature.',
            details={'armatures': []},
        )
    override = (overrides or {}).get('armature')
    names = sorted(armature.name for armature in armatures)
    if override is not None:
        matches = [armature for armature in armatures if armature.name == override]
        if not matches:
            raise BridgeError(
                'armature_not_found',
                f'Requested source armature "{override}" was not found in the '
                f'FBX file. Available armatures: {", ".join(names)}.',
                remediation='Set sourceRigOverrides["armature"] to one of the '
                'available armature names.',
                details={'requested': override, 'available': names},
            )
        return matches[0]
    if len(armatures) == 1:
        return armatures[0]
    raise BridgeError(
        'ambiguous_armature',
        'FBX file contains %d armatures (%s); select one explicitly.'
        % (len(armatures), ', '.join(names)),
        remediation='Pass sourceRigOverrides: {"armature": "<name>"} with one '
        'of the listed armature names.',
        details={'available': names},
    )


def export_character(armature, meshes, output_path):
    if not meshes:
        raise BridgeError(
            'missing_character_mesh',
            'includeCharacter requested but armature "%s" has no skinned mesh.'
            % armature.name,
            remediation='Set includeCharacter=false for animation-only FBX '
            'sources, or provide an FBX with a mesh bound to the armature.',
            details={'armature': armature.name},
        )
    if armature.animation_data is not None:
        armature.animation_data.action = None
        armature.animation_data.use_nla = False
        for track in armature.animation_data.nla_tracks:
            track.mute = True
    for pose_bone in armature.pose.bones:
        pose_bone.matrix_basis = Matrix.Identity(4)
    for obj in bpy.context.view_layer.objects:
        obj.select_set(False)
    armature.select_set(True)
    for mesh in meshes:
        mesh.select_set(True)
    bpy.context.view_layer.objects.active = armature
    bpy.context.view_layer.update()
    try:
        result = bpy.ops.export_scene.gltf(
            filepath=output_path,
            export_format='GLB',
            use_selection=True,
            export_animations=False,
            export_skins=True,
            export_def_bones=False,
            export_materials='EXPORT',
            export_apply=False,
            export_yup=True,
            export_cameras=False,
            export_lights=False,
            export_extras=False,
            export_texcoords=True,
            export_normals=True,
        )
    except Exception as error:
        raise BridgeError(
            'character_export_failed',
            'Blender glTF export failed: %s' % error,
            details={'armature': armature.name},
        )
    if 'FINISHED' not in result or not os.path.isfile(output_path):
        raise BridgeError(
            'character_export_failed',
            'Blender glTF export did not produce "%s" (result %r).'
            % (output_path, sorted(result)),
            details={'armature': armature.name, 'result': sorted(result)},
        )
    size = os.path.getsize(output_path)
    if size <= 0:
        raise BridgeError(
            'character_export_failed',
            'Blender glTF export produced an empty file.',
            details={'armature': armature.name},
        )
    return size


def capture_object_rest(armature):
    return {
        'rotation_mode': armature.rotation_mode,
        'location': list(armature.location),
        'rotation_euler': list(armature.rotation_euler),
        'rotation_quaternion': list(armature.rotation_quaternion),
        'scale': list(armature.scale),
    }


def restore_object_rest(armature, rest):
    armature.rotation_mode = rest['rotation_mode']
    armature.location = rest['location']
    armature.scale = rest['scale']
    if rest['rotation_mode'] == 'QUATERNION':
        armature.rotation_quaternion = rest['rotation_quaternion']
    elif rest['rotation_mode'] in ('XYZ', 'XZY', 'YXZ', 'YZX', 'ZXY', 'ZYX'):
        armature.rotation_euler = rest['rotation_euler']


def reset_pose(armature, object_rest):
    restore_object_rest(armature, object_rest)
    for pose_bone in armature.pose.bones:
        pose_bone.matrix_basis = Matrix.Identity(4)


def assign_action(armature, action):
    animation_data = armature.animation_data or armature.animation_data_create()
    animation_data.use_nla = False
    for track in animation_data.nla_tracks:
        track.mute = True
    animation_data.action = action
    slots = list(getattr(action, 'slots', []))
    if slots and hasattr(animation_data, 'action_slot'):
        chosen = None
        for slot in slots:
            target_type = str(getattr(slot, 'target_id_type', 'OBJECT'))
            if target_type and target_type != 'OBJECT':
                continue
            name = str(getattr(slot, 'name_display', ''))
            identifier = str(getattr(slot, 'identifier', ''))
            if (
                armature.name in name
                or identifier in ('OBSlot', 'OBOBJECT')
                or identifier.endswith(armature.name)
            ):
                chosen = slot
                break
        if chosen is None:
            object_slots = [
                slot
                for slot in slots
                if str(getattr(slot, 'target_id_type', 'OBJECT')) in ('', 'OBJECT')
            ]
            chosen = object_slots[0] if object_slots else slots[0]
        try:
            animation_data.action_slot = chosen
        except Exception:
            pass


def sample_take(armature, action, bones, canonical, fps, object_rest, bone_units):
    assign_action(armature, action)
    start, end = float(action.frame_range[0]), float(action.frame_range[1])
    span = int(round(end - start))
    if span < 0:
        span = 0
    first = int(round(start))
    last = first + span
    frame_count = span + 1
    parent_of = {
        bone.name: (bone.parent.name if bone.parent is not None else None)
        for bone in bones
    }
    samples = {
        bone.name: {
            'translation': [],
            'rotation': [],
            'scale': [],
        }
        for bone in bones
    }
    previous_quat = {}
    for index in range(frame_count):
        reset_pose(armature, object_rest)
        bpy.context.scene.frame_set(first + index)
        depsgraph = bpy.context.evaluated_depsgraph_get()
        evaluated = armature.evaluated_get(depsgraph)
        armature_world = evaluated.matrix_world.copy()
        world_by_bone = {}
        for bone in bones:
            pose_bone = evaluated.pose.bones.get(bone.name)
            if pose_bone is None:
                raise BridgeError(
                    'invalid_action',
                    'Action "%s" evaluated without bone "%s" in armature "%s".'
                    % (action.name, bone.name, armature.name),
                )
            world_by_bone[bone.name] = armature_world @ pose_bone.matrix @ bone_units
        for bone in bones:
            raw = bone.name
            parent = parent_of[raw]
            if parent is None:
                local = world_by_bone[raw]
            else:
                local = world_by_bone[parent].inverted_safe() @ world_by_bone[raw]
            location, quaternion, scale = decompose_matrix(local)
            previous = previous_quat.get(raw)
            if previous is not None:
                dot = sum(a * b for a, b in zip(previous, quaternion))
                if dot < 0.0:
                    quaternion = [-component for component in quaternion]
            previous_quat[raw] = quaternion
            bucket = samples[raw]
            bucket['translation'].append(location)
            bucket['rotation'].append(quaternion)
            bucket['scale'].append(scale)
    times = [index / fps for index in range(frame_count)]
    joints = []
    for bone in bones:
        info = canonical[bone.name]
        bucket = samples[bone.name]
        joints.append({
            'id': info['id'],
            'rawName': bone.name,
            'translation': bucket['translation'],
            'rotation': bucket['rotation'],
            'scale': bucket['scale'],
        })
    return {
        'action': action.name,
        'rawActionName': action.name,
        'fps': fps,
        'fpsBase': float(bpy.context.scene.render.fps_base),
        'frameStart': first,
        'frameEnd': last,
        'frameCount': frame_count,
        'duration': (frame_count - 1) / fps,
        'times': times,
        'joints': joints,
    }


def collect_selected_actions(
    action_infos, selected, armatures, belongs_to, selected_is_skinned
):
    candidates = []
    invalid_actions = []
    for info in action_infos:
        if belongs_to(info, selected.name):
            action = info['action']
            start, end = (
                float(action.frame_range[0]),
                float(action.frame_range[1]),
            )
            span = int(round(end - start))
            candidates.append({
                'action': action,
                'rawName': info['rawName'],
                'name': derived_take_name(info['rawName'], selected.name),
                'embedded': selected_is_skinned,
                'frameStart': int(round(start)),
                'frameEnd': int(round(start)) + span,
                'frameCount': span + 1,
            })
        else:
            issues = []
            if info['fcurves'] == 0:
                issues.append('no_fcurves')
            elif info['targetBones'] and not info['matchedRigs']:
                missing = sorted(
                    set(info['targetBones'])
                    - {
                        bone.name
                        for armature in armatures
                        for bone in armature.data.bones
                    }
                )
                issues.append('missing_target_bones:' + ','.join(missing))
            elif not info['targetBones'] and not info['objectLevel']:
                issues.append('unsupported_channels')
            if issues and not info['matchedRigs']:
                invalid_actions.append({
                    'rawName': info['rawName'],
                    'name': derived_take_name(info['rawName'], selected.name),
                    'issues': issues,
                    'targetBones': list(info['targetBones']),
                })
    return candidates, invalid_actions


def invalid_action_error(invalid_actions, selected, items, requested=None):
    labels = ', '.join(
        '"%s" (%s)' % (item['rawName'], '; '.join(item['issues']))
        for item in items
    )
    message = (
        'FBX action is invalid in armature "%s": %s.'
        % (selected.name, labels)
    )
    if requested is not None:
        message = (
            'Requested FBX take "%s" is an invalid action in armature "%s": %s.'
            % (requested, selected.name, labels)
        )
    return BridgeError(
        'invalid_action',
        message,
        remediation='Fix the source action so its F-curves target existing '
        'bones on the selected armature.',
        details={
            'armature': selected.name,
            'actions': invalid_actions,
        },
    )


def do_import(request):
    input_path = request.get('input')
    if not isinstance(input_path, str) or not input_path:
        raise BridgeError('invalid_request', 'Request is missing "input".')
    if not os.path.isfile(input_path):
        raise BridgeError(
            'import_failed',
            'Input FBX file does not exist: "%s".' % input_path,
            details={'input': input_path},
        )
    profile = request.get('profile', 'mixamo')
    take_names = list(request.get('takeNames') or [])
    include_character = bool(request.get('includeCharacter', False))
    include_embedded = bool(request.get('includeEmbeddedActions', True))
    overrides = dict(request.get('sourceRigOverrides') or {})
    character_out = request.get('characterOut')

    clear_scene()
    try:
        bpy.ops.import_scene.fbx(
            filepath=input_path,
            use_anim=True,
            anim_offset=0.0,
        )
    except Exception as error:
        raise BridgeError(
            'import_failed',
            'Blender failed to import FBX: %s' % error,
            remediation='Verify the file is a valid binary or ASCII FBX file.',
            details={'input': input_path},
        )

    armatures = [obj for obj in bpy.data.objects if obj.type == 'ARMATURE']
    selected = select_armature(armatures, overrides)
    bones, canonical, namespace_prefixes = canonicalize_bones(
        selected, profile, overrides
    )

    armature_world_rest = selected.matrix_world.copy()
    # A uniform positive object scale (commonly .01 for centimetre FBX)
    # belongs to the armature node in glTF, outside the joint palette.
    # Change the units of bone *coordinates*, keeping the evaluated joint
    # origins fixed. Animated scales remain relative to this constant basis.
    scales = armature_world_rest.to_scale()
    uniform = scales.x
    if (uniform <= 1e-8 or armature_world_rest.to_3x3().determinant() <= 0
            or max(abs(s - uniform) for s in scales) > uniform * 1e-5
            or abs(uniform - 1.0) < 1e-6):
        uniform = 1.0
    bone_units = Matrix.Scale(1.0 / uniform, 4)
    object_rest = capture_object_rest(selected)
    bone_world_rest = {
        bone.name: armature_world_rest @ bone.matrix_local @ bone_units for bone in bones
    }
    rest_local = {}
    for bone in bones:
        if bone.parent is None:
            local = bone_world_rest[bone.name]
        else:
            local = (
                bone_world_rest[bone.parent.name].inverted_safe()
                @ bone_world_rest[bone.name]
            )
        rest_local[bone.name] = decompose_matrix(local)

    meshes = [
        obj
        for obj in bpy.data.objects
        if obj.type == 'MESH' and associated_armature(obj) == selected
    ]
    meshes.sort(key=lambda obj: obj.name)
    skinned_meshes = [
        mesh for mesh in meshes if is_skinned_mesh(mesh, selected)
    ]
    mesh_world_rest = {mesh.name: mesh.matrix_world.copy() for mesh in meshes}

    enumeration, action_infos, belongs_to = parse_takes(
        armatures, selected, list(bpy.data.actions)
    )

    selected_is_skinned = bool(skinned_meshes)
    candidates, invalid_actions = collect_selected_actions(
        action_infos, selected, armatures, belongs_to, selected_is_skinned
    )

    invalid_by_raw = {item['rawName']: item for item in invalid_actions}
    invalid_by_name = {}
    for item in invalid_actions:
        invalid_by_name.setdefault(item['name'], []).append(item)

    by_name = {}
    for candidate in candidates:
        by_name.setdefault(candidate['name'], []).append(candidate)
    ambiguous_names = {
        name: entries for name, entries in by_name.items() if len(entries) > 1
    }

    def ambiguous_error(name, entries):
        raws = [entry['rawName'] for entry in entries]
        return BridgeError(
            'ambiguous_take',
            'Take name "%s" matches multiple actions on armature "%s": %s.'
            % (name, selected.name, ', '.join('"%s"' % raw for raw in raws)),
            remediation='Pass the exact raw action name(s) in takeNames to '
            'select the take explicitly.',
            details={
                'armature': selected.name,
                'takeName': name,
                'candidates': [
                    {
                        'rawName': entry['rawName'],
                        'name': entry['name'],
                        'frameCount': entry['frameCount'],
                    }
                    for entry in entries
                ],
            },
        )

    selected_takes = []
    if take_names:
        if include_embedded is False:
            excluded = set()
            for candidate in candidates:
                if candidate['embedded']:
                    excluded.add(candidate['name'])
                    excluded.add(candidate['rawName'])
        else:
            excluded = set()
        seen_requests = set()
        for requested in take_names:
            if not isinstance(requested, str) or not requested:
                raise BridgeError(
                    'invalid_request',
                    'takeNames entries must be non-empty strings.',
                )
            if requested in seen_requests:
                continue
            seen_requests.add(requested)
            by_raw = [c for c in candidates if c['rawName'] == requested]
            if len(by_raw) == 1:
                if not include_embedded and by_raw[0]['embedded']:
                    raise BridgeError(
                        'take_excluded',
                        'Take "%s" is an embedded action on a skinned rig but '
                        'includeEmbeddedActions is false.' % requested,
                        remediation='Set includeEmbeddedActions=true or import '
                        'an animation-only FBX.',
                        details={'take': requested, 'armature': selected.name},
                    )
                selected_takes.append(by_raw[0])
                continue
            by_derived = by_name.get(requested, [])
            if len(by_derived) > 1:
                raise ambiguous_error(requested, by_derived)
            if len(by_derived) == 1:
                candidate = by_derived[0]
                if not include_embedded and candidate['embedded']:
                    raise BridgeError(
                        'take_excluded',
                        'Take "%s" is an embedded action on a skinned rig but '
                        'includeEmbeddedActions is false.' % requested,
                        remediation='Set includeEmbeddedActions=true or import '
                        'an animation-only FBX.',
                        details={'take': requested, 'armature': selected.name},
                    )
                selected_takes.append(candidate)
                continue
            if requested in invalid_by_raw or requested in invalid_by_name:
                items = (
                    [invalid_by_raw[requested]]
                    if requested in invalid_by_raw
                    else invalid_by_name[requested]
                )
                raise invalid_action_error(
                    invalid_actions, selected, items, requested=requested
                )
            other_rig_matches = []
            for info in action_infos:
                if belongs_to(info, selected.name):
                    continue
                if info['fcurves'] == 0 or not info['matchedRigs']:
                    continue
                derived = derived_take_name(
                    info['rawName'], info['matchedRigs'][0]
                )
                if requested in (info['rawName'], derived):
                    other_rig_matches.append((info, derived))
            if other_rig_matches:
                action_rigs = sorted(
                    {
                        rig
                        for info, _ in other_rig_matches
                        for rig in info['matchedRigs']
                    }
                )
                raise BridgeError(
                    'invalid_action',
                    'Requested take "%s" is not valid for armature "%s": it '
                    'animates %s.'
                    % (
                        requested,
                        selected.name,
                        ', '.join('"%s"' % rig for rig in action_rigs),
                    ),
                    remediation='Select one of those armatures via '
                    'sourceRigOverrides["armature"], or choose a take on the '
                    'selected armature.',
                    details={
                        'requested': requested,
                        'armature': selected.name,
                        'actionRigs': action_rigs,
                        'rawActionNames': [
                            info['rawName'] for info, _ in other_rig_matches
                        ],
                    },
                )
            if requested in excluded:
                raise BridgeError(
                    'take_excluded',
                    'Take "%s" is an embedded action on a skinned rig but '
                    'includeEmbeddedActions is false.' % requested,
                    remediation='Set includeEmbeddedActions=true or import an '
                    'animation-only FBX.',
                    details={'take': requested, 'armature': selected.name},
                )
            available = sorted(
                {candidate['name'] for candidate in candidates}
                | {item['name'] for item in invalid_actions}
            )
            available_raw = sorted(
                [c['rawName'] for c in candidates]
                + [item['rawName'] for item in invalid_actions]
            )
            raise BridgeError(
                'take_not_found',
                f'Take "{requested}" was not found in FBX armature '
                f'"{selected.name}". Available takes: {", ".join(available)}; '
                f'raw actions: {", ".join(available_raw)}.',
                remediation='Use one of the available take names or raw action '
                'names.',
                details={
                    'requested': requested,
                    'armature': selected.name,
                    'availableTakes': available,
                    'availableRawActions': available_raw,
                },
            )
    else:
        eligible = [
            candidate
            for candidate in candidates
            if include_embedded or not candidate['embedded']
        ]
        eligible_by_name = {}
        for candidate in eligible:
            eligible_by_name.setdefault(candidate['name'], []).append(candidate)
        ambiguous_eligible = {
            name: entries
            for name, entries in eligible_by_name.items()
            if len(entries) > 1
        }
        if ambiguous_eligible:
            name = sorted(ambiguous_eligible.keys())[0]
            raise ambiguous_error(name, ambiguous_eligible[name])
        if invalid_actions:
            raise invalid_action_error(invalid_actions, selected, invalid_actions)
        eligible.sort(key=lambda item: (item['name'], item['rawName']))
        selected_takes = eligible

    result_skeleton = {
        'name': selected.name,
        'joints': [],
        'skins': [],
        'metadata': {
            'profile': profile,
            'namespace': (
                namespace_prefixes[0] if namespace_prefixes else None
            ),
            'namespacePrefixes': sorted(set(namespace_prefixes)),
            'armature': selected.name,
            'skinned': selected_is_skinned,
            'rigMeshes': [mesh.name for mesh in meshes],
            'sourceArmatureScale': uniform,
            'unitScaleMetres': 1.0,
        },
    }
    skin_joint_ids = set()
    for bone in bones:
        info = canonical[bone.name]
        location, quaternion, scale = rest_local[bone.name]
        result_skeleton['joints'].append({
            'id': info['id'],
            'name': info['name'],
            'path': info['path'],
            'parentId': (
                canonical[bone.parent.name]['id']
                if bone.parent is not None
                else None
            ),
            'restTranslation': location,
            'restRotation': quaternion,
            'restScale': scale,
            'metadata': {
                'rawName': info['rawName'],
                'rawPath': info['rawPath'],
                'namespace': info['namespace'],
                'overrideApplied': info['override'],
            },
        })
    for mesh in skinned_meshes:
        joint_ids = [canonical[bone.name]['id'] for bone in bones]
        skin_joint_ids.update(joint_ids)
        inverse_binds = []
        for bone in bones:
            bind = bone_world_rest[bone.name]
            ibm = bind.inverted_safe() @ mesh_world_rest[mesh.name]
            inverse_binds.append(matrix_column_major(ibm))
        result_skeleton['skins'].append({
            'name': mesh.name,
            'jointIds': joint_ids,
            'inverseBindMatrices': inverse_binds,
        })
    # Joints absent from every skin palette are not skin joints.
    if result_skeleton['skins']:
        for joint in result_skeleton['joints']:
            joint['isSkinJoint'] = joint['id'] in skin_joint_ids
    else:
        for joint in result_skeleton['joints']:
            joint['isSkinJoint'] = False

    character_size = None
    if include_character:
        if not character_out:
            raise BridgeError(
                'invalid_request',
                'Request is missing "characterOut" for includeCharacter.',
            )

    fps = float(bpy.context.scene.render.fps) / float(
        bpy.context.scene.render.fps_base
    )
    result_takes = []
    for candidate in selected_takes:
        take = sample_take(
            selected,
            candidate['action'],
            bones,
            canonical,
            fps,
            object_rest,
            bone_units,
        )
        take['embedded'] = candidate['embedded']
        take['name'] = candidate['name']
        take['namespace'] = (
            namespace_prefixes[0] if namespace_prefixes else None
        )
        take['profile'] = profile
        result_takes.append(take)

    # Export last. Scaling the source data before evaluating its authored
    # f-curves would scale animated translations twice.
    if include_character:
        if selected.animation_data is not None:
            selected.animation_data.action = None
            selected.animation_data.use_nla = False
        reset_pose(selected, object_rest)
        if uniform != 1.0:
            # The renderer binds the first joint under the object. Bake the
            # static object basis as well, so extracted horizontal motion and
            # support heights use Y-up model space on both sides.
            selected.data.transform(armature_world_rest)
            selected.matrix_world = Matrix.Identity(4)
            bpy.context.view_layer.update()
            for mesh in skinned_meshes:
                mesh.matrix_world = mesh_world_rest[mesh.name]
            bpy.context.view_layer.update()
        character_size = export_character(selected, skinned_meshes, character_out)

    return {
        'bridgeVersion': BRIDGE_VERSION,
        'blenderVersion': blender_version(),
        'basis': {
            'rightAxis': '+X',
            'upAxis': '+Z',
            'forwardAxis': '+Y',
            'rightHanded': True,
            'unitScaleMetres': 1.0,
            'facingOffsetRadians': 0.0,
        },
        'enumerate': enumeration,
        'skeleton': result_skeleton,
        'takes': result_takes,
        'characterExport': (
            {
                'exported': True,
                'bytes': character_size,
            }
            if character_size is not None
            else None
        ),
    }


def main():
    command = None
    options = {}
    try:
        command, options = parse_args(sys.argv)
        if command == 'probe':
            payload = do_probe()
        elif command == 'import':
            request = read_json(options.get('request', ''))
            payload = do_import(request)
        else:
            raise BridgeError(
                'invalid_request',
                'Unknown bridge subcommand "%s".' % command,
            )
        write_json(options['out'], {'ok': True, **payload})
        return 0
    except BridgeError as error:
        if 'out' in options:
            write_json(options['out'], {
                'ok': False,
                'error': {
                    'code': error.code,
                    'message': error.message,
                    'remediation': error.remediation,
                    'details': error.details,
                },
            })
        print('SL_FBX_BRIDGE_ERROR: %s: %s' % (error.code, error.message),
              file=sys.stderr)
        return 1
    except Exception as error:  # pragma: no cover - defensive bridge guard
        if 'out' in options:
            write_json(options['out'], {
                'ok': False,
                'error': {
                    'code': 'bridge_exception',
                    'message': '%s: %s' % (type(error).__name__, error),
                    'details': {'traceback': traceback.format_exc()},
                },
            })
        print('SL_FBX_BRIDGE_EXCEPTION:\n' + traceback.format_exc(),
              file=sys.stderr)
        return 2


if __name__ == '__main__':
    exit_code = main()
    sys.stdout.flush()
    sys.stderr.flush()
    sys.exit(exit_code)
