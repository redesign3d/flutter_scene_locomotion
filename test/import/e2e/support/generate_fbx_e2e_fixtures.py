# ruff: noqa
# pyright: reportMissingImports=false
"""Generate SL-016 end-to-end FBX fixtures with a real Blender install.

Authored synthetic data (CC0): one skinned Mixamo-namespaced base character
with the full canonical 20-joint humanoid hierarchy and two animation-only
FBX takes (walk at 30 fps, run at 30 fps). The generated files live under
`test/import/e2e/fixtures/fbx/`.

Run:
  /Applications/Blender.app/Contents/MacOS/Blender \
    --background --factory-startup --disable-autoexec --python-exit-code 1 \
    --python test/import/e2e/support/generate_fbx_e2e_fixtures.py -- \
    --out test/import/e2e/fixtures/fbx
"""

import hashlib
import json
import math
import os
import sys

import bpy
from mathutils import Euler, Vector

RIGHTS = (
    'CC0-1.0 / public-domain equivalent. Original synthetic data authored for '
    'scene_locomotion SL-016 by test/import/e2e/support/generate_fbx_e2e_fixtures.py; '
    'no third-party or proprietary motion capture, meshes or rigs.'
)

AXES = {
    'rightAxis': '+X',
    'upAxis': '+Z',
    'forwardAxis': '+Y',
    'rightHanded': True,
    'unitScaleMetres': 1.0,
}

PREFIX = 'mixamorig:'

# Canonical Mixamo hierarchy in Blender source coordinates (+Y forward, +Z up).
BONES = [
    ('Hips', (0.0, 0.0, 1.0), (0.0, 0.0, 1.125), None, 0.0),
    ('Spine', (0.0, 0.0, 1.25), (0.0, 0.0, 1.375), 'Hips', 0.0),
    ('Spine1', (0.0, 0.0, 1.5), (0.0, 0.0, 1.625), 'Spine', 0.0),
    ('Spine2', (0.0, 0.0, 1.75), (0.0, 0.0, 1.875), 'Spine1', 0.0),
    ('Neck', (0.0, 0.0, 1.875), (0.0, 0.0, 2.0), 'Spine2', 0.0),
    ('Head', (0.0, 0.0, 2.0), (0.0, 0.0, 2.125), 'Neck', 0.0),
    ('LeftShoulder', (-0.0625, 0.0, 1.875), (-0.0625, 0.0, 2.0), 'Spine2', 0.0),
    ('LeftUpperArm', (-0.1875, 0.0, 1.875), (-0.1875, 0.0, 2.0), 'LeftShoulder', 0.0),
    ('LeftLowerArm', (-0.4375, 0.0, 1.875), (-0.4375, 0.0, 2.0), 'LeftUpperArm', 0.0),
    ('LeftHand', (-0.6875, 0.0, 1.875), (-0.6875, 0.0, 2.0), 'LeftLowerArm', 0.0),
    ('RightShoulder', (0.0625, 0.0, 1.875), (0.0625, 0.0, 2.0), 'Spine2', 0.0),
    ('RightUpperArm', (0.1875, 0.0, 1.875), (0.1875, 0.0, 2.0), 'RightShoulder', 0.0),
    ('RightLowerArm', (0.4375, 0.0, 1.875), (0.4375, 0.0, 2.0), 'RightUpperArm', 0.0),
    ('RightHand', (0.6875, 0.0, 1.875), (0.6875, 0.0, 2.0), 'RightLowerArm', 0.0),
    ('LeftUpperLeg', (-0.125, 0.0, 1.0), (-0.125, 0.0, 1.125), 'Hips', 0.0),
    ('LeftLowerLeg', (-0.125, 0.0, 0.5), (-0.125, 0.0, 0.625), 'LeftUpperLeg', 0.0),
    ('LeftFoot', (-0.125, 0.0, 0.0), (-0.125, 0.0, 0.125), 'LeftLowerLeg', 0.0),
    ('RightUpperLeg', (0.125, 0.0, 1.0), (0.125, 0.0, 1.125), 'Hips', 0.0),
    ('RightLowerLeg', (0.125, 0.0, 0.5), (0.125, 0.0, 0.625), 'RightUpperLeg', 0.0),
    ('RightFoot', (0.125, 0.0, 0.0), (0.125, 0.0, 0.125), 'RightLowerLeg', 0.0),
]

MESH_PARTS = [
    ('Hips', (0.0, 0.0, 1.125), (0.125, 0.0625, 0.0625)),
    ('Spine1', (0.0, 0.0, 1.5625), (0.125, 0.0625, 0.125)),
    ('Head', (0.0, 0.0, 2.0625), (0.0625, 0.0625, 0.0625)),
    ('LeftUpperArm', (-0.3125, 0.0, 1.875), (0.125, 0.0625, 0.0625)),
    ('RightUpperArm', (0.3125, 0.0, 1.875), (0.125, 0.0625, 0.0625)),
    ('LeftUpperLeg', (-0.125, 0.0, 0.75), (0.0625, 0.0625, 0.25)),
    ('RightUpperLeg', (0.125, 0.0, 0.75), (0.0625, 0.0625, 0.25)),
]


