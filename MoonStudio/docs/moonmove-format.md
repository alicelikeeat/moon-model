# Moon Action 招式格式 v1 / Move format v1

Moon Studio 导出、Moon Action 导入的打击动作文件。两个 App 用同一份定义。
Strike moves exported by Moon Studio and imported by Moon Action. Both apps share this definition.

- 单个招式 / single move: `*.moonmove`（JSON，`"format": "moonaction.move"`）
- 招式包 / move pack: `*.moonmoves`（JSON，`"format": "moonaction.moves"`）
- 编码 UTF-8；时间单位秒，角度单位弧度，位移单位米（骨骼空间，角色缩放前）。
  UTF-8; seconds, radians, metres in skeleton space (before the fighter is scaled).

## 骨骼 / Rig

Moon Action 用 10 个关节驱动所有角色（程序化角色和导入的 Mixamo / AccuRIG / VRM / Blender 骨骼都映射到这 10 个关节）。
Every fighter is driven through 10 joints; imported rigs are retargeted onto them.

| 关节 joint | 父节点 parent | 位置 offset (m) |
| --- | --- | --- |
| `spine` | hips (0, 0.95, 0) | (0, 0.07, 0) |
| `head` | spine | (0, 0.74, 0.01) |
| `shoulderL` / `shoulderR` | spine | (±0.27, 0.47, 0) |
| `elbowL` / `elbowR` | shoulder | (0, −0.30, 0) |
| `hipL` / `hipR` | hips | (±0.10, −0.05, 0) |
| `kneeL` / `kneeR` | hip | (0, −0.44, 0) |

角色面朝 +Z，左侧为 +X。关节值是 SceneKit `simdEulerAngles`（x 俯仰、y 偏航、z 翻滚）。
Fighters face +Z, left is +X. Joint values are SceneKit `simdEulerAngles`.

约定 / conventions（与 `Moves.swift` 相同）:
- shoulder x < 0 向前抬臂；elbow x < 0 弯曲（范围 −2.6…0）
- hip x < 0 向前抬腿；knee x > 0 弯曲（范围 0…2.6）
- spine x > 0 前倾，y > 0 右肩向前转
- 左侧肢体 +z 外展，右侧 −z 外展
- `body`：身体相对站立悬浮位置的位移，x 右、y 上、z 前
- `rot`：身体整体旋转（前倾 / 转身 / 空翻），可超过 2π，结束后自动归整

## 单个招式 / Move

```json
{
  "format": "moonaction.move",
  "version": 1,
  "id": "thunderElbow",
  "name": "雷霆肘击",
  "category": "strike",
  "impact": 0.14,
  "blendOut": 0.18,
  "hold": false,
  "loop": false,
  "hitReact": "spin",
  "hitStop": 0.08,
  "shake": 0.05,
  "keys": [
    { "t": 0.06, "ease": "out",  "pose": { "spine": [0.1, 0.5, 0], "elbowL": [-2.3, 0, 0] }, "rot": [0, 0.6, 0] },
    { "t": 0.14, "ease": "snap", "pose": { "spine": [0.2, -0.6, 0] }, "body": [0, -0.04, 0.14], "rot": [0, 6.03, 0] },
    { "t": 0.22, "ease": "out",  "pose": { "spine": [0.2, -0.55, 0] } }
  ]
}
```

| 字段 field | 必填 | 说明 |
| --- | --- | --- |
| `id` | ✅ | 字母、数字、`_`、`-`，1–48 字符；同 id 后导入的覆盖先导入的 |
| `name` | ✅ | 显示名 |
| `category` | ✅ | `strike` 打击 · `finisher` 终结 · `shot` 射击 · `idle` 待机 · `victory` 胜利 · `other` |
| `keys` | ✅ | 1–64 个关键帧，`t` 严格递增且 > 0 |
| `keys[].pose` | | 只写有变化的关节；没写的关节沿用上一帧 |
| `keys[].ease` | | 到达该帧的缓动：`linear` `inOut` `out`（默认）`inQuad` `snap`（打击：瞬间爆发、长收势） |
| `keys[].body` / `rot` | | 没写则沿用上一帧（第一帧默认 0） |
| `impact` | | 命中帧时间，必须等于某个关键帧的 `t`（打击 / 终结必填）。Moon Action 在这一帧触发火花、顿帧、震屏 |
| `blendOut` | | 收招回到架势的时间，默认 0.16 |
| `hold` / `loop` | | 停在最后一帧 / 循环 |
| `hitReact` | | 受击反应：`head` `gut` `spin` `trip` `slam` `launch` `blast`；不写按 `head` |
| `hitStop` | | 顿帧秒数覆盖（0–0.3），不写由游戏按轻重决定 |
| `shake` | | 震屏强度覆盖（0–0.3） |

播放时 Moon Action 会自动加「打击感」（与内置招式一致）：命中前的关键帧蓄力幅度 ×1.3，命中帧过冲 ×1.18 并前冲 0.07 m，再回落到作者设定的姿势，收招时间 +0.04 s。
At play time Moon Action adds the same juice as built-in moves: wind-up ×1.3 before impact, ×1.18 overshoot and a 0.07 m lunge on impact, then settle; blendOut +0.04 s.

## 招式包 / Pack

```json
{
  "format": "moonaction.moves",
  "version": 1,
  "name": "凯的新连段",
  "moves": [ { "format": "moonaction.move", "version": 1, "id": "...", "...": "..." } ],
  "assign": [
    { "fighters": ["kai"], "strikes": ["thunderElbow", "risingKnee"], "finishers": ["meteorDrop"] },
    { "fighters": ["*"], "strikes": ["quickJab2"] }
  ]
}
```

`assign` 决定战斗中谁用这些招式：`fighters` 为角色 id 列表，`"*"` 表示所有角色。
打击卡每一击按顺序先用分配的打击招式，再用角色原有招式补齐；终结技从分配的终结招式里选。
没有 `assign` 的招式只出现在「模型鉴赏 › 自定义」里预览，可在那里打开「用于战斗」（对所有角色生效）。
`assign` controls who uses the moves in battle (`"*"` = everyone). Assigned strikes come first in each strike card,
then the fighter's own moves fill the rest; finishers are picked from the assigned finishers.
Unassigned moves appear under Viewer › Custom, where "Use in battle" turns them on for everyone.

## 导入 / Import

- Moon Action：在「文件」App 里点 `.moonmove` / `.moonmoves` 选择「Moon Action」，或从 Moon Studio 直接分享。
  文件保存在 `Documents/Moves/`。
- 无效文件（缺字段、时间不递增、未知关节、数值越界）会被拒绝并说明原因，不会影响已有招式。
