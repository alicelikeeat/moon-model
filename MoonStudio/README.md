# Moon Studio · iOS 3D 模型管理与 AI 优化

原生 SwiftUI 应用，界面使用 iOS 26 的 Liquid Glass。用于导入、查看、编辑、优化和导出 3D 模型，支持骨骼与动画。

## 功能

| 模块 | 内容 |
| --- | --- |
| 模型库 | 从「文件」导入（可多选，带上 glTF 的 `.bin` 和贴图、OBJ 的 `.mtl`）；自动生成缩略图和评分；搜索、按格式筛选、收藏、重命名、复制、标签和备注 |
| 视口 | SceneKit 轨道相机，点选网格，自带 PBR 环境光，可开渲染统计 |
| 体检 | 统计三角面、顶点、Draw Call、材质（含重复材质）、贴图尺寸和显存、骨骼数、单顶点影响数、变形目标、动画、尺寸和落地情况，按目标平台打 0–100 分 |
| 手指编辑 | 视角 / 移动 / 旋转 / 缩放工具，单指拖动直接变换，可锁定 X/Y/Z 轴；双指控制视角；多选；选中框与坐标轴 |
| 撤销 / 重做 | 所有编辑可撤销，连续拖动合并为一步；AI 优化用场景快照撤销 |
| 编辑 | 节点树（显示/隐藏、删除）、位置/旋转/缩放、PBR 材质（基础色、金属度、粗糙度、自发光、不透明度、双面） |
| 骨骼 | 骨骼层级树；视口内显示关节和骨段（随动画运动）；选中骨骼后摆姿势；重置为绑定姿态 |
| 动画 | 列出所有片段，可播放、暂停、停止，调速度，设置循环 |
| AI 优化 | Claude 根据体检报告和你的目标生成结构化方案；也可以用离线的本地规则，或手动添加动作。每个动作可以勾选、调参数后再执行，执行后显示前后评分 |
| 招式（打击动作） | 为 Moon Action 设计打击动作：83 个内置招式模板、与游戏一致的 10 关节人偶、时间轴关键帧、手指摆姿势、命中帧 / 受击反应 / 顿帧 / 震屏、靶子预览、左右镜像，导出 `.moonmove` / `.moonmoves`（格式见 `docs/moonmove-format.md`） |
| 导出 | **GLB**（网格、PBR 贴图、骨骼蒙皮、动画，经 Khronos glTF Validator 检查）、SCN（完整保留编辑），USDA / USDC / OBJ / STL（仅网格） |

编辑结果另存为 `edited.scn`，**原始文件不会被覆盖**，随时可以「还原为原始文件」。

### 优化动作

`remove_empty_nodes` 清理空节点 · `merge_duplicate_materials` 合并重复材质 · `decimate_static_meshes` 静态网格减面（顶点聚类，**不会动蒙皮网格**）· `downscale_textures` 缩小贴图 · `compress_textures` JPEG 压缩不透明贴图 · `normalize_scale` 统一高度 · `ground_and_center` 落地居中

### 格式

| | 格式 | 骨骼 / 动画 |
| --- | --- | --- |
| 导入 | GLB、glTF（GLTFKit2，含 Draco / Meshopt 压缩、WebP 贴图，即 Tripo 等 AI 工具的导出） | ✅ |
| 导入 | FBX（ufbx，二进制 / ASCII，嵌入或外部贴图） | ✅ |
| 导入 | ZIP（自动解压，挑选其中的 GLB / FBX / OBJ 等主模型，保留贴图目录） | 取决于内部格式 |
| 导入 | USDZ、USD、USDA、USDC、SCN（SceneKit） | ✅ |
| 导入 | OBJ、STL、PLY、ABC（ModelIO） | — |
| 导出 | GLB、SCN | ✅ |
| 导出 | USDA、USDC、OBJ、STL（ModelIO） | 仅网格 |

> **USDZ 导出暂时关闭**：iOS 26 上 SceneKit 写 USDZ 会在系统 USD/TBB 库内部崩溃（CI 模拟器复现，第一次调用就会崩），ModelIO 在 iOS 上也不支持导出 USDZ。导入 USDZ 不受影响。

DAE、BLEND 暂不支持，导入时会提示先导出为 GLB 或 FBX。

## Claude 接入

- 在「设置」中填入 Anthropic API Key，保存在钥匙串里。
- 默认模型是 `claude-opus-5-5`，也可以选 Sonnet 5.5 或 Haiku 5.5。
- 请求使用 `output_config.format`（JSON Schema 结构化输出），只能返回上面列出的动作。Opus 和 Sonnet 会开启服务端拒答回退（`fallbacks: "default"`）。
- **只发送统计数据**（面数、贴图尺寸、骨骼数等），不上传模型文件。

## 构建

需要 Xcode 26 和 iOS 26 SDK。

```bash
brew install xcodegen
cd MoonStudio
xcodegen generate
open MoonStudio.xcodeproj
```

在 Signing & Capabilities 里选择你的 Team，然后运行。

第三方依赖：
- [GLTFKit2](https://github.com/warrenm/GLTFKit2) 0.5.15（MIT），SPM
- [DracoSwift](https://github.com/warrenm/DracoSwift) 1.5.7（Apache-2.0，Google Draco），SPM，供 `MoonDracoDecompressor.mm` 解码 Draco
- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) 0.9.19（MIT），SPM
- [ufbx](https://github.com/ufbx/ufbx) 0.23.1（MIT / Unlicense），源码在 `MoonStudio/Vendor/ufbx`；`Vendor/moonfbx` 把它转换为 SceneKit（`moon_fbx.c` 为纯 C，可在任何平台用 gcc 测试）

测试会用 `MoonStudioTests/Fixtures` 里的 Khronos Fox（原版 / Draco / Meshopt / WebP / Draco+WebP）和 Mixamo Samba FBX 的 ZIP 包，以及仓库里的 `Seraph/Moon-Seraph.glb`（30 根骨骼，带 `Wings_Fold_Spread` 动画）跑完整流程：加载 → 体检 → 骨骼 → 优化（骨骼和动画不能丢）→ 存 SCN 再读回（30 根骨骼保留）→ 导出 USDA/USDC/OBJ/STL → 缩略图。

```bash
xcodebuild test -project MoonStudio.xcodeproj -scheme MoonStudio \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

GitHub Actions（`.github/workflows/ios.yml`）在 macOS 26 上执行同样的构建和测试。测试通过后，`unsigned-ipa` 任务构建 Release 版未签名 IPA，上传为构建产物，并发布到 GitHub Releases 的预发布版本。

### 安装未签名 IPA

从 Releases 下载 `MoonStudio-*-unsigned.ipa`。IPA 没有签名，不能直接安装。可以选择：AltStore / SideStore / Sideloadly 用 Apple ID 签名，TrollStore 直接安装，或者用自己的证书重签。

## 目录

```
MoonStudio/
├── project.yml                 XcodeGen 工程定义
├── MoonStudio/
│   ├── App/                    入口、TabView
│   ├── Models/                 ModelRecord (SwiftData)、格式、体检报告、SceneDocument
│   ├── Services/               加载、体检、优化/减面、骨骼与动画、导出与缩略图、Claude
│   └── Views/                  模型库、详情视口与玻璃工具栏、各面板、设置
└── MoonStudioTests/            端到端流程测试
```