def clear_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def configure_scene(fps=30, fps_base=1.0):
    scene = bpy.context.scene
    scene.render.fps = int(fps)
    scene.render.fps_base = float(fps_base)
    scene.frame_start = 1
    return scene


def create_armature(name='MixamoRig'):
    data = bpy.data.armatures.new(name + 'Data')
    armature = bpy.data.objects.new(name, data)
    bpy.context.scene.collection.objects.link(armature)
    bpy.context.view_layer.objects.active = armature
    armature.select_set(True)
    bpy.ops.object.mode_set(mode='EDIT')
    edit_bones = data.edit_bones
    for bone_name, head, tail, parent_name, roll in BONES:
        bone = edit_bones.new(PREFIX + bone_name)
        bone.head = Vector(head)
        bone.tail = Vector(tail)
        bone.roll = roll
        if parent_name is not None:
            bone.parent = edit_bones[PREFIX + parent_name]
    bpy.ops.object.mode_set(mode='OBJECT')
    return armature


def create_skinned_mesh(armature):
    vertices = []
    faces = []
    vertex_weights = []
    for bone_name, centre, half in MESH_PARTS:
        base = len(vertices)
        c = Vector(centre)
        for dx in (-1, 1):
            for dy in (-1, 1):
                for dz in (-1, 1):
                    vertices.append(
                        (
                            c.x + dx * half[0],
                            c.y + dy * half[1],
                            c.z + dz * half[2],
                        )
                    )
                    vertex_weights.append(bone_name)
        for face in (
            (0, 1, 3, 2),
            (4, 6, 7, 5),
            (0, 4, 5, 1),
            (2, 3, 7, 6),
            (0, 2, 6, 4),
            (1, 5, 7, 3),
        ):
            faces.append(tuple(base + index for index in face))
    mesh = bpy.data.meshes.new('BodyMesh')
    mesh.from_pydata(vertices, [], faces)
    mesh.update()
    material = bpy.data.materials.new('E2EBodyMaterial')
    material.use_nodes = True
    material.node_tree.nodes['Principled BSDF'].inputs[
        'Base Color'
    ].default_value = (0.75, 0.65, 0.55, 1.0)
    mesh.materials.append(material)
    mesh_object = bpy.data.objects.new('E2EBody', mesh)
    bpy.context.scene.collection.objects.link(mesh_object)
    groups = {}
    for bone_name in sorted({spec[0] for spec in BONES}):
        groups[bone_name] = mesh_object.vertex_groups.new(name=PREFIX + bone_name)
    for index, bone_name in enumerate(vertex_weights):
        groups[bone_name].add([index], 1.0, 'REPLACE')
    modifier = mesh_object.modifiers.new('Armature', 'ARMATURE')
    modifier.object = armature
    mesh_object.parent = armature
    return mesh_object


def begin_action(armature, name):
    action = bpy.data.actions.new(name)
    action.use_fake_user = True
    animation_data = armature.animation_data or armature.animation_data_create()
    animation_data.action = action
    if hasattr(action, 'slots') and hasattr(animation_data, 'action_slot'):
        try:
            slot = (
                action.slots.new(id_type='OBJECT', name=armature.name)
                if not action.slots
                else action.slots[0]
            )
            animation_data.action_slot = slot
        except Exception:
            pass
    return action


def key_quaternion(armature, bone_name, frame, euler):
    pose_bone = armature.pose.bones[PREFIX + bone_name]
    pose_bone.rotation_mode = 'QUATERNION'
    pose_bone.rotation_quaternion = Euler(euler, 'XYZ').to_quaternion()
    pose_bone.keyframe_insert(data_path='rotation_quaternion', frame=frame)


def key_location(armature, bone_name, frame, location):
    pose_bone = armature.pose.bones[PREFIX + bone_name]
    pose_bone.location = Vector(location)
    pose_bone.keyframe_insert(data_path='location', frame=frame)


