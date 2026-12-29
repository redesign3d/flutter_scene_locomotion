"""Export an authored CC0 VRM 1.0 humanoid with the real VRM add-on, then
re-import it and emit profile-probe rows plus the exported humanoid mapping.

Run with the VRM Add-on for Blender available in BLENDER_USER_SCRIPTS:
    blender --background --factory-startup --python-exit-code 1 \
    --python tool/blender/vrm_profile_probe.py -- build/private-motion/vrm-rig.vrm

Outputs alongside the .vrm:
  .rows.json  Blender re-imported armature rows in profile-probe format
  .vrm.json   exported glTF VRMC_vrm humanoid mapping and node paths
"""
import addon_utils
import bpy
import json
import struct
import sys
from mathutils import Matrix, Vector

BONES = [
    ('hips', None, (0, 0, 0.96), (0, 0, 1.08)),
    ('spine', 'hips', (0, 0, 1.08), (0, 0, 1.22)),
    ('chest', 'spine', (0, 0, 1.22), (0, 0, 1.38)),
    ('upperChest', 'chest', (0, 0, 1.38), (0, 0, 1.49)),
    ('neck', 'upperChest', (0, 0, 1.49), (0, 0, 1.64)),
    ('head', 'neck', (0, 0, 1.64), (0, 0, 1.84)),
]
for s, sign in [('left', 1), ('right', -1)]:
    BONES += [
        (f'{s}Shoulder', 'upperChest', (sign * .06, 0, 1.49), (sign * .19, 0, 1.49)),
        (f'{s}UpperArm', f'{s}Shoulder', (sign * .19, 0, 1.49), (sign * .49, 0, 1.49)),
        (f'{s}LowerArm', f'{s}UpperArm', (sign * .49, 0, 1.49), (sign * .77, 0, 1.49)),
        (f'{s}Hand', f'{s}LowerArm', (sign * .77, 0, 1.49), (sign * .93, 0, 1.49)),
        (f'{s}UpperLeg', 'hips', (sign * .10, 0, 0.96), (sign * .10, 0, 0.54)),
        (f'{s}LowerLeg', f'{s}UpperLeg', (sign * .10, 0, 0.54), (sign * .10, 0, 0.10)),
        (f'{s}Foot', f'{s}LowerLeg', (sign * .10, 0, 0.10), (sign * .10, -.12, 0.04)),
        (f'{s}Toes', f'{s}Foot', (sign * .10, -.12, 0.04), (sign * .10, -.22, 0.04)),
    ]
    x1 = sign * .93
    for fname, off_y in [('Thumb', 0.04), ('Index', 0.02), ('Middle', 0.0), ('Ring', -0.02), ('Little', -0.04)]:
        if fname == 'Thumb':
            names = ['Metacarpal', 'Proximal', 'Distal']
            lengths = [.04, .03, .025]
        else:
            names = ['Proximal', 'Intermediate', 'Distal']
            lengths = [.035, .025, .02]
        parent = f'{s}Hand'
        pos = Vector((x1, off_y, 1.49))
        for part, length in zip(names, lengths):
            name = f'{s}{fname}{part}'
            tail = pos + Vector((sign * length, 0, 0))
            BONES.append((name, parent, tuple(pos), tuple(tail)))
            parent = name
            pos = tail


def humanoid_slots():
    slots = {'hips': 'hips', 'spine': 'spine', 'chest': 'chest', 'upperChest': 'upper_chest',
             'neck': 'neck', 'head': 'head'}
    for s in ['left', 'right']:
        for src, dst in [('Shoulder', 'shoulder'), ('UpperArm', 'upper_arm'), ('LowerArm', 'lower_arm'),
                         ('Hand', 'hand'), ('UpperLeg', 'upper_leg'), ('LowerLeg', 'lower_leg'),
                         ('Foot', 'foot'), ('Toes', 'toes')]:
            slots[f'{s}{src}'] = f'{s}_{dst}'
        for fname, short in [('Thumb', 'thumb'), ('Index', 'index'), ('Middle', 'middle'),
                             ('Ring', 'ring'), ('Little', 'little')]:
            parts = ([('Metacarpal', 'metacarpal'), ('Proximal', 'proximal'), ('Distal', 'distal')]
                     if fname == 'Thumb' else
                     [('Proximal', 'proximal'), ('Intermediate', 'intermediate'), ('Distal', 'distal')])
            for part, out in parts:
                slots[f'{s}{fname}{part}'] = f'{s}_{short}_{out}'
    return slots


def read_glb_json(path):
    data = open(path, 'rb').read()
    magic, version, length = struct.unpack('<4sII', data[:12])
    if magic != b'glTF' or version != 2 or length != len(data):
        raise RuntimeError('invalid GLB header')
    chunk_len, chunk_type = struct.unpack('<I4s', data[12:20])
    if chunk_type != b'JSON':
        raise RuntimeError('missing GLB JSON chunk')
    return json.loads(data[20:20 + chunk_len])


