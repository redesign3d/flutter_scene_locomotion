# ruff: noqa
# pyright: reportMissingImports=false
"""Generate redistributable synthetic FBX fixtures for the SL-010 bridge tests.

Run with a real Blender installation (4.2 LTS or 5.x), for example:

    /Applications/Blender.app/Contents/MacOS/Blender \
        --background --factory-startup --disable-autoexec \
        --python-exit-code 1 \
        --python tool/blender/generate_fbx_fixtures.py -- \
        --out test/import/fbx/fixtures

All geometry, skeletons and actions are authored here from scratch (CC0). The
script writes the `.fbx` files plus `manifest.json` with SHA-256 digests and
authored axes, units, FPS, duration, joint and action metadata.
"""

import hashlib
import json
import math
import os
import shutil
import struct
import sys
import zlib

import bpy
from mathutils import Euler, Vector

RIGHTS = (
    'CC0-1.0 / public-domain equivalent. Original synthetic data authored for '
    'scene_locomotion by tool/blender/generate_fbx_fixtures.py; no third-party '
    'or proprietary motion capture, meshes or rigs.'
)

AXES = {
    'rightAxis': '+X',
    'upAxis': '+Z',
    'forwardAxis': '+Y',
    'rightHanded': True,
    'unitScaleMetres': 1.0,
}

# Bone layout shared by the skinned character and both animation-only takes.
# Head/tail positions are Blender source coordinates (metres, +Y forward,
# +Z up). Roll values exercise bone-roll handling; arms/feet have non-trivial
# rest orientations and offsets.
BONES = [
    ('Hips', (0.0, 0.0, 1.00), (0.0, 0.0, 1.20), None, 0.35),
    ('Spine', (0.0, 0.0, 1.20), (0.0, 0.0, 1.50), 'Hips', -0.25),
    ('Head', (0.0, 0.0, 1.50), (0.0, 0.0, 1.80), 'Spine', 0.10),
    ('LeftArm', (-0.20, 0.0, 1.45), (-0.60, 0.0, 1.45), 'Spine', 0.60),
    ('LeftHand', (-0.60, 0.0, 1.45), (-0.75, 0.0, 1.45), 'LeftArm', 0.0),
    ('RightArm', (0.20, 0.0, 1.45), (0.60, 0.0, 1.45), 'Spine', -0.60),
    ('RightHand', (0.60, 0.0, 1.45), (0.75, 0.0, 1.45), 'RightArm', 0.0),
    ('Cape', (0.0, 0.15, 1.40), (0.0, 0.30, 1.10), 'Spine', 0.20),
    ('LeftLeg', (-0.12, 0.0, 1.00), (-0.12, 0.0, 0.55), 'Hips', 0.20),
    ('LeftFoot', (-0.12, 0.0, 0.55), (-0.12, 0.15, 0.55), 'LeftLeg', 0.0),
    ('LeftToe', (-0.12, 0.15, 0.55), (-0.12, 0.28, 0.55), 'LeftFoot', 0.0),
    ('RightLeg', (0.12, 0.0, 1.00), (0.12, 0.0, 0.55), 'Hips', -0.20),
    ('RightFoot', (0.12, 0.0, 0.55), (0.12, 0.15, 0.55), 'RightLeg', 0.0),
    ('RightToe', (0.12, 0.15, 0.55), (0.12, 0.28, 0.55), 'RightFoot', 0.0),
]

# Non-animated bones: cape and toes never receive authored keys.
NON_ANIMATED = {'Cape', 'LeftToe', 'RightToe'}

# Skinned mesh boxes: (bone, centre, half extents, material index).
MESH_PARTS = [
    ('Hips', (0.0, 0.0, 1.08), (0.18, 0.12, 0.14), 0),
    ('Spine', (0.0, 0.0, 1.35), (0.16, 0.11, 0.16), 0),
    ('Head', (0.0, 0.0, 1.65), (0.11, 0.11, 0.12), 1),
    ('LeftArm', (-0.40, 0.0, 1.45), (0.20, 0.055, 0.055), 0),
    ('LeftHand', (-0.67, 0.0, 1.45), (0.07, 0.05, 0.05), 1),
    ('RightArm', (0.40, 0.0, 1.45), (0.20, 0.055, 0.055), 0),
    ('RightHand', (0.67, 0.0, 1.45), (0.07, 0.05, 0.05), 1),
    ('Cape', (0.0, 0.22, 1.25), (0.10, 0.05, 0.20), 1),
    ('LeftLeg', (-0.12, 0.0, 0.78), (0.06, 0.06, 0.22), 0),
    ('LeftFoot', (-0.12, 0.05, 0.55), (0.055, 0.10, 0.04), 0),
    ('LeftToe', (-0.12, 0.20, 0.55), (0.05, 0.07, 0.035), 1),
    ('RightLeg', (0.12, 0.0, 0.78), (0.06, 0.06, 0.22), 0),
    ('RightFoot', (0.12, 0.05, 0.55), (0.055, 0.10, 0.04), 0),
    ('RightToe', (0.12, 0.20, 0.55), (0.05, 0.07, 0.035), 1),
]


def clear_scene():
    bpy.ops.wm.read_factory_settings(use_empty=True)


def configure_scene(fps, fps_base):
    scene = bpy.context.scene
    scene.render.fps = int(fps)
    scene.render.fps_base = float(fps_base)
    scene.frame_start = 1
    return scene


