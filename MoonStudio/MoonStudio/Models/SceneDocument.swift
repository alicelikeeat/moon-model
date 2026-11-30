import Foundation
import SceneKit
import SwiftUI
import simd

/// 手指变换工具。
enum EditTool: String, CaseIterable, Identifiable {
    case view, move, rotate, scale
    var id: String { rawValue }
    var title: String {
        switch self {
        case .view: return "视角"
        case .move: return "移动"
        case .rotate: return "旋转"
        case .scale: return "缩放"
        }
    }
    var icon: String {
        switch self {
        case .view: return "hand.draw"
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .rotate: return "rotate.3d"
        case .scale: return "arrow.up.left.and.arrow.down.right"
        }
    }
}

/// 变换时锁定的坐标轴（世界坐标）。
enum AxisLock: String, CaseIterable, Identifiable {
    case free, x, y, z
    var id: String { rawValue }
    var title: String { self == .free ? "自由" : rawValue.uppercased() }
    var vector: SIMD3<Float>? {
        switch self {
        case .free: return nil
        case .x: return [1, 0, 0]
        case .y: return [0, 1, 0]
        case .z: return [0, 0, 1]
        }
    }
    var index: Int? {
        switch self {
        case .free: return nil
        case .x: return 0
        case .y: return 1
        case .z: return 2
        }
    }
}

/// 打开中的模型：场景、体检报告、选中节点、骨骼姿态和保存状态。
@MainActor
@Observable
final class SceneDocument {
    let record: ModelRecord
    var scene: SCNScene?
    var isLoading = true
    var loadError: String?
    var report: ModelReport?
    var clips: [AnimationClip] = []
    var bones: [SCNNode] = []
    var boneTree: [BoneTreeItem] = []
    /// 主选中节点（编辑面板显示它）。
    var selectedNode: SCNNode? { didSet { if !isSyncingSelection { syncSelectionFromPrimary() } } }
    /// 全部选中节点（多选时多于一个）。
    private(set) var selection: [SCNNode] = []
    var multiSelect = false
    var tool: EditTool = .view
    var axis: AxisLock = .free
    let history = EditHistory()
    private var isSyncingSelection = false
    var selectedBone: SCNNode? { didSet { refreshBoneOverlay() } }
    var showBones = false { didSet { refreshBoneOverlay() } }
    var isDirty = false
    var isSaving = false
    var statusMessage: String?
    /// SCNNode 不是 Observable，修改后递增它让界面刷新。
    var revision = 0

    private var restPose: [ObjectIdentifier: simd_quatf] = [:]
    private(set) var profile: TargetProfile = .mobile

    init(record: ModelRecord) {
        self.record = record
    }

    func load(profile: TargetProfile) async {
        self.profile = profile
        isLoading = true
        loadError = nil
        do {
            let scene = try await SceneLoader.load(url: ModelStorage.currentURL(for: record), timeout: 120)
            install(scene)
        } catch {
            loadError = error.localizedDescription
        }
        isLoading = false
    }

    private func install(_ scene: SCNScene, keepHistory: Bool = false) {
        self.scene = scene
        if !keepHistory { history.clear() }
        selectedNode = nil
        selectedBone = nil
        bones = SceneQuery.bones(scene)
        boneTree = SkeletonInspector.tree(bones)
        restPose = Dictionary(uniqueKeysWithValues: bones.map { (ObjectIdentifier($0), $0.simdOrientation) })
        clips = AnimationLibrary.collect(scene)
        isDirty = false
        reanalyze()
        refreshBoneOverlay()
    }

    func reanalyze(profile: TargetProfile? = nil) {
        if let profile { self.profile = profile }
        guard let scene else { return }
        report = SceneAnalyzer.analyze(scene, profile: self.profile)
        revision += 1
    }

    func markEdited() {
        isDirty = true
        revision += 1
    }

    /// 读写 SCNNode 属性的绑定，写入时标记为已修改，并可撤销（连续拖动合并为一步）。
    func binding<T>(_ name: String = "修改", file: String = #fileID, line: Int = #line,
                    get: @escaping () -> T, set: @escaping (T) -> Void) -> Binding<T> {
        let key = "\(file):\(line)"
        return Binding(
            get: { _ = self.revision; return get() },
            set: { value in
                let old = get()
                set(value)
                self.history.record(name, key: key, undo: { set(old) }, redo: { set(value) })
                self.markEdited()
            }
        )
    }

