import SwiftUI

/// 玻璃质感的统计小标签。
struct GlassStat: View {
    let icon: String
    let value: String
    var label: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
            if let label {
                Text(label).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
    }
}

/// 0–100 分的环形评分。
struct ScoreRing: View {
    let score: Int
    var size: CGFloat = 64

    var color: Color {
        switch score {
        case 85...: return .green
        case 60..<85: return .orange
        default: return .red
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.18), lineWidth: size * 0.11)
            Circle()
                .trim(from: 0, to: CGFloat(score) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(score)")
                .font(.system(size: size * 0.32, weight: .bold, design: .rounded).monospacedDigit())
        }
        .frame(width: size, height: size)
        .animation(.spring, value: score)
    }
}

struct IssueRow: View {
    let issue: ModelIssue

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.title).font(.subheadline.weight(.semibold))
                Text(issue.detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        switch issue.severity {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .critical: return "xmark.octagon.fill"
        }
    }

    private var tint: Color {
        switch issue.severity {
        case .info: return .blue
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

/// 带数值显示的滑杆。
struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var format: String = "%.2f"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(String(format: format, value))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
        }
    }
}

/// 视口背后的深色渐变。
struct StudioBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.16, green: 0.17, blue: 0.23), Color(red: 0.05, green: 0.05, blue: 0.08)],
                       startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}

extension Int64 {
    var fileSizeText: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

extension Int {
    var compact: String { formatted(.number.notation(.compactName)) }
}