def create_armature(name, bone_specs, prefix=''):
    data = bpy.data.armatures.new(name + 'Data')
    armature = bpy.data.objects.new(name, data)
    bpy.context.scene.collection.objects.link(armature)
    bpy.context.view_layer.objects.active = armature
    armature.select_set(True)
    bpy.ops.object.mode_set(mode='EDIT')
    edit_bones = data.edit_bones
    for bone_name, head, tail, parent_name, roll in bone_specs:
        bone = edit_bones.new(prefix + bone_name)
        bone.head = Vector(head)
        bone.tail = Vector(tail)
        bone.roll = roll
        if parent_name is not None:
            bone.parent = edit_bones[prefix + parent_name]
    bpy.ops.object.mode_set(mode='OBJECT')
    return armature


def create_skinned_mesh(armature, prefix, bone_specs):
    vertices = []
    faces = []
    face_materials = []
    vertex_weights = []
    for bone_name, centre, half, material_index in MESH_PARTS:
        base = len(vertices)
        centre_vector = Vector(centre)
        for dx in (-1, 1):
            for dy in (-1, 1):
                for dz in (-1, 1):
                    vertices.append((
                        centre_vector.x + dx * half[0],
                        centre_vector.y + dy * half[1],
                        centre_vector.z + dz * half[2],
                    ))
                    weights = [(bone_name, 1.0)]
                    if bone_name == 'Spine' and dz < 0:
                        # Exercise multi-group weights (Hips/Spine blend).
                        weights = [('Spine', 0.65), ('Hips', 0.35)]
                    vertex_weights.append(weights)
        for face in (
            (0, 1, 3, 2),
            (4, 6, 7, 5),
            (0, 4, 5, 1),
            (2, 3, 7, 6),
            (0, 2, 6, 4),
            (1, 5, 7, 3),
        ):
            faces.append(tuple(base + index for index in face))
            face_materials.append(material_index)
    mesh = bpy.data.meshes.new('BodyMesh')
    mesh.from_pydata(vertices, [], faces)
    mesh.update()
    body_material = bpy.data.materials.new('BodyMat')
    body_material.use_nodes = True
    body_material.node_tree.nodes['Principled BSDF'].inputs[
        'Base Color'
    ].default_value = (0.75, 0.2, 0.2, 1.0)
    accent_material = bpy.data.materials.new('AccentMat')
    accent_material.use_nodes = True
    accent_material.node_tree.nodes['Principled BSDF'].inputs[
        'Base Color'
    ].default_value = (0.2, 0.7, 0.25, 1.0)
    mesh.materials.append(body_material)
    mesh.materials.append(accent_material)
    for polygon, material_index in zip(mesh.polygons, face_materials):
        polygon.material_index = material_index
    mesh_object = bpy.data.objects.new('Body', mesh)
    bpy.context.scene.collection.objects.link(mesh_object)
    groups = {}
    bone_names = {spec[0] for spec in bone_specs}
    for bone_name in sorted(
        bone_names | {group for weights in vertex_weights for group, _ in weights}
    ):
        raw_name = prefix + bone_name
        groups[bone_name] = mesh_object.vertex_groups.new(name=raw_name)
    for index, weights in enumerate(vertex_weights):
        for group_name, weight in weights:
            groups[group_name].add([index], weight, 'REPLACE')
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
    pose_bone = armature.pose.bones[bone_name]
    pose_bone.rotation_mode = 'QUATERNION'
    pose_bone.rotation_quaternion = Euler(euler, 'XYZ').to_quaternion()
    pose_bone.keyframe_insert(data_path='rotation_quaternion', frame=frame)


def key_location(armature, bone_name, frame, location):
    pose_bone = armature.pose.bones[bone_name]
    pose_bone.location = Vector(location)
    pose_bone.keyframe_insert(data_path='location', frame=frame)


def build_skinned_action(armature, prefix, action_name, span, peak_angle):
    """Animate a subset of bones with an explicit peak at the midpoint frame."""
    action = begin_action(armature, action_name)
    peak_frame = 1 + span // 2
    keys = [
        (1, 0.0, 0.0),
        (peak_frame, 1.0, 1.0),
        (1 + span, 0.0, 0.0),
    ]
    for frame, amount, bounce in keys:
        key_location(
            armature,
            prefix + 'Hips',
            frame,
            (0.0, 0.10 * amount, 0.04 * bounce),
        )
        key_quaternion(
            armature,
            prefix + 'Hips',
            frame,
            (0.0, 0.0, 0.20 * amount),
        )
        key_quaternion(
            armature,
            prefix + 'Spine',
            frame,
            (0.35 * amount * peak_angle, 0.0, 0.15 * amount),
        )
        key_quaternion(
            armature,
            prefix + 'Head',
            frame,
            (0.0, 0.25 * amount, 0.0),
        )
        key_quaternion(
            armature,
            prefix + 'LeftArm',
            frame,
            (0.0, 0.55 * amount, 0.20 * amount),
        )
        key_quaternion(
            armature,
            prefix + 'RightArm',
            frame,
            (0.0, -0.55 * amount, -0.20 * amount),
        )
        key_quaternion(
            armature,
            prefix + 'LeftLeg',
            frame,
            (0.40 * amount, 0.0, 0.0),
        )
        key_quaternion(
            armature,
            prefix + 'RightLeg',
            frame,
            (-0.40 * amount, 0.0, 0.0),
        )
        key_quaternion(
            armature,
            prefix + 'LeftFoot',
            frame,
            (0.20 * amount, 0.0, 0.0),
        )
        key_quaternion(
            armature,
            prefix + 'RightFoot',
            frame,
            (-0.20 * amount, 0.0, 0.0),
        )
    return action, peak_frame - 1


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


