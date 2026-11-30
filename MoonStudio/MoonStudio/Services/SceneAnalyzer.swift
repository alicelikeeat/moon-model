import SceneKit
import UIKit

/// 本地体检：面数、贴图、骨骼、动画、Draw Call，并按目标平台打分。
enum SceneAnalyzer {
    static func analyze(_ scene: SCNScene, profile: TargetProfile) -> ModelReport {
        var r = ModelReport()
        r.profile = profile.rawValue

        let nodes = SceneQuery.allNodes(scene)
        r.nodes = nodes.count
        let boneIDs = Set(SceneQuery.bones(scene).map(ObjectIdentifier.init))
        r.emptyNodes = nodes.filter { SceneOptimizer.isRemovableEmpty($0, bones: boneIDs) }.count

        var seenGeometry = Set<ObjectIdentifier>()
        for node in nodes {
            guard let g = node.geometry else { continue }
            r.drawCalls += max(1, g.elements.count)
            if let skinner = node.skinner {
                r.skinnedMeshes += 1
                r.maxInfluences = max(r.maxInfluences, skinner.boneWeights.componentsPerVector)
            }
            if let morpher = node.morpher { r.morphTargets += morpher.targets.count }
            guard seenGeometry.insert(ObjectIdentifier(g)).inserted else { continue }
            r.meshes += 1
            let tris = triangleCount(g)
            r.triangles += tris
            if node.skinner == nil && node.morpher == nil { r.staticMeshTriangles += tris }
            r.vertices += g.sources(for: .vertex).first?.vectorCount ?? 0
        }

        // 材质与贴图
        let materials = SceneQuery.uniqueMaterials(scene)
        r.materials = materials.count
        r.duplicateMaterials = materials.count - Set(materials.map(SceneOptimizer.signature)).count
        var seenTextures = Set<ObjectIdentifier>()
        var memory = 0.0
        for m in materials {
            for p in SceneQuery.textureProperties(m) {
                guard let contents = p.contents, let size = SceneQuery.pixelSize(of: contents) else { continue }
                guard seenTextures.insert(ObjectIdentifier(contents as AnyObject)).inserted else { continue }
                r.textures += 1
                let edge = Int(max(size.width, size.height))
                r.maxTextureSize = max(r.maxTextureSize, edge)
                if edge > profile.textureMax { r.oversizedTextures += 1 }
                memory += Double(size.width * size.height) * 4 * 1.33 / 1_048_576
            }
        }
        r.textureMemoryMB = (memory * 10).rounded() / 10

        r.bones = SceneQuery.bones(scene).count
        let clips = AnimationLibrary.collect(scene)
        r.animations = clips.count
        r.animationNames = clips.map(\.name)

        if let b = SceneQuery.worldBounds(scene) {
            r.sizeMeters = [b.size.x, b.size.y, b.size.z].map { ($0 * 1000).rounded() / 1000 }
            r.minY = b.min.y
        }

        score(&r, profile: profile)
        return r
    }

    static func triangleCount(_ g: SCNGeometry) -> Int {
        g.elements.reduce(0) { sum, e in
            switch e.primitiveType {
            case .triangles, .triangleStrip: return sum + e.primitiveCount
            case .polygon: return sum + e.primitiveCount * 2
            default: return sum
            }
        }
    }

    private static func score(_ r: inout ModelReport, profile: TargetProfile) {
        var score = 100
        var issues: [ModelIssue] = []

        if r.triangles > profile.triangleBudget {
            let over = Double(r.triangles) / Double(profile.triangleBudget)
            score -= min(30, Int((over - 1) * 20) + 8)
            issues.append(.init(severity: over > 2 ? .critical : .warning,
                                title: "三角面超出预算",
                                detail: "\(r.triangles.formatted()) 面，\(profile.title)预算 \(profile.triangleBudget.formatted())。静态网格占 \(r.staticMeshTriangles.formatted()) 面，可以减面。"))
        }
        if r.oversizedTextures > 0 {
            score -= min(15, 5 + r.oversizedTextures * 2)
            issues.append(.init(severity: .warning, title: "贴图过大",
                                detail: "\(r.oversizedTextures) 张贴图超过 \(profile.textureMax)px（最大 \(r.maxTextureSize)px）。"))
        }
        if r.textureMemoryMB > profile.textureMemoryBudgetMB {
            score -= 12
            issues.append(.init(severity: .critical, title: "显存占用高",
                                detail: "贴图解压后约 \(r.textureMemoryMB) MB，预算 \(Int(profile.textureMemoryBudgetMB)) MB。"))
        }
        if r.drawCalls > profile.drawCallBudget {
            score -= 10
            issues.append(.init(severity: .warning, title: "Draw Call 过多",
                                detail: "\(r.drawCalls) 次绘制，预算 \(profile.drawCallBudget)。合并重复材质可以减少。"))
        }
        if r.duplicateMaterials > 0 {
            score -= 5
            issues.append(.init(severity: .info, title: "重复材质",
                                detail: "\(r.duplicateMaterials) 个材质与其他材质完全相同，可以合并。"))
        }
        if r.emptyNodes > 0 {
            score -= 3
            issues.append(.init(severity: .info, title: "空节点",
                                detail: "\(r.emptyNodes) 个节点没有网格、灯光、相机或动画，可以清理。"))
        }
        if r.bones > profile.boneBudget {
            score -= 10
            issues.append(.init(severity: .warning, title: "骨骼数量多",
                                detail: "\(r.bones) 根骨骼，建议 \(profile.boneBudget) 以内。"))
        }
        if r.maxInfluences > profile.maxInfluences {
            score -= 8
            issues.append(.init(severity: .warning, title: "单顶点骨骼影响数过多",
                                detail: "每个顶点最多受 \(r.maxInfluences) 根骨骼影响，移动端 GPU 蒙皮建议 ≤ \(profile.maxInfluences)。"))
        }
        let h = r.heightMeters
        if h > 0 && (h < 0.01 || h > 100) {
            score -= 5
            issues.append(.init(severity: .warning, title: "尺寸单位可疑",
                                detail: String(format: "模型高 %.3f m，可能是单位换算错误（cm/m）。", h)))
        }
        if abs(r.minY) > max(0.05, h * 0.05) && h > 0 {
            issues.append(.init(severity: .info, title: "未落地",
                                detail: String(format: "最低点 y = %.3f m，AR 摆放时会悬空或陷入地面。", r.minY)))
        }
        if issues.isEmpty {
            issues.append(.init(severity: .info, title: "状态良好", detail: "各项指标都在\(profile.title)预算内。"))
        }
        r.score = max(0, min(100, score))
        r.issues = issues
    }
}
