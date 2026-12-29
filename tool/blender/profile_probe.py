"""Private hierarchy check. Do not redistribute an input rig or its output."""
import bpy
import json
import sys
from pathlib import Path
from mathutils import Matrix

source, output = sys.argv[sys.argv.index("--") + 1:sys.argv.index("--") + 3]
mode = sys.argv[sys.argv.index("--") + 3] if len(sys.argv) > sys.argv.index("--") + 3 else "blender"
bpy.ops.wm.read_factory_settings(use_empty=True)
if source == "rigify":
    bpy.ops.preferences.addon_enable(module="rigify")
    bpy.ops.object.armature_human_metarig_add()
    bpy.ops.pose.rigify_generate()
else:
    bpy.ops.import_scene.fbx(filepath=source, use_anim=False)
rig = max((x for x in bpy.context.scene.objects if x.type == "ARMATURE"),
          key=lambda x: len(x.data.bones))
if mode == "blender-local":
    # Armature-local coordinates use the authored Blender axes (left at +X,
    # toes toward -Y, up +Z) in centimetres. Ignore the importer's armature
    # rotation, scale to metres and map to runtime (+X right, +Y up, -Z forward).
    unit = Matrix.Scale(rig.matrix_world.to_scale().x, 4)
    basis3 = Matrix(((-1, 0, 0), (0, 0, 1), (0, 1, 0)))

    def world(b):
        return unit @ b.matrix_local

    def convert(mat):
        pos, q, scl = mat.decompose()
        pos = basis3 @ pos
        q = (basis3 @ q.to_matrix() @ basis3.transposed()).to_quaternion()
        return pos, q, scl
elif mode == "blender":
    # Blender's authored front is -Y, with anatomical left at +X and up +Z.
    # Map it to the package's runtime basis: +X right, +Y up, -Z forward.
    basis = Matrix(((-1, 0, 0, 0), (0, 0, 1, 0), (0, 1, 0, 0), (0, 0, 0, 1)))

    def world(b):
        return basis @ rig.matrix_world @ b.matrix_local

    def convert(mat):
        return mat.decompose()
else:
    raise SystemExit(f"unknown basis mode: {mode}")
joints = []
for bone in rig.data.bones:
    if source == "rigify" and not bone.name.startswith("DEF-"):
        continue
    parent = bone.parent
    while parent and source == "rigify" and not parent.name.startswith("DEF-"):
        parent = parent.parent
    mat = world(bone)
    if parent:
        mat = world(parent).inverted() @ mat
    pos, q, scl = convert(mat)
    joints.append(dict(name=bone.name, parent=parent.name if parent else None,
                       position=list(pos), rotation=[q.x, q.y, q.z, q.w], scale=list(scl)))
Path(output).write_text(json.dumps(joints))