def clear_active_action(armature):
    if armature.animation_data is not None:
        armature.animation_data.action = None


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        for chunk in iter(lambda: handle.read(65536), b''):
            digest.update(chunk)
    return digest.hexdigest()



# ---------------------------------------------------------------------------
# Minimal binary FBX tree reader/writer used to author FBX metadata that
# Blender's exporter does not emit (non-identity PreRotation/PostRotation).
# Only the node/property subset produced by Blender's FBX 7.4 binary exporter
# is supported; arrays are re-written uncompressed and all node offsets are
# recomputed.
# ---------------------------------------------------------------------------


def _fbx_parse(path):
    data = open(path, 'rb').read()
    magic = data[:23]
    version = struct.unpack_from('<I', data, 23)[0]
    offset = 27
    wide = version >= 7500

    def read_properties(count):
        nonlocal offset
        props = []
        for _ in range(count):
            tag = chr(data[offset])
            offset += 1
            if tag == 'Y':
                value = struct.unpack_from('<h', data, offset)[0]
                offset += 2
            elif tag == 'C':
                value = data[offset]
                offset += 1
            elif tag == 'I':
                value = struct.unpack_from('<i', data, offset)[0]
                offset += 4
            elif tag == 'F':
                value = struct.unpack_from('<f', data, offset)[0]
                offset += 4
            elif tag == 'D':
                value = struct.unpack_from('<d', data, offset)[0]
                offset += 8
            elif tag == 'L':
                value = struct.unpack_from('<q', data, offset)[0]
                offset += 8
            elif tag in 'fdlib':
                count_values, encoding, stored = struct.unpack_from(
                    '<III', data, offset
                )
                offset += 12
                raw = data[offset:offset + stored]
                offset += stored
                if encoding == 1:
                    raw = zlib.decompress(raw)
                fmt = {'f': 'f', 'd': 'd', 'l': 'q', 'i': 'i', 'b': 'b'}[tag]
                value = list(
                    struct.unpack('<%d%s' % (count_values, fmt), raw)
                )
            elif tag in 'SR':
                length = struct.unpack_from('<I', data, offset)[0]
                offset += 4
                value = data[offset:offset + length]
                offset += length
            else:
                raise ValueError('unsupported FBX property tag %r' % tag)
            props.append((tag, value))
        return props

    def read_node():
        nonlocal offset
        if wide:
            end, prop_count, prop_length = struct.unpack_from(
                '<QQQ', data, offset
            )
            offset += 24
        else:
            end, prop_count, prop_length = struct.unpack_from(
                '<III', data, offset
            )
            offset += 12
        name_length = data[offset]
        offset += 1
        name = data[offset:offset + name_length].decode('ascii', 'replace')
        offset += name_length
        if end == 0:
            return None
        props = read_properties(prop_count)
        children = []
        while offset < end:
            child = read_node()
            if child is None:
                break
            children.append(child)
        return [name, props, children]

    nodes = []
    while offset < len(data):
        node = read_node()
        if node is None:
            break
        nodes.append(node)
    return magic, version, nodes


def _fbx_pack_property(tag, value):
    if tag == 'Y':
        return b'Y' + struct.pack('<h', int(value))
    if tag == 'C':
        return b'C' + bytes([int(value) & 0xff])
    if tag == 'I':
        return b'I' + struct.pack('<i', int(value))
    if tag == 'F':
        return b'F' + struct.pack('<f', float(value))
    if tag == 'D':
        return b'D' + struct.pack('<d', float(value))
    if tag == 'L':
        return b'L' + struct.pack('<q', int(value))
    if tag in 'fdlib':
        fmt = {'f': 'f', 'd': 'd', 'l': 'q', 'i': 'i', 'b': 'b'}[tag]
        raw = struct.pack('<%d%s' % (len(value), fmt), *value)
        return tag.encode() + struct.pack('<III', len(value), 0, len(raw)) + raw
    if tag in 'SR':
        return tag.encode() + struct.pack('<I', len(value)) + value
    raise ValueError('unsupported FBX property tag %r' % tag)


def _fbx_serialize(magic, version, nodes):
    wide = version >= 7500
    header_size = 24 if wide else 12
    null_size = 25 if wide else 13

    def node_size(node):
        name, props, children = node
        prop_bytes = b''.join(
            _fbx_pack_property(tag, value) for tag, value in props
        )
        size = (
            header_size
            + 1
            + len(name.encode('ascii'))
            + len(prop_bytes)
            + null_size
        )
        for child in children:
            size += node_size(child)
        return size

    chunks = []

    def write_node(node, start):
        name, props, children = node
        prop_bytes = b''.join(
            _fbx_pack_property(tag, value) for tag, value in props
        )
        end = start + node_size(node)
        if wide:
            chunks.append(struct.pack('<QQQ', end, len(props), len(prop_bytes)))
        else:
            chunks.append(struct.pack('<III', end, len(props), len(prop_bytes)))
        name_bytes = name.encode('ascii')
        chunks.append(bytes([len(name_bytes)]) + name_bytes + prop_bytes)
        position = start + header_size + 1 + len(name_bytes) + len(prop_bytes)
        for child in children:
            write_node(child, position)
            position += node_size(child)
        chunks.append(b'\x00' * null_size)
        return end

    chunks.append(magic)
    chunks.append(struct.pack('<I', version))
    position = 27
    for node in nodes:
        position = write_node(node, position)
    chunks.append(b'\x00' * null_size)
    return b''.join(chunks)


