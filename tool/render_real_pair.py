"""Render source/target stick-figure review movies from 037-real.json.

Usage: python3 tool/render_real_pair.py REPORT.json CLIP OUTDIR

The report is produced by tool/real_pair_probe.dart from operator-supplied
local takes. Frames are drawn with the Python standard library and encoded by
FFmpeg: 1x at 30 fps and quarter speed by repeating each frame four times.
Only small review videos/sheets belong under docs/verification/artifacts.
"""
import json
import math
import os
import subprocess
import sys
import tempfile

W, H = 960, 540
TOP_H = 360
PANEL_W = W // 2
BG = (15, 17, 21)
PANEL = (23, 27, 33)
GRID = (38, 44, 53)
WHITE = (238, 240, 244)
SOURCE = (112, 176, 255)
TARGET = (255, 166, 72)
LEFT = (68, 214, 232)
RIGHT = (240, 105, 196)
HAND = (245, 218, 92)
SS = 2  # supersampling factor


def frame_buffer():
    return bytearray(bytes(BG) * (W * SS) * (H * SS))


def put(buf, x, y, color):
    if 0 <= x < W * SS and 0 <= y < H * SS:
        i = (y * W * SS + x) * 3
        buf[i:i + 3] = bytes(color)


def rect(buf, x0, y0, x1, y1, color):
    for y in range(max(0, y0), min(H * SS, y1)):
        i = (y * W * SS + x0) * 3
        buf[i:i + 3 * (x1 - x0)] = bytes(color) * (x1 - x0)


def line(buf, x0, y0, x1, y1, color, thick=1):
    dx, dy = abs(x1 - x0), abs(y1 - y0)
    sx = 1 if x0 < x1 else -1
    sy = 1 if y0 < y1 else -1
    err = dx - dy
    while True:
        for oy in range(-thick + 1, thick):
            for ox in range(-thick + 1, thick):
                if ox * ox + oy * oy < thick * thick:
                    put(buf, x0 + ox, y0 + oy, color)
        if x0 == x1 and y0 == y1:
            break
        e2 = 2 * err
        if e2 > -dy:
            err -= dy
            x0 += sx
        if e2 < dx:
            err += dx
            y0 += sy


def circle(buf, cx, cy, r, color, fill=False, thick=1):
    r2 = r * r
    inner = (r - thick) ** 2
    for y in range(cy - r - 1, cy + r + 2):
        for x in range(cx - r - 1, cx + r + 2):
            d = (x - cx) ** 2 + (y - cy) ** 2
            if d <= r2 and (fill or d >= inner):
                put(buf, x, y, color)


def joints_and_edges(j, roles):
    spines = sorted(r for r in roles if r.startswith("spine"))
    spine_last = spines[-1] if spines else "hips"
    edges = []
    chain = ["hips"] + spines
    if "neck" in roles:
        chain.append("neck")
    if "neck1" in roles:
        chain.append("neck1")
    if "head" in roles:
        chain.append("head")
    edges.extend(zip(chain, chain[1:]))
    for side in ("left", "right"):
        limb = [f"{side}Shoulder", f"{side}UpperArm", f"{side}LowerArm", f"{side}Hand"]
        edges.append((spine_last, limb[0]))
        edges.extend(zip(limb, limb[1:]))
        leg = [f"{side}UpperLeg", f"{side}LowerLeg", f"{side}Foot", f"{side}Toes"]
        edges.append(("hips", leg[0]))
        edges.extend(zip(leg, leg[1:]))
    return [(a, b) for a, b in edges if a in j and b in j]


