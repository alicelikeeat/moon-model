import Foundation
import simd

/// 手指拖动 → 物体变换的纯数学部分（与 SceneKit 视图解耦，便于测试）。
enum Manipulator {
    /// 沿某个世界轴移动：把手指位移投影到该轴在屏幕上的方向。
    /// - Parameters:
    ///   - drag: 手指位移（屏幕点）
    ///   - axisScreen: 世界中长度为 `unit` 的轴向量投影到屏幕后的 2D 向量
    ///   - axis: 世界轴（单位向量）
    ///   - unit: 采样用的世界长度
    static func axisMove(drag: SIMD2<Float>, axisScreen: SIMD2<Float>, axis: SIMD3<Float>, unit: Float) -> SIMD3<Float> {
        let len2 = simd_dot(axisScreen, axisScreen)
        guard len2 > 1e-6 else { return .zero }   // 轴正对屏幕时无法沿它拖动
        let t = simd_dot(drag, axisScreen) / len2
        return axis * unit * t
    }

    /// 旋转：自由模式下横向拖动绕世界 Y、纵向拖动绕相机右方向；锁轴时横向拖动绕该轴。
    static func rotation(drag: SIMD2<Float>, axis: SIMD3<Float>?, cameraRight: SIMD3<Float>, radiansPerPoint: Float = 0.01) -> simd_quatf {
        if let axis {
            return simd_quatf(angle: drag.x * radiansPerPoint, axis: simd_normalize(axis))
        }
        let yaw = simd_quatf(angle: drag.x * radiansPerPoint, axis: [0, 1, 0])
        let right = simd_length(cameraRight) > 1e-6 ? simd_normalize(cameraRight) : SIMD3<Float>(1, 0, 0)
        let pitch = simd_quatf(angle: drag.y * radiansPerPoint, axis: right)
        return pitch * yaw
    }

    /// 缩放：向上拖动放大，向下缩小（指数曲线，左右对称）。
    static func scaleFactor(drag: SIMD2<Float>, pointsPerDoubling: Float = 150) -> Float {
        let f = exp2(-drag.y / pointsPerDoubling)
        return min(max(f, 0.01), 100)
    }

    /// 把缩放应用到起始缩放上：锁轴时只缩放该分量。
    static func applyScale(_ start: SIMD3<Float>, factor: Float, axisIndex: Int?) -> SIMD3<Float> {
        guard let i = axisIndex else { return start * factor }
        var s = start
        s[i] *= factor
        return s
    }
}