def _fbx_set_vector3d_property(model, name, values):
    for child in model[2]:
        if child[0] != 'Properties70':
            continue
        for prop in child[2]:
            if (
                prop[0] == 'P'
                and prop[1]
                and prop[1][0][0] == 'S'
                and prop[1][0][1] == name.encode()
            ):
                prop[1] = [
                    ('S', name.encode()),
                    ('S', b'Vector3D'),
                    ('S', b'Vector'),
                    ('S', b''),
                ] + [('D', float(value)) for value in values]
                return
        child[2].append([
            'P',
            [
                ('S', name.encode()),
                ('S', b'Vector3D'),
                ('S', b'Vector'),
                ('S', b''),
            ]
            + [('D', float(value)) for value in values],
            [],
        ])
        return
    raise ValueError('Model has no Properties70 node')


def _fbx_set_bool_property(model, name, value):
    for child in model[2]:
        if child[0] != 'Properties70':
            continue
        for prop in child[2]:
            if (
                prop[0] == 'P'
                and prop[1]
                and prop[1][0][0] == 'S'
                and prop[1][0][1] == name.encode()
            ):
                prop[1] = [
                    ('S', name.encode()),
                    ('S', b'bool'),
                    ('S', b''),
                    ('S', b''),
                    ('I', 1 if value else 0),
                ]
                return
        child[2].append([
            'P',
            [
                ('S', name.encode()),
                ('S', b'bool'),
                ('S', b''),
                ('S', b''),
                ('I', 1 if value else 0),
            ],
            [],
        ])
        return
    raise ValueError('Model has no Properties70 node')


def inject_model_prepost_rotation(path, model_name, pre, post, pivot=(0, 0, 0)):
    """Injects active PreRotation/PostRotation metadata into one FBX Model."""
    magic, version, nodes = _fbx_parse(path)
    objects = [node for node in nodes if node[0] == 'Objects']
    if not objects:
        raise ValueError('FBX has no Objects node')
    target = None
    for node in objects[0][2]:
        if node[0] != 'Model':
            continue
        raw = node[1][1][1]
        if raw.startswith(model_name.encode() + b'\x00'):
            target = node
            break
    if target is None:
        raise ValueError('FBX Model %r not found' % model_name)
    _fbx_set_vector3d_property(target, 'PreRotation', pre)
    _fbx_set_vector3d_property(target, 'PostRotation', post)
    _fbx_set_vector3d_property(target, 'RotationPivot', pivot)
    _fbx_set_bool_property(target, 'RotationActive', True)
    with open(path, 'wb') as handle:
        handle.write(_fbx_serialize(magic, version, nodes))


def joint_names(prefix, specs):
    return [prefix + spec[0] for spec in specs]


def build_skinned_fixture(out_dir):
    prefix = 'mixamorig:'
    clear_scene()
    configure_scene(30, 1.0)
    armature = create_armature('MixamoRig', BONES, prefix)
    mesh = create_skinned_mesh(armature, prefix, BONES)
    action, peak = build_skinned_action(
        armature, prefix, 'SkinnedWave', 30, 0.55
    )
    clear_active_action(armature)
    path = os.path.join(out_dir, 'skinned_character.fbx')
    export_fbx(path, [armature], [mesh], bake_anim=True)
    return {
        'id': 'skinned_character',
        'file': 'skinned_character.fbx',
        'kind': 'skinned',
        'description': (
            '14-bone Mixamo-namespaced rig with a two-material skinned body '
            '(multi-bone weights, non-animated cape/toe bones) and one embedded '
            'action.'
        ),
        'rights': RIGHTS,
        'source': 'tool/blender/generate_fbx_fixtures.py',
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'fps': 30.0,
        'fpsBase': 1.0,
        'frameCount': 31,
        'duration': 1.0,
        'joints': 14,
        'authoredJointNames': joint_names(prefix, BONES),
        'canonicalJointNames': [spec[0] for spec in BONES],
        'boneParents': {spec[0]: spec[3] for spec in BONES},
        'namespace': 'mixamorig:',
        'nonAnimatedBones': sorted(prefix + name for name in NON_ANIMATED),
        'materials': ['BodyMat', 'AccentMat'],
        'vertexCount': 112,
        'polygonCount': 84,
        'boneRollRadians': {spec[0]: spec[4] for spec in BONES},
        'actions': [
            {
                'name': 'SkinnedWave',
                'rawName': 'MixamoRig|MixamoRig|SkinnedWave',
                'embedded': True,
                'frameCount': 31,
                'duration': 1.0,
                'fps': 30.0,
                'peakFrame': peak,
            }
        ],
        'landmarks': {
            'endpoints': [0, 30],
            'extrema': [peak],
            'interior': list(range(1, 30)),
        },
        'expected': {
            'embeddedTakes': ['SkinnedWave'],
            'characterMesh': True,
            'skins': 1,
        },
    }


