"""Convert an Unreal Engine reference-pose bone dump to profile-probe rows.

Usage: python3 tool/ue4_profile_input.py BONES.json ROWS.json

The input is a private local dump produced through UnrealEditor-Cmd and its
PythonScriptPlugin:
  okay = unreal.load_object(..., '..._Skeleton...')
  pose = okay.get_reference_pose()
  for name in pose.get_bone_names():
      pose.get_ref_bone_pose(name)  # parent-relative translation/rotation/scale

Reference-pose positions accumulated from the dumped parent-relative transforms
place the left side on +X, the toes toward +Y and up on +Z, in centimetres. B
maps those source axes to the package runtime basis (+X right, +Y up, -Z
forward): left (+X) -> -X, forward (+Y) -> -Z, up (+Z) -> +Y. Its determinant is
-1 because the engine axis convention is left-handed. Conjugate each
parent-relative transform by B. The dumped asset and output rows remain under
ignored build/.
"""
import json
import math
import sys

B = [[-1.0, 0.0, 0.0], [0.0, 0.0, 1.0], [0.0, -1.0, 0.0]]
BT = [[B[j][i] for j in range(3)] for i in range(3)]


def matmul(a, b):
    return [[sum(a[i][k] * b[k][j] for k in range(3)) for j in range(3)] for i in range(3)]


def matvec(a, v):
    return [sum(a[i][k] * v[k] for k in range(3)) for i in range(3)]


def quat_matrix(q):
    x, y, z, w = q
    return [
        [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
        [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
        [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
    ]


def matrix_quat(m):
    tr = m[0][0] + m[1][1] + m[2][2]
    if tr > 0:
        s = math.sqrt(tr + 1.0) * 2
        w = 0.25 * s
        x = (m[2][1] - m[1][2]) / s
        y = (m[0][2] - m[2][0]) / s
        z = (m[1][0] - m[0][1]) / s
    elif m[0][0] > m[1][1] and m[0][0] > m[2][2]:
        s = math.sqrt(1.0 + m[0][0] - m[1][1] - m[2][2]) * 2
        w = (m[2][1] - m[1][2]) / s
        x = 0.25 * s
        y = (m[0][1] + m[1][0]) / s
        z = (m[0][2] + m[2][0]) / s
    elif m[1][1] > m[2][2]:
        s = math.sqrt(1.0 + m[1][1] - m[0][0] - m[2][2]) * 2
        w = (m[0][2] - m[2][0]) / s
        x = (m[0][1] + m[1][0]) / s
        y = 0.25 * s
        z = (m[1][2] + m[2][1]) / s
    else:
        s = math.sqrt(1.0 + m[2][2] - m[0][0] - m[1][1]) * 2
        w = (m[1][0] - m[0][1]) / s
        x = (m[0][2] + m[2][0]) / s
        y = (m[1][2] + m[2][1]) / s
        z = 0.25 * s
    return [x, y, z, w]


def main():
    source, destination = sys.argv[1:3]
    data = json.load(open(source))
    if not data.get("skeletonLoaded") or not data.get("bones"):
        raise SystemExit("input must contain a loaded reference pose")
    rows = []
    for bone in data["bones"]:
        w = bone["world"]
        position = [v * 0.01 for v in matvec(B, w[:3])]
        rotation = matmul(matmul(B, quat_matrix(w[3:7])), BT)
        parent = bone["parent"]
        rows.append({
            "name": bone["name"],
            "parent": None if parent in (None, "None", -1) else parent,
            "position": position,
            "rotation": matrix_quat(rotation),
            "scale": [w[7], w[8], w[9]],
        })
    with open(destination, "w") as out:
        json.dump(rows, out)
    print(len(rows), "joints ->", destination)


if __name__ == "__main__":
    main()
