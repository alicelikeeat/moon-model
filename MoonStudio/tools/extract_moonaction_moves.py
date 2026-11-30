#!/usr/bin/env python3
"""从 Moon Action 源码提取全部招式，生成 Moon Studio 的模板包（moonaction.moves v1）。

用法: python3 tools/extract_moonaction_moves.py /path/to/moon-action > MoonStudio/Resources/MoonActionPresets.moonmoves

解析 `static let NAME = Clip(name: ..., keys: [Key(...), ...], impact: ..., ...)`，
关节姿态来自 P/R/D/... 辅助函数里的 (.joint, x, y, z) 元组或命名姿态（FighterModel.stancePose 等）。
带参数的招式函数（如 sidestep(dir)）不提取。
"""
import json
import math
import re
import sys
from pathlib import Path

JOINTS = ["spine", "head", "shoulderL", "elbowL", "shoulderR", "elbowR", "hipL", "kneeL", "hipR", "kneeR"]
EASES = ["linear", "inOut", "out", "inQuad", "snap"]


def matching(s, i, open_ch="(", close_ch=")"):
    """返回与 s[i]（open_ch）匹配的 close 下标。"""
    depth = 0
    pairs = {"(": ")", "[": "]"}
    stack = []
    for j in range(i, len(s)):
        c = s[j]
        if c in "([":
            stack.append(pairs[c])
        elif c in ")]":
            if not stack or stack.pop() != c:
                raise ValueError("unbalanced")
            if not stack:
                return j
    raise ValueError("no match")


def split_top(s, sep=","):
    out, depth, cur = [], 0, ""
    for c in s:
        if c in "([":
            depth += 1
        elif c in ")]":
            depth -= 1
        if c == sep and depth == 0:
            out.append(cur)
            cur = ""
        else:
            cur += c
    if cur.strip():
        out.append(cur)
    return [x.strip() for x in out]


def num(expr):
    e = expr.strip().replace("Float.pi", "PI").replace("Double.pi", "PI")
    e = re.sub(r"(?<![\w.])\.pi\b", "PI", e)
    e = e.replace("Float(", "(").replace("Double(", "(")
    if not re.fullmatch(r"[\d\s.+\-*/()PIe]+", e):
        raise ValueError(f"not numeric: {expr}")
    return float(eval(e, {"__builtins__": {}}, {"PI": math.pi}))


def vec(expr):
    m = re.fullmatch(r"\s*SIMD3(?:<Float>)?\((.*)\)\s*", expr, re.S)
    if not m:
        if expr.strip() in (".zero", "SIMD3<Float>.zero"):
            return [0.0, 0.0, 0.0]
        raise ValueError(f"not a vector: {expr}")
    parts = split_top(m.group(1))
    if len(parts) == 1:
        v = num(parts[0])
        return [v, v, v]
    return [num(p) for p in parts]


def parse_pose_literal(body):
    """[.spine: SIMD3(..), ...] 字典字面量。"""
    pose = {}
    inner = body.strip()[1:-1]
    if inner.strip() == ":":
        return pose
    for item in split_top(inner):
        if not item:
            continue
        k, v = item.split(":", 1)
        pose[k.strip().lstrip(".")] = vec(v)
    return pose


def parse_tuples(body):
    pose = {}
    inner = body.strip()[1:-1]
    for t in split_top(inner):
        t = t.strip()
        if not t:
            continue
        parts = split_top(t[1:-1])
        j = parts[0].strip().lstrip(".")
        pose[j] = [num(p) for p in parts[1:4]]
    return pose


def load_named_poses(src):
    poses = {}
    for m in re.finditer(r"static let (\w+): Pose = \[", src):
        start = m.end() - 1
        end = matching(src, start)
        try:
            poses[m.group(1)] = parse_pose_literal(src[start:end + 1])
        except ValueError:
            pass
    return poses


def parse_pose(expr, named):
    e = expr.strip()
    if e in ("[:]", "Pose()"):
        return {}
    m = re.fullmatch(r"(?:\w+\.)?(\w+)", e)
    if m and m.group(1) in named:
        return dict(named[m.group(1)])
    m = re.fullmatch(r"\w+\((\[.*\])\)", e, re.S)
    if m:
        return parse_tuples(m.group(1))
    if e.startswith("["):
        return parse_pose_literal(e)
    raise ValueError(f"pose: {expr[:60]}")


def parse_key(args, named):
    parts = split_top(args)
    key = {"t": num(parts[0]), "ease": "out", "pose": {}}
    rest = parts[1:]
    if rest and not re.match(r"^\w+\s*:", rest[0]):
        key["pose"] = parse_pose(rest[0], named)
        rest = rest[1:]
    for p in rest:
        name, val = p.split(":", 1)
        name = name.strip()
        if name in ("body", "rot"):
            key[name] = vec(val)
        elif name == "ease":
            key["ease"] = val.strip().lstrip(".")
    return key