def build_unskinned_fixture(
    out_dir,
    fixture_id,
    file_name,
    rig_name,
    prefix,
    action_name,
    span,
    fps,
    fps_base,
    peak_angle,
    description,
):
    clear_scene()
    configure_scene(fps, fps_base)
    armature = create_armature(rig_name, BONES, prefix)
    action, peak = build_skinned_action(
        armature, prefix, action_name, span, peak_angle
    )
    clear_active_action(armature)
    path = os.path.join(out_dir, file_name)
    export_fbx(path, [armature], [], bake_anim=True)
    frame_count = span + 1
    authored_fps = float(fps) / float(fps_base)
    duration = span / authored_fps
    return {
        'id': fixture_id,
        'file': file_name,
        'kind': 'animation_only',
        'description': description,
        'rights': RIGHTS,
        'source': 'tool/blender/generate_fbx_fixtures.py',
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'fps': authored_fps,
        'fpsBase': float(fps_base),
        'frameCount': frame_count,
        'duration': duration,
        'joints': 14,
        'authoredJointNames': joint_names(prefix, BONES),
        'canonicalJointNames': [spec[0] for spec in BONES],
        'boneParents': {spec[0]: spec[3] for spec in BONES},
        'namespace': (
            prefix if prefix and prefix.startswith('mixamorig') else None
        ),
        'nonAnimatedBones': sorted(prefix + name for name in NON_ANIMATED),
        'actions': [
            {
                'name': action_name,
                'rawName': '%s|%s|%s' % (rig_name, rig_name, action_name),
                'embedded': False,
                'frameCount': frame_count,
                'duration': duration,
                'fps': authored_fps,
                'peakFrame': peak,
            }
        ],
        'landmarks': {
            'endpoints': [0, span],
            'extrema': [peak],
            'interior': list(range(1, span)),
        },
        'expected': {
            'embeddedTakes': [],
            'characterMesh': False,
            'skins': 0,
        },
    }


def build_multi_take_fixture(out_dir):
    clear_scene()
    configure_scene(25, 1.0)
    specs = [
        ('Root', (0.0, 0.0, 0.0), (0.0, 0.0, 0.5), None, 0.0),
        ('Mid', (0.0, 0.0, 0.5), (0.0, 0.0, 1.0), 'Root', 0.3),
        ('Tip', (0.0, 0.0, 1.0), (0.0, 0.0, 1.5), 'Mid', -0.2),
    ]
    armature = create_armature('MultiRig', specs)
    actions = []
    for name, span, angle in (
        ('MultiOne', 15, 0.4),
        ('MultiTwo', 25, 0.8),
    ):
        begin_action(armature, name)
        peak_frame = 1 + span // 2
        for frame, amount in ((1, 0.0), (peak_frame, 1.0), (1 + span, 0.0)):
            for bone_name, scale in (
                ('Root', 1.0),
                ('Mid', angle),
                ('Tip', angle * 0.5),
            ):
                key_quaternion(
                    armature,
                    bone_name,
                    frame,
                    (scale * amount, 0.0, 0.0),
                )
        actions.append({
            'name': name,
            'rawName': 'MultiRig|MultiRig|%s' % name,
            'embedded': False,
            'frameCount': span + 1,
            'duration': span / 25.0,
            'fps': 25.0,
            'peakFrame': peak_frame - 1,
        })
    clear_active_action(armature)
    path = os.path.join(out_dir, 'multi_take.fbx')
    export_fbx(path, [armature], [], bake_anim=True)
    return {
        'id': 'multi_take',
        'file': 'multi_take.fbx',
        'kind': 'animation_only_multi',
        'description': (
            'Three-bone rig with two actions at 25 fps and different durations; '
            'exercises take selection and non-30 fps sampling.'
        ),
        'rights': RIGHTS,
        'source': 'tool/blender/generate_fbx_fixtures.py',
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'fps': 25.0,
        'fpsBase': 1.0,
        'frameCount': 26,
        'duration': 1.0,
        'joints': 3,
        'authoredJointNames': ['Root', 'Mid', 'Tip'],
        'canonicalJointNames': ['Root', 'Mid', 'Tip'],
        'namespace': None,
        'actions': actions,
        'expected': {
            'takes': ['MultiOne', 'MultiTwo'],
            'characterMesh': False,
            'skins': 0,
        },
    }


