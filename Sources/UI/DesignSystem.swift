import SwiftUI

extension HealthLevel {
    var color: Color {
        switch self {
        case .excellent: .green
        case .good: .teal
        case .acceptable: .yellow
        case .degraded: .orange
        case .critical: .red
        case .unknown: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .excellent: "checkmark.circle.fill"
        case .good: "checkmark.circle"
        case .acceptable: "minus.circle"
        case .degraded: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }
}

struct MetricText: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.title3.monospacedDigit().weight(.semibold))
            Text(L10n.text(label))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct HealthPill: View {
    let level: HealthLevel

    var body: some View {
        Label(level.label, systemImage: level.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(level.color)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(level.color.opacity(0.12), in: Capsule())
    }
}

struct Sparkline: Shape {
    let values: [Double]

    func path(in rect: CGRect) -> Path {
        guard values.count > 1, let minValue = values.min(), let maxValue = values.max() else { return Path() }
        let spread = max(maxValue - minValue, 1)
        var path = Path()
        for (index, value) in values.enumerated() {
            let x = rect.minX + rect.width * CGFloat(index) / CGFloat(values.count - 1)
            let normalized = (value - minValue) / spread
            let y = rect.maxY - rect.height * CGFloat(normalized)
            if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}
