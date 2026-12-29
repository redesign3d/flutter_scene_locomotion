"""Blender-side regression probe for stale F-curve detection in fbx_bridge.py.

The FBX exporter/importer cannot round-trip a stale `pose.bones["GhostBone"]`
target (it either bakes valid channels or drops the curve). This probe builds
the equivalent in-memory Blender action and calls the production bridge helper
paths that classify and diagnose such an action.
"""

import importlib.util
import json
import sys

import bpy


def parse_args():
    argv = sys.argv[sys.argv.index('--') + 1:] if '--' in sys.argv else []
    if len(argv) != 2:
        raise SystemExit('usage: -- <fbx_bridge.py> <result.json>')
    return argv[0], argv[1]


def load_bridge(path):
    spec = importlib.util.spec_from_file_location('fbx_bridge', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def make_action(name, targets):
    action = bpy.data.actions.new(name)
    curves = []
    if hasattr(action, 'fcurves'):
        for bone in targets:
            curves.append(action.fcurves.new(
                data_path='pose.bones["%s"].rotation_quaternion' % bone,
                index=0,
            ))
    else:
        slot = action.slots.new(id_type='OBJECT', name=name)
        layer = action.layers.new('Layer')
        strip = layer.strips.new(type='KEYFRAME')
        channelbag = strip.channelbag(slot, ensure=True)
        for bone in targets:
            curves.append(channelbag.fcurves.new(
                data_path='pose.bones["%s"].rotation_quaternion' % bone,
                index=0,
            ))
    for curve in curves:
        curve.keyframe_points.insert(1, 1.0)
        curve.keyframe_points.insert(10, 0.5)
    return action


def main():
    bridge_path, out_path = parse_args()
    bridge = load_bridge(bridge_path)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    armature = bpy.data.armatures.new('StaleRigData')
    rig = bpy.data.objects.new('StaleRig', armature)
    bpy.context.scene.collection.objects.link(rig)
    bpy.context.view_layer.objects.active = rig
    rig.select_set(True)
    bpy.ops.object.mode_set(mode='EDIT')
    root = armature.edit_bones.new('Root')
    root.head = (0.0, 0.0, 0.0)
    root.tail = (0.0, 0.0, 0.5)
    bpy.ops.object.mode_set(mode='OBJECT')

    stale = make_action('StaleTake', ['Root', 'GhostBone'])
    valid = make_action('ValidTake', ['Root'])
    rig.animation_data_create()
    rig.animation_data.action = stale

    enumeration, action_infos, belongs_to = bridge.parse_takes(
        [rig], rig, list(bpy.data.actions)
    )
    _, invalid = bridge.collect_selected_actions(
        action_infos, rig, [rig], belongs_to, False
    )
    info = {item['rawName']: item for item in action_infos}
    error = bridge.invalid_action_error(invalid, rig, invalid, requested='StaleTake')
    result = {
        'enumeration': enumeration,
        'invalid': invalid,
        'staleTargets': info['StaleTake']['targetBones'],
        'staleMatchedRigs': info['StaleTake']['matchedRigs'],
        'validMatchedRigs': info['ValidTake']['matchedRigs'],
        'error': {
            'code': error.code,
            'message': error.message,
            'remediation': error.remediation,
            'details': error.details,
        },
    }
    with open(out_path, 'w', encoding='utf-8') as handle:
        json.dump(result, handle, sort_keys=True)
    print('SL_STALE_CURVE_PROBE_OK')


if __name__ == '__main__':
    main()