class Projector:
    def __init__(self, pts, box):
        self.x0, self.y0, self.x1, self.y1 = box
        us = [p[2] + 0.45 * p[0] for p in pts]
        vs = [p[1] + 0.20 * p[0] for p in pts]
        self.umin, self.umax = min(us), max(us)
        self.vmin, self.vmax = min(vs), max(vs)
        pad_u = max(0.12, (self.umax - self.umin) * 0.08)
        pad_v = max(0.12, (self.vmax - self.vmin) * 0.08)
        self.umin -= pad_u
        self.umax += pad_u
        self.vmin -= pad_v
        self.vmax += pad_v
        span_u = max(self.umax - self.umin, 1e-6)
        span_v = max(self.vmax - self.vmin, 1e-6)
        self.scale = min((self.x1 - self.x0) / span_u, (self.y1 - self.y0) / span_v)

    def project(self, p):
        u = p[2] + 0.45 * p[0]
        v = p[1] + 0.20 * p[0]
        cu = (self.umin + self.umax) / 2
        cv = (self.vmin + self.vmax) / 2
        sx = (self.x0 + self.x1) / 2 + (u - cu) * self.scale
        sy = (self.y0 + self.y1) / 2 - (v - cv) * self.scale
        return int(round(sx * SS)), int(round(sy * SS))

    def rebox(self, box):
        other = Projector.__new__(Projector)
        other.x0, other.y0, other.x1, other.y1 = box
        other.umin, other.umax = self.umin, self.umax
        other.vmin, other.vmax = self.vmin, self.vmax
        other.scale = self.scale
        return other


def draw_panel(buf, telemetry, side_key, color, box, clip_time, projector):
    x0, y0, x1, y1 = [v * SS for v in box]
    line(buf, x0, y0, x1, y0, color, 2)
    line(buf, x0, y1, x1, y1, color, 2)
    line(buf, x0, y0, x0, y1, color, 2)
    line(buf, x1, y0, x1, y1, color, 2)
    # Ground line at y=0 across the observed forward range.
    zs = [p[2] for t in telemetry for p in t[side_key].values()]
    xs = [p[0] for t in telemetry for p in t[side_key].values()]
    a = projector.project([xs[0] if xs else 0, 0, min(zs)])
    b = projector.project([xs[0] if xs else 0, 0, max(zs)])
    line(buf, a[0], a[1], b[0], b[1], GRID, 2)
    # Foot trails: one trace per side.
    for leg, col in (("left", LEFT), ("right", RIGHT)):
        trail = [projector.project(t[side_key][f"{leg}Foot"]) for t in telemetry]
        for p, q in zip(trail, trail[1:]):
            line(buf, p[0], p[1], q[0], q[1], tuple(int(c * .36) for c in col), 2)
    # Current stick figure.
    current = min(telemetry, key=lambda t: abs(t["tS"] - clip_time))
    j = current[side_key]
    roles = set(j.keys())
    for a_name, b_name in joints_and_edges(j, roles):
        p = projector.project(j[a_name])
        q = projector.project(j[b_name])
        line(buf, p[0], p[1], q[0], q[1], color, 3)
    for name, p in j.items():
        sx, sy = projector.project(p)
        col = color
        if name == "leftFoot" or name == "leftToes":
            col = LEFT
        elif name == "rightFoot" or name == "rightToes":
            col = RIGHT
        elif name == "leftHand":
            col = LEFT
        elif name == "rightHand":
            col = RIGHT
        circle(buf, sx, sy, 5 * SS, col, fill=True)


def draw_curve_panel(buf, telemetry, x0, y0, x1, y1, side):
    x0, y0, x1, y1 = [v * SS for v in (x0, y0, x1, y1)]
    line(buf, x0, y0, x1, y0, GRID, 2)
    line(buf, x0, y1, x1, y1, GRID, 2)
    line(buf, x0, y0, x0, y1, GRID, 2)
    line(buf, x1, y0, x1, y1, GRID, 2)
    values = []
    for t in telemetry:
        values.append(t[f"{side}WristRollSourceDeg"])
        values.append(t[f"{side}WristRollTargetDeg"])
    bound = max(15.0, max(abs(v) for v in values) * 1.15)
    mid = (y0 + y1) // 2
    line(buf, x0 + 2, mid, x1 - 2, mid, GRID, 2)
    tmax = max(t["tS"] for t in telemetry) or 1e-6
    color = LEFT if side == "left" else RIGHT
    def point(t, v):
        sx = x0 + 4 + (x1 - x0 - 8) * t / tmax
        sy = mid - (v / bound) * (y1 - y0) * 0.45
        return int(round(sx)), int(round(sy))
    for key, col, thick in (
        (f"{side}WristRollSourceDeg", tuple(int(c * 0.55) for c in color), 4),
        (f"{side}WristRollTargetDeg", color, 2),
    ):
        pts = [point(t["tS"], t[key]) for t in telemetry]
        for p, q in zip(pts, pts[1:]):
            line(buf, p[0], p[1], q[0], q[1], col, thick)


