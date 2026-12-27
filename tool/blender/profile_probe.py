"""Private hierarchy check. Do not redistribute an input rig or its output."""
import bpy
import json
import sys
from pathlib import Path
from mathutils import Matrix

source, output = sys.argv[sys.argv.index("--") + 1:]
bpy.ops.wm.read_factory_settings(use_empty=True)
if source == "rigify":
    bpy.ops.preferences.addon_enable(module="rigify")
    bpy.ops.object.armature_human_metarig_add()
    bpy.ops.pose.rigify_generate()
else:
    bpy.ops.import_scene.fbx(filepath=source, use_anim=False)
rig = max((x for x in bpy.context.scene.objects if x.type == "ARMATURE"),
          key=lambda x: len(x.data.bones))
basis = Matrix(((1, 0, 0, 0), (0, 0, 1, 0), (0, -1, 0, 0), (0, 0, 0, 1)))
joints = []
for bone in rig.data.bones:
    if source == "rigify" and not bone.name.startswith("DEF-"):
        continue
    parent = bone.parent
    while parent and source == "rigify" and not parent.name.startswith("DEF-"):
        parent = parent.parent
    def world(b):
        return basis @ rig.matrix_world @ b.matrix_local
    mat = world(bone)
    if parent:
        mat = world(parent).inverted() @ mat
    pos, q, scale = mat.decompose()
    joints.append(dict(name=bone.name, parent=parent.name if parent else None,
                       position=list(pos), rotation=[q.x, q.y, q.z, q.w], scale=list(scale)))
Path(output).write_text(json.dumps(joints))