def parse_clip(args, named):
    parts = split_top(args)
    clip = {"impact": 0.0, "blendOut": 0.16, "hold": False, "loop": False}
    for p in parts:
        name, val = p.split(":", 1)
        name, val = name.strip(), val.strip()
        if name == "name":
            clip["name"] = json.loads(val)
        elif name == "keys":
            keys = []
            inner = val[1:-1]
            i = 0
            while True:
                k = inner.find("Key(", i)
                if k < 0:
                    break
                end = matching(inner, k + 3)
                keys.append(parse_key(inner[k + 4:end], named))
                i = end + 1
            clip["keys"] = keys
        elif name in ("impact", "blendOut"):
            clip[name] = num(val)
        elif name in ("hold", "loop"):
            clip[name] = val == "true"
    return clip


def hit_reacts(moves_src):
    react = {}
    m = re.search(r"static func of\(_ clip: Clip\) -> HitReact \{(.*?)default:", moves_src, re.S)
    for case in re.finditer(r"case ([^:]+): return \.(\w+)", m.group(1)):
        for n in re.findall(r'"(\w+)"', case.group(1)):
            react[n] = case.group(2)
    return react


def style_lists(sig_src):
    strikes, finishers, shots = set(), set(), set()
    for prop, target in (("strikes", strikes), ("finishers", finishers), ("shots", shots)):
        m = re.search(rf"var {prop}: \[Clip\] \{{(.*?)\n    \}}", sig_src, re.S)
        target.update(re.findall(r"Moves\.(\w+)", m.group(1)))
    return strikes, finishers, shots


def main(root):
    render = Path(root) / "MoonAction" / "Render"
    all_src = "\n".join(p.read_text() for p in sorted(render.glob("*.swift")))
    named = load_named_poses(all_src)
    reacts = hit_reacts((render / "Moves.swift").read_text())
    strikes, finishers, shots = style_lists((render / "Signature.swift").read_text())
    idle_names = set(re.findall(r"static let (\w+) = Clip\(", (render / "IdleMoves.swift").read_text()))
    victory_names = set(re.findall(r"static let (\w+) = Clip\(", (render / "VictoryMoves.swift").read_text()))

    moves, skipped = [], []
    for m in re.finditer(r"static let (\w+) = Clip\(", all_src):
        var = m.group(1)
        start = m.end() - 1
        try:
            end = matching(all_src, start)
            clip = parse_clip(all_src[start + 1:end], named)
        except (ValueError, KeyError) as e:
            skipped.append(f"{var}: {e}")
            continue
        if not clip.get("keys"):
            skipped.append(f"{var}: no keys")
            continue
        if var in finishers:
            cat = "finisher"
        elif var in strikes:
            cat = "strike"
        elif var in shots:
            cat = "shot"
        elif var in idle_names:
            cat = "idle"
        elif var in victory_names:
            cat = "victory"
        else:
            cat = "other"
        move = {
            "format": "moonaction.move", "version": 1,
            "id": var, "name": clip.get("name", var), "category": cat,
            "impact": round(clip["impact"], 4), "blendOut": round(clip["blendOut"], 4),
            "hold": clip["hold"], "loop": clip["loop"],
            "keys": [],
        }
        if cat in ("strike", "finisher"):
            move["hitReact"] = reacts.get(clip.get("name", var), "head")
        for k in clip["keys"]:
            key = {"t": round(k["t"], 4), "ease": k["ease"] if k["ease"] in EASES else "out",
                   "pose": {j: [round(x, 4) for x in v] for j, v in k["pose"].items() if j in JOINTS}}
            for f in ("body", "rot"):
                if f in k:
                    key[f] = [round(x, 4) for x in k[f]]
            move["keys"].append(key)
        moves.append(move)

    pack = {
        "format": "moonaction.moves", "version": 1,
        "name": "Moon Action 内置招式",
        "source": "moon-action MoonAction/Render",
        "stances": {"default": {j: [round(x, 4) for x in v] for j, v in named["stancePose"].items()},
                    "dancer": {j: [round(x, 4) for x in v] for j, v in named["dancerStance"].items()}},
        "moves": sorted(moves, key=lambda m: (["strike", "finisher", "shot", "idle", "victory", "other"].index(m["category"]), m["id"])),
    }
    json.dump(pack, sys.stdout, ensure_ascii=False, indent=1)
    sys.stdout.write("\n")
    print(f"extracted {len(moves)} moves; skipped {len(skipped)}: {skipped}", file=sys.stderr)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "../moon-action")