def draw_contacts(buf, contacts, duration, x0, y0, x1, y1):
    x0, y0, x1, y1 = [v * SS for v in (x0, y0, x1, y1)]
    line(buf, x0, y0, x0, y1, GRID, 2)
    line(buf, x0, y1, x1, y1, GRID, 2)
    duration = duration or 1.0
    rows = {"leftFoot": 0, "rightFoot": 1, "leftHand": 2, "rightHand": 3}
    for c in contacts:
        kind = c["kind"]
        row = next((v for k, v in rows.items() if kind.startswith(k)), 0)
        col = LEFT if kind.startswith("left") else RIGHT if kind.startswith("right") else HAND
        a = x0 + 2 + (x1 - x0 - 4) * c["startS"] / duration
        b = x0 + 2 + (x1 - x0 - 4) * c["endS"] / duration
        pitch = (y1 - y0) // len(rows)
        ry = y0 + SS + row * pitch
        rect(buf, int(a), ry, int(b), ry + pitch - SS, col)


REQUIRED_BONES = (
    "hips",
    "leftUpperLeg", "leftLowerLeg", "leftFoot",
    "rightUpperLeg", "rightLowerLeg", "rightFoot",
    "leftUpperArm", "leftLowerArm", "leftHand",
    "rightUpperArm", "rightLowerArm", "rightHand",
)


def _finite_number(value, label):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        raise ValueError(f"{label} must be a finite number")
    return float(value)


