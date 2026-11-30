# Moon Studio 更新记录 / Changelog

未签名 IPA（Release，arm64，iOS 26+）。安装前需要自行签名：AltStore / SideStore / Sideloadly（Apple ID）、TrollStore，或用自己的证书重签。
Unsigned IPA (Release, arm64, iOS 26+). Sign before installing: AltStore / SideStore / Sideloadly (Apple ID), TrollStore, or re-sign with your own certificate.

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
