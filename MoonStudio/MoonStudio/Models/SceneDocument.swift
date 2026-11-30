import Foundation
import SceneKit
import SwiftUI
import simd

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
    var selectedNode: SCNNode?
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

    private func install(_ scene: SCNScene) {
        self.scene = scene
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

    /// 读写 SCNNode 属性的绑定，写入时标记为已修改。
    func binding<T>(get: @escaping () -> T, set: @escaping (T) -> Void) -> Binding<T> {
        Binding(
            get: { _ = self.revision; return get() },
            set: { value in set(value); self.markEdited() }
        )
    }

    // MARK: - 节点

    var rootNodes: [SCNNode] {
        scene?.rootNode.childNodes.filter { !SceneQuery.isOverlay($0) } ?? []
    }

    func delete(_ node: SCNNode) {
        if selectedNode === node { selectedNode = nil }
        node.removeFromParentNode()
        if let scene {
            bones = SceneQuery.bones(scene)
            boneTree = SkeletonInspector.tree(bones)
        }
        markEdited()
        reanalyze()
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
        for bone in bones {
            if let rest = restPose[ObjectIdentifier(bone)] { bone.simdOrientation = rest }
        }
        markEdited()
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
        let wasShowingBones = showBones
        BoneOverlay.hide(in: scene)
        let log = SceneOptimizer.apply(actions, to: scene)
        bones = SceneQuery.bones(scene)
        boneTree = SkeletonInspector.tree(bones)
        clips = AnimationLibrary.collect(scene)
        markEdited()
        reanalyze()
        if wasShowingBones { refreshBoneOverlay() }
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