def _validate_clip(report, clip_name):
    if not clip_name or any(c in clip_name for c in "/\\:"):
        raise ValueError("CLIP must be a file name, not a path")
    if not isinstance(report, dict) or not isinstance(report.get("clips"), list):
        raise ValueError("Report must be a JSON object with a 'clips' list.")
    clips = report["clips"]
    available = [
        clip.get("clip") for clip in clips
        if isinstance(clip, dict) and isinstance(clip.get("clip"), str)
    ]
    clip = next(
        (clip for clip in clips if isinstance(clip, dict) and clip.get("clip") == clip_name),
        None,
    )
    if clip is None:
        names = ", ".join(available) if available else "(none)"
        raise ValueError(
            f'Clip "{clip_name}" was not found in the report. '
            f"Available clips: {names}."
        )
    telemetry = clip.get("telemetry30Hz")
    if not isinstance(telemetry, list) or not telemetry:
        raise ValueError(
            f'Clip "{clip_name}" has no telemetry30Hz samples. Re-run '
            "tool/real_pair_probe.dart before rendering."
        )
    for index, sample in enumerate(telemetry):
        if not isinstance(sample, dict):
            raise ValueError(
                f'Clip "{clip_name}" telemetry30Hz sample {index} must be an object.'
            )
        _finite_number(sample.get("tS"), f'Clip "{clip_name}" sample {index} tS')
        for side in ("left", "right"):
            for key in (f"{side}WristRollSourceDeg", f"{side}WristRollTargetDeg"):
                _finite_number(
                    sample.get(key),
                    f'Clip "{clip_name}" sample {index} {key}',
                )
        for key in ("sourceJoints", "targetJoints"):
            joints = sample.get(key)
            if not isinstance(joints, dict) or not joints:
                raise ValueError(
                    f'Clip "{clip_name}" telemetry30Hz sample {index} "{key}" is '
                    "missing or empty. Re-run tool/real_pair_probe.dart and check "
                    "its required role diagnostics."
                )
            missing = [role for role in REQUIRED_BONES if role not in joints]
            if missing:
                bones = ", ".join(sorted(str(role) for role in joints))
                raise ValueError(
                    f'Clip "{clip_name}" telemetry30Hz sample {index} "{key}" is '
                    f"missing required bone role(s): {', '.join(missing)}. "
                    f"Available bones: {bones}. Required roles: "
                    f"{', '.join(REQUIRED_BONES)}. Re-run tool/real_pair_probe.dart "
                    "with role mappings for every required humanoid bone."
                )
            for role, position in joints.items():
                if (
                    not isinstance(position, (list, tuple))
                    or len(position) != 3
                    or any(
                        isinstance(v, bool)
                        or not isinstance(v, (int, float))
                        or not math.isfinite(v)
                        for v in position
                    )
                ):
                    raise ValueError(
                        f'Clip "{clip_name}" telemetry30Hz sample {index} '
                        f'"{key}.{role}" must be three finite numbers.'
                    )
    for key in ("contacts", "handContacts"):
        entries = clip.get(key, [])
        if not isinstance(entries, list):
            raise ValueError(f'Clip "{clip_name}" "{key}" must be a list.')
        for index, entry in enumerate(entries):
            if not isinstance(entry, dict) or not isinstance(entry.get("kind"), str):
                raise ValueError(
                    f'Clip "{clip_name}" {key}[{index}] must have a string "kind".'
                )
            start = _finite_number(
                entry.get("startS"), f'Clip "{clip_name}" {key}[{index}].startS'
            )
            end = _finite_number(
                entry.get("endS"), f'Clip "{clip_name}" {key}[{index}].endS'
            )
            if end < start:
                raise ValueError(
                    f'Clip "{clip_name}" {key}[{index}] endS is before startS.'
                )
            anchor = entry.get("anchor")
            if (
                not isinstance(anchor, (list, tuple))
                or len(anchor) != 3
                or any(
                    isinstance(v, bool)
                    or not isinstance(v, (int, float))
                    or not math.isfinite(v)
                    for v in anchor
                )
            ):
                raise ValueError(
                    f'Clip "{clip_name}" {key}[{index}].anchor must be three '
                    "finite numbers."
                )
    return clip


def render_clip(report, clip_name, outdir):
    clip = _validate_clip(report, clip_name)
    if os.path.exists(outdir) and not os.path.isdir(outdir):
        raise ValueError(f'OUTDIR "{outdir}" exists and is not a directory.')
    created = not os.path.exists(outdir)
    os.makedirs(outdir, exist_ok=True)
    try:
        with tempfile.TemporaryDirectory(dir=os.path.abspath(outdir)) as frames:
            return _render(clip, clip_name, outdir, frames)
    except BaseException:
        if created:
            try:
                os.rmdir(outdir)
            except OSError:
                pass
        raise


