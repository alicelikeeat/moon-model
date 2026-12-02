# Moon Studio 更新记录 / Changelog

未签名 IPA（Release，arm64，iOS 26+）。安装前需要自行签名：AltStore / SideStore / Sideloadly（Apple ID）、TrollStore，或用自己的证书重签。
Unsigned IPA (Release, arm64, iOS 26+). Sign before installing: AltStore / SideStore / Sideloadly (Apple ID), TrollStore, or re-sign with your own certificate.

## 1.4.0

### 模型 × 招式：边看模型边做动作 / Moves on your own models
- 招式编辑器右上角「在模型上看」：从资料库选一个人形模型，招式实时套到模型骨骼上（Mixamo、Tripo 自动绑骨、AccuRIG、VRM、Blender 命名）
  "View on model" in the move editor: pick a humanoid model from your library and the move drives its skeleton live (Mixamo, Tripo auto-rig, AccuRIG, VRM, Blender naming)
- 四种显示：只看人偶 / 叠加（半透明人偶 + 模型，精确对关节）/ 并排（左人偶右模型）/ 只看模型（直接点模型的胳膊、腿选关节）
  Four views: mannequin only / overlay (ghost mannequin on the model) / side by side / model only (tap the model's limbs to pick joints)
- 拖时间轴、改关键帧、播放、慢放，模型同步；效果与 Moon Action 里给角色换上这个模型一致
  Scrubbing, editing, playback and slow motion all update the model; same retargeting as Moon Action
- 模型详情页新增「招式」：在这个模型上播放全部 83 个 Moon Action 招式和你自己的招式
  New Moves panel on every model: play all 83 Moon Action moves and your own moves on it
- 模型自带动画 → 招式：逐帧读取骨骼，换算成 10 个关节，自动找命中帧、精简关键帧，可选打击 / 终结技 / 待机 / 胜利
  Model animation → move: bones are sampled frame by frame, converted to the 10 joints, impact found and keys reduced; choose strike / finisher / idle / victory
- 没有骨骼的模型（例如 Tripo 直接生成的 GLB）会给出明确提示：先自动绑骨再导入
  Models without a skeleton (e.g. raw Tripo GLBs) get a clear message: rig them first
- 导入的模型按骨骼真实尺寸对齐人偶髋高，FBX 的 cm / m 单位差异自动处理
  Models are scaled to the mannequin's hip height from their posed skeleton; FBX cm/m mismatches handled

## 1.3.0

### 打击动作编辑器 / Strike move editor
- 新的「招式」页：为 Moon Action 设计打击动作，导出后直接导入游戏
  New Moves tab: design strike moves for Moon Action and import them straight into the game
- 模板：Moon Action 的全部 83 个内置招式（刺拳、回旋踢、上勾拳、飞踢……）可以复制后修改，或新建「蓄力 → 命中 → 收势」三拍
  Templates: all 83 built-in Moon Action moves, or a blank wind-up → impact → recover move
- 人偶与 Moon Action 骨架完全一致（10 个关节）；点关节球选中，单指拖动摆姿势，可锁定 X / Y / Z；身体位移、转身、空翻
  Mannequin matches Moon Action's 10-joint skeleton exactly; tap a joint, drag with one finger, optional axis lock; body lunge, turn and flip
- 时间轴：拖动关键帧、命中帧（红线）、缓动（含「爆发」打击曲线）、0.1×–1× 慢放、循环
  Timeline: drag keyframes, impact marker, easing (incl. the snap strike curve), 0.1×–1× slow motion, loop
- 预览与游戏一致：移植了 Moon Action 的动画器（同样的蓄力 ×1.3、命中过冲 ×1.18、收势），带靶子受击反应、顿帧和震屏
  Preview matches the game: Moon Action's animator ported (same ×1.3 wind-up, ×1.18 impact overshoot, settle), with a target dummy, hit-stop and shake
- 打击感参数：受击反应（头 / 腹 / 旋转 / 绊倒 / 砸地 / 击飞）、顿帧、震屏、收势时间
  Impact tuning: hit reaction, hit-stop, shake, recovery time
- 左右镜像、撤销 / 重做、格式检查（通过的文件 Moon Action 一定能导入）
  Mirror, undo / redo, format check (anything that passes imports into Moon Action)
- 导出 `.moonmove`（单个）或 `.moonmoves`（招式包，可指定哪些角色在战斗中使用）；格式见 docs/moonmove-format.md
  Export `.moonmove` or `.moonmoves` packs that assign moves to fighters; spec in docs/moonmove-format.md

### 看视频模仿动作 / Learn a move from a video
- 从相册或「文件」选一段视频，截取动作片段，在手机上逐帧识别 3D 人体姿态（Apple Vision，不上传、不联网）
  Pick a video from Photos or Files, trim the move, and detect the 3D body pose frame by frame on device (Apple Vision, nothing uploaded)
- 自动换算成 Moon Action 的 10 个关节：躯干前倾 / 侧弯 / 扭转、肩髋摆动与扭转、肘膝弯曲、转身和冲刺 / 跳起
  Converted to Moon Action's 10 joints: torso lean / bend / twist, shoulder and hip swing + twist, elbow and knee bend, turning, dashes and jumps
- 自动补帧、平滑，找出出拳 / 出腿最快、伸展最远的命中帧并猜测受击反应，精简成 3–10 个关键帧，直接在编辑器里微调
  Gaps filled and smoothed, impact found from the fastest, most extended hand or foot with a guessed hit reaction, reduced to 3–10 keyframes and opened in the editor
- 可选左右镜像、是否提取身体位移、精简程度；60 fps 慢动作、全身入镜、侧面 / 45° 角拍摄效果最好；需要 iOS 17 以上真机
  Options for mirroring, body movement and simplification; best with 60 fps, full body, side or 45° angle; needs a real iOS 17+ device

## 1.2.0

### 新功能 / What's new
- 手指编辑工具：视角 / 移动 / 旋转 / 缩放，单指拖动直接操作选中物体，可锁定 X / Y / Z 轴；双指照常控制视角
  Finger tools: View / Move / Rotate / Scale — drag with one finger to transform the selection, optional X / Y / Z axis lock; two fingers still control the camera
- 选中物体显示包围框和坐标轴 / Selection shows a bounding box and axis arrows
- 撤销 / 重做：变换、材质、名称、显示隐藏、删除、骨骼姿态、AI 优化都能撤销，连续拖动滑杆合并为一步
  Undo / redo for transforms, materials, names, visibility, deletion, bone poses and AI optimizations; continuous slider drags merge into one step
- 多选：一起移动、旋转、缩放、删除 / Multi-select: move, rotate, scale and delete together
- 导出 GLB：网格、PBR 材质与嵌入贴图、骨骼蒙皮、动画（逐帧采样），可直接用于 Tripo / Unity / Blender / Moon Action；导出文件经 Khronos glTF Validator 检查
  GLB export with meshes, PBR materials and embedded textures, skinning and baked animation, checked with the Khronos glTF Validator

## 1.1.0

- 支持 Tripo 等 AI 工具导出的 GLB：Draco / Meshopt 压缩、WebP 贴图
  GLB from Tripo and other AI tools: Draco / Meshopt compression, WebP textures
- 支持 FBX（骨骼、蒙皮、动画、嵌入或外部贴图）和包含模型的 ZIP 包
  FBX (bones, skinning, animation, embedded or external textures) and ZIP packages
- 按文件内容识别真实格式，扩展名错误也能打开
  Detects the real format from file contents, so mislabeled files still open
- 换用系统原生文件选择器，修复「打开」按钮无响应；导入显示进度，失败给出具体原因
  Native document picker fixes the unresponsive Open button; import shows progress and explains failures

## 已知限制 / Known limitations
- USDZ 导出暂时关闭（iOS 26 系统 USD 库崩溃），可用 GLB 或 SCN
  USDZ export is disabled (crashes inside the iOS 26 system USD library); use GLB or SCN
- FBX 每顶点最多 4 个骨骼影响，暂不导入表情变形（morph target）
  FBX keeps up to 4 bone influences per vertex; morph targets are not imported yet
- 还不能编辑单个顶点 / 边 / 面（下一阶段：网格编辑模式）
  Vertex / edge / face editing is not available yet (next phase: mesh edit mode)