def build_ambiguous_rigs_fixture(out_dir):
    clear_scene()
    configure_scene(30, 1.0)
    rig_a = create_armature(
        'RigA',
        [
            ('RootA', (0.0, 0.0, 0.0), (0.0, 0.0, 0.4), None, 0.0),
            ('ChildA', (0.0, 0.0, 0.4), (0.0, 0.0, 0.8), 'RootA', 0.2),
        ],
    )
    mesh = bpy.data.meshes.new('RigAMesh')
    mesh.from_pydata(
        [(-0.1, -0.1, 0.0), (0.1, -0.1, 0.0), (0.1, 0.1, 0.0), (-0.1, 0.1, 0.0)],
        [],
        [(0, 1, 2, 3)],
    )
    mesh.update()
    mesh_object = bpy.data.objects.new('RigABody', mesh)
    bpy.context.scene.collection.objects.link(mesh_object)
    group = mesh_object.vertex_groups.new(name='RootA')
    group.add([0, 1, 2, 3], 1.0, 'REPLACE')
    modifier = mesh_object.modifiers.new('Armature', 'ARMATURE')
    modifier.object = rig_a
    mesh_object.parent = rig_a
    rig_b = create_armature(
        'RigB',
        [
            ('RootB', (0.0, 0.0, 0.0), (0.0, 0.0, 0.4), None, 0.0),
            ('MidB', (0.0, 0.0, 0.4), (0.0, 0.0, 0.8), 'RootB', 0.1),
            ('TipB', (0.0, 0.0, 0.8), (0.0, 0.0, 1.2), 'MidB', -0.1),
        ],
    )
    for rig, action_name, bone_name, span in (
        (rig_a, 'TakeA', 'ChildA', 10),
        (rig_b, 'TakeB', 'TipB', 12),
    ):
        begin_action(rig, action_name)
        for frame, amount in ((1, 0.0), (1 + span // 2, 1.0), (1 + span, 0.0)):
            key_quaternion(rig, bone_name, frame, (0.3 * amount, 0.0, 0.0))
        clear_active_action(rig)
    path = os.path.join(out_dir, 'ambiguous_rigs.fbx')
    export_fbx(path, [rig_a, rig_b], [mesh_object], bake_anim=True)
    return {
        'id': 'ambiguous_rigs',
        'file': 'ambiguous_rigs.fbx',
        'kind': 'ambiguous_armatures',
        'description': (
            'Two armatures (RigA skinned 2-bone, RigB unskinned 3-bone) with '
            'one action each; requires explicit armature selection.'
        ),
        'rights': RIGHTS,
        'source': 'tool/blender/generate_fbx_fixtures.py',
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'fps': 30.0,
        'fpsBase': 1.0,
        'joints': [2, 3],
        'actionNames': ['TakeA', 'TakeB'],
        'rigNames': ['RigA', 'RigB'],
        'expected': {
            'error': 'ambiguous_armature',
            'selectedRigB': {'joints': 3, 'takes': ['TakeB']},
            'selectedRigA': {'joints': 2, 'takes': ['TakeA'], 'mesh': True},
        },
    }


def build_ambiguous_takes_fixture(out_dir):
    clear_scene()
    configure_scene(30, 1.0)
    specs = [
        ('Root', (0.0, 0.0, 0.0), (0.0, 0.0, 0.5), None, 0.0),
        ('Child', (0.0, 0.0, 0.5), (0.0, 0.0, 1.0), 'Root', 0.25),
    ]
    armature = create_armature('DupRig', specs)
    for name, span in (('DupTake', 8), ('DupRig|DupTake', 12)):
        begin_action(armature, name)
        for frame, amount in ((1, 0.0), (1 + span // 2, 1.0), (1 + span, 0.0)):
            key_quaternion(armature, 'Child', frame, (0.4 * amount, 0.0, 0.0))
    clear_active_action(armature)
    path = os.path.join(out_dir, 'ambiguous_takes.fbx')
    export_fbx(path, [armature], [], bake_anim=True)
    return {
        'id': 'ambiguous_takes',
        'file': 'ambiguous_takes.fbx',
        'kind': 'ambiguous_takes',
        'description': (
            'Single armature with two actions that derive the same take name '
            'after stripping the importer armature prefix; requires explicit '
            'raw action selection.'
        ),
        'rights': RIGHTS,
        'source': 'tool/blender/generate_fbx_fixtures.py',
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'fps': 30.0,
        'fpsBase': 1.0,
        'joints': 2,
        'authoredActionNames': ['DupTake', 'DupRig|DupTake'],
        'expected': {
            'error': 'ambiguous_take',
            'derivedTakeName': 'DupTake',
            'rawActionNames': [
                'DupRig|DupRig|DupRig|DupTake',
                'DupRig|DupRig|DupTake',
            ],
            'frameCountsByRawName': {
                'DupRig|DupRig|DupTake': 9,
                'DupRig|DupRig|DupRig|DupTake': 13,
            },
        },
    }


def build_namespace_collision_fixture(out_dir):
    clear_scene()
    configure_scene(30, 1.0)
    specs = [
        ('Hips', (0.0, 0.0, 0.0), (0.0, 0.0, 0.5), None, 0.0),
        ('mixamorig:Hips', (0.5, 0.0, 0.0), (0.5, 0.0, 0.5), None, 0.0),
    ]
    armature = create_armature('CollisionRig', specs)
    begin_action(armature, 'CollisionTake')
    for frame, amount in ((1, 0.0), (4, 1.0), (7, 0.0)):
        key_quaternion(armature, 'Hips', frame, (0.3 * amount, 0.0, 0.0))
    clear_active_action(armature)
    path = os.path.join(out_dir, 'namespace_collision.fbx')
    export_fbx(path, [armature], [], bake_anim=True)
    return {
        'id': 'namespace_collision',
        'file': 'namespace_collision.fbx',
        'kind': 'namespace_collision',
        'description': (
            'Two root bones named Hips and mixamorig:Hips; profile mixamo '
            'collides until sourceRigOverrides renames one explicitly.'
        ),
        'rights': RIGHTS,
        'source': 'tool/blender/generate_fbx_fixtures.py',
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'fps': 30.0,
        'fpsBase': 1.0,
        'joints': 2,
        'authoredJointNames': ['Hips', 'mixamorig:Hips'],
        'rawNames': ['Hips', 'mixamorig:Hips'],
        'expected': {
            'error': 'namespace_collision',
            'rawProfileIds': ['Hips', 'mixamorig:Hips'],
            'override': {'mixamorig:Hips': 'MixamoHips'},
            'overriddenIds': ['Hips', 'MixamoHips'],
        },
    }



def build_prepost_fixtures(out_dir):
    clear_scene()
    configure_scene(30, 1.0)
    specs = [
        ('Root', (0.0, 0.0, 0.0), (0.0, 0.0, 0.5), None, 0.0),
        ('Mid', (0.0, 0.0, 0.5), (0.0, 0.0, 1.0), 'Root', 0.2),
        ('Tip', (0.0, 0.0, 1.0), (0.0, 0.0, 1.5), 'Mid', -0.1),
    ]
    armature = create_armature('PrePostRig', specs)
    span = 10
    begin_action(armature, 'PrePostTake')
    peak_frame = 1 + span // 2
    for frame, amount in ((1, 0.0), (peak_frame, 1.0), (1 + span, 0.0)):
        key_quaternion(armature, 'Root', frame, (0.25 * amount, 0.1 * amount, 0.0))
        key_quaternion(
            armature, 'Mid', frame, (0.0, 0.5 * amount, 0.3 * amount)
        )
        key_quaternion(
            armature, 'Tip', frame, (0.4 * amount, 0.0, -0.2 * amount)
        )
    clear_active_action(armature)
    base_path = os.path.join(out_dir, 'prepost_base.fbx')
    rotation_path = os.path.join(out_dir, 'prepost_rotation.fbx')
    export_fbx(base_path, [armature], [], bake_anim=True)
    shutil.copyfile(base_path, rotation_path)
    inject_model_prepost_rotation(
        rotation_path,
        'Mid',
        pre=(0.0, 0.0, 30.0),
        post=(0.0, 0.0, -20.0),
        pivot=(0.0, 0.0, 0.0),
    )
    common = {
        'kind': 'animation_only',
        'rights': RIGHTS,
        'source': 'tool/blender/generate_fbx_fixtures.py',
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'fps': 30.0,
        'fpsBase': 1.0,
        'frameCount': span + 1,
        'duration': span / 30.0,
        'joints': 3,
        'authoredJointNames': ['Root', 'Mid', 'Tip'],
        'canonicalJointNames': ['Root', 'Mid', 'Tip'],
        'boneParents': {'Root': None, 'Mid': 'Root', 'Tip': 'Mid'},
        'namespace': None,
        'actions': [
            {
                'name': 'PrePostTake',
                'rawName': 'PrePostRig|PrePostRig|PrePostTake',
                'embedded': False,
                'frameCount': span + 1,
                'duration': span / 30.0,
                'fps': 30.0,
                'peakFrame': peak_frame - 1,
            }
        ],
        'landmarks': {
            'endpoints': [0, span],
            'extrema': [peak_frame - 1],
            'interior': list(range(1, span)),
        },
        'expected': {
            'embeddedTakes': [],
            'characterMesh': False,
            'skins': 0,
        },
    }
    base = {
        'id': 'prepost_base',
        'file': 'prepost_base.fbx',
        'description': (
            'Three-bone control rig without active PreRotation/PostRotation '
            'metadata; control for prepost_rotation.fbx.'
        ),
        'prePostRotation': None,
        **common,
    }
    rotation = {
        'id': 'prepost_rotation',
        'file': 'prepost_rotation.fbx',
        'description': (
            'Same authored rig/action as prepost_base.fbx after binary FBX '
            'metadata injection: Model Mid carries RotationActive=true, '
            'PreRotation=(0,0,30) deg, PostRotation=(0,0,-20) deg.'
        ),
        'prePostRotation': {
            'bone': 'Mid',
            'rawBone': 'Mid',
            'rotationActive': True,
            'preRotationDegrees': [0.0, 0.0, 30.0],
            'postRotationDegrees': [0.0, 0.0, -20.0],
            'rotationPivot': [0.0, 0.0, 0.0],
        },
        **common,
    }
    return [base, rotation]


def build_object_animated_fixture(out_dir):
    clear_scene()
    configure_scene(24, 1.0)
    specs = [
        ('Root', (0.0, 0.0, 0.0), (0.0, 0.0, 0.5), None, 0.0),
        ('Mid', (0.0, 0.0, 0.5), (0.0, 0.0, 1.0), 'Root', 0.15),
        ('Tip', (0.0, 0.0, 1.0), (0.0, 0.0, 1.5), 'Mid', -0.15),
    ]
    armature = create_armature('ObjectAnimRig', specs)
    span = 12
    peak_frame = 1 + span // 2
    armature.rotation_mode = 'XYZ'
    begin_action(armature, 'ObjectAndBoneTake')
    for frame, amount in ((1, 0.0), (peak_frame, 1.0), (1 + span, 0.0)):
        # Object-level animated transform: only the evaluated dependency graph
        # (armature object world matrix) carries this offset, not bone F-curves.
        armature.location = (0.4 * amount, 0.2 * amount, 0.05 * amount)
        armature.rotation_euler = (0.0, 0.0, 0.35 * amount)
        armature.keyframe_insert(data_path='location', frame=frame)
        armature.keyframe_insert(data_path='rotation_euler', frame=frame)
        key_quaternion(armature, 'Mid', frame, (0.4 * amount, 0.2 * amount, 0.0))
        key_quaternion(armature, 'Tip', frame, (0.0, 0.25 * amount, 0.3 * amount))
    clear_active_action(armature)
    path = os.path.join(out_dir, 'object_animated.fbx')
    export_fbx(path, [armature], [], bake_anim=True)
    return {
        'id': 'object_animated',
        'file': 'object_animated.fbx',
        'kind': 'object_animation',
        'description': (
            'Three-bone rig at 24 fps whose action animates the armature object '
            'transform (location/rotation_euler) and pose bones; proves the '
            'bridge samples the evaluated depsgraph including object-level and '
            'parent-chain animation.'
        ),
        'rights': RIGHTS,
        'source': 'tool/blender/generate_fbx_fixtures.py',
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'fps': 24.0,
        'fpsBase': 1.0,
        'frameCount': span + 1,
        'duration': span / 24.0,
        'joints': 3,
        'authoredJointNames': ['Root', 'Mid', 'Tip'],
        'canonicalJointNames': ['Root', 'Mid', 'Tip'],
        'boneParents': {'Root': None, 'Mid': 'Root', 'Tip': 'Mid'},
        'namespace': None,
        'objectAnimated': True,
        'objectLevelChannels': ['location', 'rotation_euler'],
        'objectLocationPeakSource': [0.4, 0.2, 0.05],
        'objectRotationPeakRadiansZ': 0.35,
        'actions': [
            {
                'name': 'ObjectAndBoneTake',
                'rawName': 'ObjectAnimRig|ObjectAnimRig|ObjectAndBoneTake',
                'embedded': False,
                'frameCount': span + 1,
                'duration': span / 24.0,
                'fps': 24.0,
                'peakFrame': peak_frame - 1,
            }
        ],
        'landmarks': {
            'endpoints': [0, span],
            'extrema': [peak_frame - 1],
            'interior': list(range(1, span)),
        },
        'expected': {
            'embeddedTakes': [],
            'characterMesh': False,
            'skins': 0,
            'objectLevelAnimated': True,
        },
    }


def build_no_armature_fixture(out_dir):
    clear_scene()
    configure_scene(30, 1.0)
    mesh = bpy.data.meshes.new('PropMesh')
    mesh.from_pydata(
        [(0.0, 0.0, 0.0), (1.0, 0.0, 0.0), (1.0, 1.0, 0.0), (0.0, 1.0, 0.0)],
        [],
        [(0, 1, 2, 3)],
    )
    mesh.update()
    mesh_object = bpy.data.objects.new('PropMesh', mesh)
    bpy.context.scene.collection.objects.link(mesh_object)
    path = os.path.join(out_dir, 'no_armature.fbx')
    export_fbx(path, [], [mesh_object], bake_anim=False)
    return {
        'id': 'no_armature',
        'file': 'no_armature.fbx',
        'kind': 'no_armature',
        'description': 'Mesh-only FBX without an armature.',
        'rights': RIGHTS,
        'source': 'tool/blender/generate_fbx_fixtures.py',
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'joints': 0,
        'expected': {'error': 'no_armature'},
    }


def build_malformed_fixture(out_dir):
    path = os.path.join(out_dir, 'malformed.fbx')
    with open(path, 'wb') as handle:
        handle.write(
            b'SL-010 malformed FBX fixture: this is not a valid FBX file.\n'
        )
    return {
        'id': 'malformed',
        'file': 'malformed.fbx',
        'kind': 'malformed',
        'description': 'Authored non-FBX bytes used for failed-import tests.',
        'rights': RIGHTS,
        'source': 'tool/blender/generate_fbx_fixtures.py',
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'joints': 0,
        'expected': {'error': 'import_failed'},
    }


def main():
    arguments = sys.argv
    if '--' in arguments:
        arguments = arguments[arguments.index('--') + 1:]
    else:
        arguments = []
    out_dir = None
    index = 0
    while index < len(arguments):
        if arguments[index] == '--out' and index + 1 < len(arguments):
            out_dir = arguments[index + 1]
            index += 2
        else:
            index += 1
    if not out_dir:
        print('Usage: generate_fbx_fixtures.py -- --out <dir>', file=sys.stderr)
        sys.exit(2)
    out_dir = os.path.abspath(out_dir)
    os.makedirs(out_dir, exist_ok=True)

    fixtures = []
    fixtures.append(build_skinned_fixture(out_dir))
    fixtures.append(
        build_unskinned_fixture(
            out_dir,
            fixture_id='take_plain_30fps',
            file_name='take_plain_30fps.fbx',
            rig_name='PlainRig',
            prefix='',
            action_name='PlainMarch',
            span=45,
            fps=30,
            fps_base=1.0,
            peak_angle=0.45,
            description=(
                'Unskinned 14-bone rig with one action at 30 fps over 46 frames '
                '(1.5 s) and no Mixamo namespace.'
            ),
        )
    )
    fixtures.append(
        build_unskinned_fixture(
            out_dir,
            fixture_id='take_fractional_fps',
            file_name='take_fractional_fps.fbx',
            rig_name='FractionalRig',
            prefix='mixamorig1:',
            action_name='FractionalSprint',
            span=48,
            fps=30,
            fps_base=1.001,
            peak_angle=0.65,
            description=(
                'Unskinned 14-bone rig with a mixamorig1: namespace and one '
                'action at fractional 30/1.001 fps over 49 frames (~1.6016 s).'
            ),
        )
    )
    fixtures.append(build_multi_take_fixture(out_dir))
    fixtures.append(build_ambiguous_rigs_fixture(out_dir))
    fixtures.append(build_ambiguous_takes_fixture(out_dir))
    fixtures.append(build_namespace_collision_fixture(out_dir))
    fixtures.extend(build_prepost_fixtures(out_dir))
    fixtures.append(build_object_animated_fixture(out_dir))
    fixtures.append(build_no_armature_fixture(out_dir))
    fixtures.append(build_malformed_fixture(out_dir))

    for fixture in fixtures:
        path = os.path.join(out_dir, fixture['file'])
        fixture['sha256'] = sha256_file(path)
        fixture['bytes'] = os.path.getsize(path)

    manifest = {
        'schemaVersion': 1,
        'generator': 'tool/blender/generate_fbx_fixtures.py',
        'generatedWithBlenderVersion': bpy.app.version_string,
        'rights': RIGHTS,
        'axes': AXES,
        'units': {'unitScaleMetres': 1.0},
        'notes': (
            'Synthetic fixtures authored from scratch. FBX header timestamps '
            'may change hashes when regenerated; manifest hashes always match '
            'the committed files.'
        ),
        'fixtures': fixtures,
    }
    manifest_path = os.path.join(out_dir, 'manifest.json')
    with open(manifest_path, 'w', encoding='utf-8') as handle:
        json.dump(manifest, handle, indent=2, ensure_ascii=False)
        handle.write('\n')
    print('SL_FBX_FIXTURES: wrote %d fixtures to %s' % (len(fixtures), out_dir))


if __name__ == '__main__':
    main()