def _render(clip, clip_name, outdir, frames):
    telemetry = clip["telemetry30Hz"]
    contacts = clip.get("contacts", []) + clip.get("handContacts", [])
    anchors = contacts
    pts = []
    for t in telemetry:
        pts.extend(t["sourceJoints"].values())
        pts.extend(t["targetJoints"].values())
    for c in anchors:
        pts.append(c["anchor"])
    # Extend the shared bounds to the ground under every point.
    pts.extend([[p[0], 0.0, p[2]] for p in list(pts)])
    source_box = (12, 10, PANEL_W - 6, TOP_H - 8)
    target_box = (PANEL_W + 6, 10, W - 12, TOP_H - 8)
    source_proj = Projector(pts, source_box)
    target_proj = source_proj.rebox(target_box)
    for n, sample in enumerate(telemetry):
        buf = frame_buffer()
        # Panels share the same projector bounds so target leg scale is visible.
        draw_panel(buf, telemetry, "sourceJoints", SOURCE, source_box, sample["tS"], source_proj)
        draw_panel(buf, telemetry, "targetJoints", TARGET, target_box, sample["tS"], target_proj)
        # Contact anchors on both panels.
        for proj in (source_proj, target_proj):
            for c in contacts:
                sx, sy = proj.project(c["anchor"])
                col = LEFT if c["kind"].startswith("leftFoot") else RIGHT if c["kind"].startswith("rightFoot") else HAND
                active = c["startS"] <= sample["tS"] <= c["endS"]
                circle(buf, sx, sy, (8 if active else 4) * SS, col, fill=False, thick=2 * SS)
        draw_curve_panel(buf, telemetry, 8, 368, PANEL_W - 8, 512, "left")
        draw_curve_panel(buf, telemetry, PANEL_W + 8, 368, W - 8, 512, "right")
        dur = max(t["tS"] for t in telemetry) or 1.0
        px = int((W - 16) * sample["tS"] / dur) + 8
        line(buf, px * SS, 364 * SS, px * SS, 514 * SS, WHITE, 1)
        draw_contacts(buf, contacts, dur, 8, 516, W - 8, 534)
        path = os.path.join(frames, f"frame-{n:04d}.ppm")
        with open(path, "wb") as f:
            f.write(f"P6\n{W} {H}\n255\n".encode())
            # Box-filter supersampled RGB down to output resolution.
            raw = bytes(buf)
            stride = W * SS * 3
            out = bytearray(W * H * 3)
            for y in range(H):
                rows = [raw[(y * SS + dy) * stride:(y * SS + dy + 1) * stride] for dy in range(SS)]
                for x in range(W):
                    rs = gs = bs = 0
                    for row in rows:
                        for dx in range(SS):
                            i = (x * SS + dx) * 3
                            rs += row[i]
                            gs += row[i + 1]
                            bs += row[i + 2]
                    npx = SS * SS
                    o = (y * W + x) * 3
                    out[o] = rs // npx
                    out[o + 1] = gs // npx
                    out[o + 2] = bs // npx
            f.write(out)
    ffmpeg = os.environ.get("FFMPEG", "ffmpeg")
    stem = os.path.join(frames, clip_name.replace(" ", "-").replace(".fbx", ""))
    one = stem + "-1x.mp4"
    quarter = stem + "-quarter.mp4"
    subprocess.run([ffmpeg, "-y", "-loglevel", "error", "-framerate", "30", "-i",
                    os.path.join(frames, "frame-%04d.ppm"), "-c:v", "libx264",
                    "-pix_fmt", "yuv420p", "-crf", "20", "-movflags", "+faststart", one],
                   check=True)
    subprocess.run([ffmpeg, "-y", "-loglevel", "error", "-i", one, "-vf",
                    "setpts=4*PTS,fps=30", "-c:v", "libx264", "-pix_fmt", "yuv420p",
                    "-crf", "20", "-movflags", "+faststart", quarter], check=True)
    # Four-frame overview sheet from evenly spaced 1x samples.
    chosen = [round(i * (len(telemetry) - 1) / 3) for i in range(4)]
    select = "+".join(f"eq(n\\,{i})" for i in chosen)
    sheet = stem + "-sheet.png"
    subprocess.run([ffmpeg, "-y", "-loglevel", "error", "-i", one, "-vf",
                    f"select='{select}',scale=480:270,tile=2x2", "-frames:v", "1", sheet],
                   check=True)
    # Replace the output entries only after encoding succeeds. This also
    # avoids following a pre-existing symlink when FFmpeg opens its output.
    def publish(path):
        destination = os.path.join(outdir, os.path.basename(path))
        os.replace(path, destination)
        return destination

    return {"clip": clip_name, "frames": len(telemetry), "durationS": telemetry[-1]["tS"],
            "oneX": publish(one), "quarter": publish(quarter),
            "sheet": publish(sheet), "sheetFrames": chosen}


def main():
    if len(sys.argv) != 4:
        print(__doc__.strip(), file=sys.stderr)
        raise SystemExit(64)
    report_path, clip, outdir = sys.argv[1:]
    try:
        with open(report_path, encoding="utf-8") as handle:
            report = json.load(handle)
        result = render_clip(report, clip, outdir)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"render_real_pair: {error}", file=sys.stderr)
        raise SystemExit(2)
    print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    main()