def build_take_action(armature, action_name, span, leg_degrees, arm_degrees):
    """Authored cyclic take with keys at start, quarter, half, three-quarter, end."""
    begin_action(armature, action_name)
    frames = [1, 1 + span // 4, 1 + span // 2, 1 + span * 3 // 4, 1 + span]
    for frame in frames:
        u = (frame - 1) / float(span)
        phase = 2.0 * math.pi * u
        swing = math.cos(phase)
        bounce = math.sin(phase)
        key_location(
            armature,
            'Hips',
            frame,
            (0.0, 0.0, 0.02 * bounce),
        )
        key_quaternion(
            armature,
            'LeftUpperLeg',
            frame,
            (math.radians(leg_degrees) * swing, 0.0, 0.0),
        )
        key_quaternion(
            armature,
            'RightUpperLeg',
            frame,
            (-math.radians(leg_degrees) * swing, 0.0, 0.0),
        )
        key_quaternion(
            armature,
            'LeftLowerLeg',
            frame,
            (math.radians(leg_degrees * 0.5) * (0.5 - 0.5 * swing), 0.0, 0.0),
        )
        key_quaternion(
            armature,
            'LeftUpperArm',
            frame,
            (0.0, 0.0, math.radians(arm_degrees) * swing),
        )
        key_quaternion(
            armature,
            'RightUpperArm',
            frame,
            (0.0, 0.0, -math.radians(arm_degrees) * swing),
        )


def clear_active_action(armature):
    if armature.animation_data is not None:
        armature.animation_data.action = None


def export_fbx(path, armatures=(), meshes=(), bake_anim=True):
    for obj in bpy.context.view_layer.objects:
        obj.select_set(False)
    selected = list(armatures) + list(meshes)
    for obj in selected:
        obj.select_set(True)
    bpy.context.view_layer.objects.active = selected[0] if selected else None
    object_types = set()
    if armatures:
        object_types.add('ARMATURE')
    if meshes:
        object_types.add('MESH')
    bpy.ops.export_scene.fbx(
        filepath=path,
        use_selection=True,
        object_types=object_types,
        add_leaf_bones=False,
        use_armature_deform_only=False,
        use_mesh_modifiers=False,
        bake_anim=bake_anim,
        bake_anim_use_all_actions=True,
        bake_anim_use_nla_strips=False,
        bake_anim_force_startend_keying=True,
        bake_anim_step=1.0,
        bake_anim_simplify_factor=0.0,
        path_mode='AUTO',
        embed_textures=False,
        use_metadata=True,
    )


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        for chunk in iter(lambda: handle.read(65536), b''):
            digest.update(chunk)
    return digest.hexdigest()


def parse_args():
    args = sys.argv
    out = 'test/import/e2e/fixtures/fbx'
    if '--' in args:
        rest = args[args.index('--') + 1 :]
        if '--out' in rest:
            out = rest[rest.index('--out') + 1]
    return out


def main():
    out = parse_args()
    os.makedirs(os.path.join(out, 'motions'), exist_ok=True)
    files = {}

    # Skinned character: armature + mesh, no baked animation.
    clear_scene()
    configure_scene()
    armature = create_armature()
    mesh = create_skinned_mesh(armature)
    clear_active_action(armature)
    character_path = os.path.join(out, 'mixamo_full_character.fbx')
    export_fbx(character_path, [armature], [mesh], bake_anim=False)
    files['mixamo_full_character.fbx'] = {
        'kind': 'skinned Mixamo-namespaced base character',
        'joints': len(BONES),
        'fps': 30.0,
        'rights': RIGHTS,
        'axes': AXES,
    }

    # Animation-only takes: armature with one embedded action each.
    for action_name, span, leg_degrees, arm_degrees, file_name in (
        ('MixamoWalk', 30, 25.0, 18.0, 'motions/mixamo_walk.fbx'),
        ('MixamoRun', 18, 40.0, 32.0, 'motions/mixamo_run.fbx'),
    ):
        clear_scene()
        configure_scene()
        armature = create_armature()
        build_take_action(armature, action_name, span, leg_degrees, arm_degrees)
        clear_active_action(armature)
        path = os.path.join(out, file_name)
        export_fbx(path, [armature], [], bake_anim=True)
        files[file_name] = {
            'kind': 'animation-only FBX',
            'action': action_name,
            'joints': len(BONES),
            'fps': 30.0,
            'frameCount': span + 1,
            'duration': span / 30.0,
            'rights': RIGHTS,
            'axes': AXES,
        }

    for relative, record in files.items():
        path = os.path.join(out, relative)
        record['byteLength'] = os.path.getsize(path)
        record['sha256'] = sha256_file(path)
    manifest = {
        'generator': 'test/import/e2e/support/generate_fbx_e2e_fixtures.py',
        'generatedWithBlenderVersion': bpy.app.version_string,
        'rights': RIGHTS,
        'axes': AXES,
        'joints': [PREFIX + spec[0] for spec in BONES],
        'canonicalJoints': [spec[0] for spec in BONES],
        'files': files,
    }
    with open(os.path.join(out, 'manifest.json'), 'w', encoding='utf-8') as handle:
        json.dump(manifest, handle, indent=2, sort_keys=True)
        handle.write('\n')


if __name__ == '__main__':
    main()
