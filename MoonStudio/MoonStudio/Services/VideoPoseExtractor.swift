import Foundation
import AVFoundation
import Vision
import CoreGraphics
import simd

/// 从视频逐帧识别 3D 人体姿态（Vision，iOS 17+，在设备上运行，不联网）。
enum VideoPoseExtractor {
    struct Frame {
        var time: Double
        var points: BodyFrame
        /// 2D 位置（0–1，左下为原点），用于在视频上叠加骨架
        var image: [BodyPoint: CGPoint]
    }

    struct Result {
        var frames: [Frame?]          // 与采样时间一一对应；识别失败为 nil
        var times: [Double]
        var size: CGSize
        var detectedRatio: Double { frames.isEmpty ? 0 : Double(frames.compactMap { $0 }.count) / Double(frames.count) }
    }

    enum ExtractError: LocalizedError {
        case noVideoTrack
        case unsupported(String)
        case nobody

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: return "文件里没有视频画面。"
            case .unsupported(let detail): return "这台设备不支持 3D 人体姿态识别（\(detail)）。需要 iOS 17 以上的真机。"
            case .nobody: return "视频里没有识别到人。请用全身入镜、光线充足的视频，侧面或 45° 角最好。"
            }
        }
    }

    static let mapping: [(BodyPoint, VNHumanBodyPose3DObservation.JointName)] = [
        (.root, .root), (.neck, .centerShoulder), (.head, .topHead),
        (.shoulderL, .leftShoulder), (.elbowL, .leftElbow), (.wristL, .leftWrist),
        (.shoulderR, .rightShoulder), (.elbowR, .rightElbow), (.wristR, .rightWrist),
        (.hipL, .leftHip), (.kneeL, .leftKnee), (.ankleL, .leftAnkle),
        (.hipR, .rightHip), (.kneeR, .rightKnee), (.ankleR, .rightAnkle),
    ]

    static func duration(of url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        return (try? await asset.load(.duration).seconds) ?? 0
    }

    /// 在 [start, end] 内按 fps 采样并识别。
    static func extract(url: URL, start: Double, end: Double, fps: Double,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> Result {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ExtractError.noVideoTrack }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let size = natural.applying(transform)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 1280, height: 1280)

        let count = max(2, Int(((end - start) * fps).rounded()) + 1)
        let times = (0..<count).map { start + Double($0) / fps }.filter { $0 <= end + 1e-6 }
        var frames: [Frame?] = []
        let request = VNDetectHumanBodyPose3DRequest()
        for (i, t) in times.enumerated() {
            try Task.checkCancellation()
            let cm = CMTime(seconds: t, preferredTimescale: 600)
            let image: CGImage
            do {
                image = try await generator.image(at: cm).image
            } catch {
                frames.append(nil)
                continue
            }
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                // 第一帧就无法执行：通常是设备 / 模拟器不支持 3D 姿态识别
                if i == 0 { throw ExtractError.unsupported((error as NSError).localizedDescription) }
                frames.append(nil)
                continue
            }
            if let obs = request.results?.first {
                var points: BodyFrame = [:]
                var image2D: [BodyPoint: CGPoint] = [:]
                for (p, j) in mapping {
                    if let m = try? obs.cameraRelativePosition(j) {
                        points[p] = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
                    }
                    if let pt = try? obs.pointInImage(j) { image2D[p] = pt.location }
                }
                frames.append(points[.root] == nil ? nil : Frame(time: t - start, points: points, image: image2D))
            } else {
                frames.append(nil)
            }
            progress(Double(i + 1) / Double(times.count))
        }
        guard frames.contains(where: { $0 != nil }) else { throw ExtractError.nobody }
        return Result(frames: frames, times: times.map { $0 - start }, size: size)
    }
}