    /// 执行一个可撤销的修改。
    func perform(_ name: String, structural: Bool = false, _ redo: @escaping () -> Void, undo: @escaping () -> Void) {
        redo()
        history.record(name, undo: { undo(); if structural { self.refreshStructure() } },
                       redo: { redo(); if structural { self.refreshStructure() } })
        if structural { refreshStructure() }
        markEdited()
    }

    var canUndo: Bool { _ = revision; return history.canUndo }
    var canRedo: Bool { _ = revision; return history.canRedo }

    func undo() {
        if let name = history.undo() { statusMessage = "撤销：\(name)" }
        afterHistoryChange()
    }

    func redo() {
        if let name = history.redo() { statusMessage = "重做：\(name)" }
        afterHistoryChange()
    }

    private func afterHistoryChange() {
        // 被撤销的节点可能已不在场景里
        let alive = selection.filter { $0.parent != nil }
        setSelection(alive)
        markEdited()
        refreshSelectionOverlay()
    }

    /// 节点 / 骨骼 / 动画列表重建，并重新体检。
    func refreshStructure() {
        guard let scene else { return }
        bones = SceneQuery.bones(scene)
        boneTree = SkeletonInspector.tree(bones)
        clips = AnimationLibrary.collect(scene)
        reanalyze()
        refreshBoneOverlay()
    }

    // MARK: - 选择

    func select(_ node: SCNNode?) {
        guard let node else {
            if !multiSelect { setSelection([]) }
            return
        }
        if multiSelect {
            if selection.contains(where: { $0 === node }) {
                setSelection(selection.filter { $0 !== node })
            } else {
                setSelection(selection + [node])
            }
        } else {
            setSelection([node])
        }
    }

    func isSelected(_ node: SCNNode) -> Bool { selection.contains { $0 === node } }

    func setSelection(_ nodes: [SCNNode]) {
        isSyncingSelection = true
        selection = nodes
        selectedNode = nodes.last
        isSyncingSelection = false
        revision += 1
        refreshSelectionOverlay()
    }

    private func syncSelectionFromPrimary() {
        selection = selectedNode.map { [$0] } ?? []
        refreshSelectionOverlay()
    }

    func refreshSelectionOverlay() {
        guard let scene else { return }
        SelectionOverlay.show(selection, axis: tool == .view ? nil : axis, in: scene)
    }

    /// 手指拖动结束后记录一次变换（可撤销）。
    func commitTransforms(_ nodes: [SCNNode], from start: [simd_float4x4], name: String) {
        let end = nodes.map(\.simdTransform)
        guard start != end else { return }
        history.record(name, undo: {
            for (n, t) in zip(nodes, start) { n.simdTransform = t }
            self.refreshSelectionOverlay()
        }, redo: {
            for (n, t) in zip(nodes, end) { n.simdTransform = t }
            self.refreshSelectionOverlay()
        })
        markEdited()
    }

    // MARK: - 节点

    var rootNodes: [SCNNode] {
        scene?.rootNode.childNodes.filter { !SceneQuery.isOverlay($0) } ?? []
    }

    func delete(_ node: SCNNode) {
        guard let parent = node.parent else { return }
        let index = parent.childNodes.firstIndex(of: node) ?? parent.childNodes.count
        setSelection(selection.filter { $0 !== node })
        perform("删除 \(node.name ?? "节点")", structural: true, {
            node.removeFromParentNode()
        }, undo: {
            parent.insertChildNode(node, at: min(index, parent.childNodes.count))
        })
    }

    func deleteSelection() {
        let nodes = selection.compactMap { n -> (SCNNode, SCNNode, Int)? in
            guard let p = n.parent else { return nil }
            return (n, p, p.childNodes.firstIndex(of: n) ?? p.childNodes.count)
        }
        guard !nodes.isEmpty else { return }
        setSelection([])
        perform("删除 \(nodes.count) 个节点", structural: true, {
            nodes.forEach { $0.0.removeFromParentNode() }
        }, undo: {
            for (n, p, i) in nodes.reversed() { p.insertChildNode(n, at: min(i, p.childNodes.count)) }
        })
    }

    func toggleHidden(_ node: SCNNode) {
        let was = node.isHidden
        perform(was ? "显示" : "隐藏", { node.isHidden = !was }, undo: { node.isHidden = was })
    }

    func resetTransform(_ nodes: [SCNNode]) {
        let start = nodes.map(\.simdTransform)
        nodes.forEach { $0.simdTransform = matrix_identity_float4x4 }
        commitTransforms(nodes, from: start, name: "重置变换")
        refreshSelectionOverlay()
    }

