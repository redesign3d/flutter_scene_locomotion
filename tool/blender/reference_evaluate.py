# ruff: noqa
# pyright: reportMissingImports=false
"""Independent Blender scene evaluator used only by reference tests/tools.

This script is intentionally separate from `fbx_bridge.py`: it imports an FBX
file into a fresh factory-startup Blender scene, evaluates the scene at
requested times (seconds) and returns world-space joint transforms directly.
The bridge tests compare those transforms against world transforms
reconstructed from the bridge's `SourceAsset` tracks after coordinate
conversion.

Invocation:

    Blender --background --factory-startup --disable-autoexec \
        --python-exit-code 1 --python tool/blender/reference_evaluate.py -- \
        --request <request.json> --out <result.json>

Request JSON: {"input": path, "armature": name, "action": rawActionName,
"times": [seconds, ...]}.
"""

import json
import math
import os
import sys
import traceback

import bpy
from mathutils import Matrix


def write_json(path, payload):
    with open(path, 'w', encoding='utf-8') as handle:
        json.dump(payload, handle, ensure_ascii=False, allow_nan=False)


def decompose_world(matrix):
    location, rotation, scale = matrix.decompose()
    quat = [
        float(rotation.x),
        float(rotation.y),
        float(rotation.z),
        float(rotation.w),
    ]
    norm = math.sqrt(sum(value * value for value in quat))
    if norm > 0.0:
        quat = [value / norm for value in quat]
    else:
        quat = [0.0, 0.0, 0.0, 1.0]
    return {
        'translation': [float(location.x), float(location.y), float(location.z)],
        'rotation': quat,
        'scale': [float(scale.x), float(scale.y), float(scale.z)],
    }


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
            if str(getattr(slot, 'target_id_type', 'OBJECT')) not in ('', 'OBJECT'):
                continue
            name = str(getattr(slot, 'name_display', ''))
            identifier = str(getattr(slot, 'identifier', ''))
            if armature.name in name or identifier in ('OBSlot', 'OBOBJECT'):
                chosen = slot
                break
        if chosen is None:
            chosen = slots[0]
        try:
            animation_data.action_slot = chosen
        except Exception:
            pass


def main():
    arguments = sys.argv
    if '--' in arguments:
        arguments = arguments[arguments.index('--') + 1:]
    else:
        arguments = []
    options = {}
    index = 0
    while index + 1 < len(arguments):
        options[arguments[index].lstrip('-')] = arguments[index + 1]
        index += 2
    out_path = options.get('out')
    try:
        request = json.load(open(options['request'], encoding='utf-8'))
        bpy.ops.wm.read_factory_settings(use_empty=True)
        bpy.ops.import_scene.fbx(
            filepath=request['input'], use_anim=True, anim_offset=0.0
        )
        armatures = [obj for obj in bpy.data.objects if obj.type == 'ARMATURE']
        armature = None
        requested_armature = request.get('armature')
        if requested_armature is not None:
            for candidate in armatures:
                if candidate.name == requested_armature:
                    armature = candidate
                    break
        elif len(armatures) == 1:
            armature = armatures[0]
        if armature is None:
            raise RuntimeError('Reference evaluator could not select armature')
        action = bpy.data.actions.get(request['action'])
        if action is None:
            raise RuntimeError('Reference evaluator could not find action')
        rest_location = list(armature.location)
        rest_rotation_mode = armature.rotation_mode
        rest_euler = list(armature.rotation_euler)
        rest_quaternion = list(armature.rotation_quaternion)
        rest_scale = list(armature.scale)
        assign_action(armature, action)
        scene = bpy.context.scene
        effective_fps = float(scene.render.fps) / float(scene.render.fps_base)
        bone_names = sorted(bone.name for bone in armature.data.bones)
        samples = []
        for requested_time in request['times']:
            armature.rotation_mode = rest_rotation_mode
            armature.location = rest_location
            armature.scale = rest_scale
            if rest_rotation_mode == 'QUATERNION':
                armature.rotation_quaternion = rest_quaternion
            else:
                armature.rotation_euler = rest_euler
            for pose_bone in armature.pose.bones:
                pose_bone.matrix_basis = Matrix.Identity(4)
            frame_float = float(requested_time) * effective_fps
            nearest = round(frame_float)
            if abs(frame_float - nearest) < 1e-4:
                frame_float = float(nearest)
            frame = int(math.floor(frame_float))
            subframe = frame_float - frame
            scene.frame_set(frame, subframe=subframe)
            depsgraph = bpy.context.evaluated_depsgraph_get()
            evaluated = armature.evaluated_get(depsgraph)
            armature_world = evaluated.matrix_world.copy()
            joints = {}
            for bone_name in bone_names:
                pose_bone = evaluated.pose.bones.get(bone_name)
                if pose_bone is None:
                    raise RuntimeError(
                        'Evaluated armature lost bone "%s"' % bone_name
                    )
                world = armature_world @ pose_bone.matrix
                joints[bone_name] = decompose_world(world)
            samples.append({
                'time': float(requested_time),
                'frame': frame_float,
                'joints': joints,
            })
        payload = {
            'ok': True,
            'blenderVersion': '.'.join(
                str(int(part)) for part in bpy.app.version[:3]
            ),
            'fps': effective_fps,
            'armature': armature.name,
            'action': action.name,
            'bones': bone_names,
            'samples': samples,
        }
        write_json(out_path, payload)
        return 0
    except Exception as error:
        payload = {
            'ok': False,
            'error': {
                'code': 'reference_failed',
                'message': '%s: %s' % (type(error).__name__, error),
                'traceback': traceback.format_exc(),
            },
        }
        if out_path:
            write_json(out_path, payload)
        print('SL_FBX_REFERENCE_ERROR: %s' % error, file=sys.stderr)
        return 1


if __name__ == '__main__':
    code = main()
    sys.stdout.flush()
    sys.stderr.flush()
    sys.exit(code)