def main():
    output = sys.argv[sys.argv.index('--') + 1]
    bpy.ops.wm.read_factory_settings(use_empty=True)
    addon_utils.enable('VRM_Addon_for_Blender', default_set=True, persistent=True)
    arm_data = bpy.data.armatures.new('CC0Humanoid')
    arm = bpy.data.objects.new('CC0Humanoid', arm_data)
    bpy.context.collection.objects.link(arm)
    bpy.context.view_layer.objects.active = arm
    bpy.ops.object.mode_set(mode='EDIT')
    bones = {}
    for name, parent, head, tail in BONES:
        bone = arm_data.edit_bones.new(name)
        bone.head, bone.tail, bone.roll = head, tail, 0
        if parent:
            bone.parent = bones[parent]
            bone.use_connect = False
        bones[name] = bone
    bpy.ops.object.mode_set(mode='OBJECT')
    bpy.ops.mesh.primitive_cube_add(size=.2, location=(0, 0, 1.2))
    torso = bpy.context.object
    torso.name = 'CC0Torso'
    group = torso.vertex_groups.new(name='chest')
    group.add(list(range(len(torso.data.vertices))), 1.0, 'REPLACE')
    torso.parent = arm
    modifier = torso.modifiers.new('Armature', 'ARMATURE')
    modifier.object = arm
    ext = arm_data.vrm_addon_extension
    ext.spec_version = '1.0'
    meta = ext.vrm1.meta
    meta.vrm_name = 'L03 Authored CC0 Humanoid'
    meta.version = '1.0.0'
    meta.authors.add().value = 'L03 Verification'
    meta.copyright_information = 'CC0 1.0 Universal authored fixture'
    meta.contact_information = 'local verification fixture'
    meta.references.add().value = 'https://creativecommons.org/publicdomain/zero/1.0/'
    meta.avatar_permission = 'everyone'
    meta.commercial_usage = 'personalNonProfit'
    meta.credit_notation = 'unnecessary'
    meta.allow_redistribution = True
    meta.modification = 'allowModificationRedistribution'
    human = ext.vrm1.humanoid.human_bones
    for bone_name, human_name in humanoid_slots().items():
        getattr(human, human_name).node.bone_name = bone_name
    result = bpy.ops.export_scene.vrm(filepath=output, export_only_selections=False, ignore_warning=True)
    if result != {'FINISHED'}:
        raise RuntimeError(f'VRM export failed: {result}')
    glb = read_glb_json(output)
    extension = glb['extensions']['VRMC_vrm']
    human_bones = extension['humanoid']['humanBones']
    if extension.get('specVersion') != '1.0' or len(human_bones) != len(BONES):
        raise RuntimeError('unexpected exported VRMC_vrm metadata')

    bpy.ops.wm.read_factory_settings(use_empty=True)
    addon_utils.enable('VRM_Addon_for_Blender', default_set=True, persistent=True)
    result = bpy.ops.import_scene.vrm(filepath=output)
    if result != {'FINISHED'}:
        raise RuntimeError(f'VRM re-import failed: {result}')
    rig = max((o for o in bpy.context.scene.objects if o.type == 'ARMATURE'),
              key=lambda o: len(o.data.bones))
    # Blender front is -Y with anatomical left at +X; runtime is +X right,
    # +Y up, -Z forward.
    basis = Matrix(((-1, 0, 0, 0), (0, 0, 1, 0), (0, 1, 0, 0), (0, 0, 0, 1)))
    rows = []
    paths = {}
    for bone in rig.data.bones:
        parent = bone.parent
        def world(b):
            return basis @ rig.matrix_world @ b.matrix_local
        mat = world(bone)
        if parent:
            mat = world(parent).inverted() @ mat
        pos, quat, scale = mat.decompose()
        path = bone.name if parent is None else f'{paths[parent.name]}/{bone.name}'
        paths[bone.name] = path
        rows.append(dict(name=bone.name, parent=parent.name if parent else None,
                         position=list(pos), rotation=[quat.x, quat.y, quat.z, quat.w],
                         scale=list(scale)))
    node_names = {i: n.get('name') for i, n in enumerate(glb['nodes'])}
    node_paths = {}
    for key, value in human_bones.items():
        node_name = node_names[value['node']]
        if node_name not in paths:
            raise RuntimeError(f'exported bone node not re-imported: {node_name}')
        node_paths[str(value['node'])] = paths[node_name]
    with open(output + '.rows.json', 'w') as out:
        json.dump(rows, out)
    with open(output + '.vrm.json', 'w') as out:
        json.dump({
            'export': {
                'addon': 'VRM_Addon_for_Blender',
                'addon_version_note': 'v4.10.8 release archive',
                'source_url': 'https://github.com/saturday06/VRM-Addon-for-Blender',
                'license': 'MIT OR GPL-3.0-or-later',
                'blender': bpy.app.version_string,
                'spec_version': extension['specVersion'],
            },
            'metadata_sha256_input_bytes': len(open(output, 'rb').read()),
            'extension': extension,
            'paths': node_paths,
        }, out)
    print(f'VRM_PROBE_OK {len(rows)} bones {len(human_bones)} human_bones -> {output}')


if __name__ == '__main__':
    main()