    // MARK: - 骨骼

    func refreshBoneOverlay() {
        guard let scene else { return }
        if showBones {
            BoneOverlay.show(bones: bones, in: scene, selected: selectedBone)
        } else {
            BoneOverlay.hide(in: scene)
        }
    }

    /// 相对绑定姿态的欧拉角偏移（度）。
    func poseOffset(_ bone: SCNNode) -> SIMD3<Float> {
        guard let rest = restPose[ObjectIdentifier(bone)] else { return .zero }
        let delta = rest.inverse * bone.simdOrientation
        return Self.eulerDegrees(delta)
    }

    func setPoseOffset(_ bone: SCNNode, _ degrees: SIMD3<Float>) {
        let rest = restPose[ObjectIdentifier(bone)] ?? bone.simdOrientation
        bone.simdOrientation = rest * Self.quaternion(degrees)
        markEdited()
    }

    func resetPose() {
        let current = bones.map { ($0, $0.simdOrientation) }
        let rest = restPose
        perform("重置姿态", {
            for (bone, _) in current { if let r = rest[ObjectIdentifier(bone)] { bone.simdOrientation = r } }
        }, undo: {
            for (bone, q) in current { bone.simdOrientation = q }
        })
    }

    static func quaternion(_ d: SIMD3<Float>) -> simd_quatf {
        let r = d * (.pi / 180)
        let qx = simd_quatf(angle: r.x, axis: [1, 0, 0])
        let qy = simd_quatf(angle: r.y, axis: [0, 1, 0])
        let qz = simd_quatf(angle: r.z, axis: [0, 0, 1])
        return qz * qy * qx
    }

    static func eulerDegrees(_ q: simd_quatf) -> SIMD3<Float> {
        let (x, y, z, w) = (q.imag.x, q.imag.y, q.imag.z, q.real)
        let roll = atan2(2 * (w * x + y * z), 1 - 2 * (x * x + y * y))
        let pitch = asin(max(-1, min(1, 2 * (w * y - z * x))))
        let yaw = atan2(2 * (w * z + x * y), 1 - 2 * (y * y + z * z))
        return SIMD3<Float>(roll, pitch, yaw) * (180 / .pi)
    }

    // MARK: - 优化

    func apply(_ actions: [OptimizationAction]) -> [String] {
        guard let scene else { return [] }
        SceneQuery.removeOverlays(scene)
        // 优化会替换几何和贴图：用场景快照实现撤销
        let snapshot = try? NSKeyedArchiver.archivedData(withRootObject: scene, requiringSecureCoding: false)
        let log = SceneOptimizer.apply(actions, to: scene)
        if let snapshot {
            history.record("AI 优化", undo: { [weak self] in
                guard let self,
                      let restored = try? NSKeyedUnarchiver.unarchivedObject(ofClass: SCNScene.self, from: snapshot) else { return }
                self.install(restored, keepHistory: true)
                self.isDirty = true
            }, redo: { [weak self] in
                guard let self, let current = self.scene else { return }
                SceneQuery.removeOverlays(current)
                _ = SceneOptimizer.apply(actions, to: current)
                self.refreshStructure()
            })
        }
        setSelection([])
        markEdited()
        refreshStructure()
        return log
    }

    // MARK: - 保存

    /// 保存为工作副本 edited.scn（原始文件不变），同步更新资料库里的统计和缩略图。
    func save() {
        guard let scene else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            AnimationLibrary.stopAll(scene)
            let url = ModelStorage.workingURL(for: record)
            try SceneExporter.write(scene, to: url)
            refreshSelectionOverlay()
            record.workingFileName = ModelStorage.workingFileName
            record.updatedAt = .now
            record.fileSize = ModelStorage.fileSize(url)
            reanalyze()
            if let report { record.apply(report) }
            record.thumbnail = Thumbnailer.snapshot(scene) ?? record.thumbnail
            isDirty = false
            statusMessage = "已保存"
            refreshBoneOverlay()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    /// 丢弃所有编辑，回到原始文件。
    func revertToOriginal() async {
        ModelStorage.removeWorkingCopy(record)
        record.workingFileName = nil
        record.updatedAt = .now
        record.fileSize = ModelStorage.fileSize(ModelStorage.originalURL(for: record))
        await load(profile: profile)
        if let scene, let report {
            record.apply(report)
            record.thumbnail = Thumbnailer.snapshot(scene) ?? record.thumbnail
        }
        statusMessage = "已还原为原始文件"
    }
}
