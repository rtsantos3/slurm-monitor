import SwiftUI

struct ResourceTrends: View {
    let samples: [ResourceSample]
    let interval: Int
    var labelSize: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if samples.count < 2 {
                Text("Collecting trend data…").foregroundStyle(.secondary)
            } else {
                line("CPU", color: monitorTint, value: \.cpu)
                line("RAM", color: monitorAccent, value: \.ram)
                line("Writes", color: Color(red: 0.4, green: 0.74, blue: 0.97), value: \.writesPerSecond)
                    .help("Change in Slurm's peak task write counters for jobs present in both samples. Not filesystem throughput.")
            }
        }
        .font(.system(size: labelSize))
    }

    private func line(_ label: String, color: Color, value: KeyPath<ResourceSample, Double?>) -> some View {
        sparkline(label, color: color) { $0[keyPath: value] }
    }

    private func line(_ label: String, color: Color, value: KeyPath<ResourceSample, Double>) -> some View {
        sparkline(label, color: color) { $0[keyPath: value] }
    }

    private func sparkline(_ label: String, color: Color, value: (ResourceSample) -> Double?) -> some View {
        let values = samples.map(value)
        let peak = values.compactMap { $0 }.max()
        return HStack(spacing: 5) {
            Text(label).foregroundStyle(.secondary).frame(width: labelSize * 3.6, alignment: .leading)
            if let peak {
                Canvas { context, size in
                    guard let first = samples.first, let last = samples.last else { return }
                    let duration = last.date.timeIntervalSince(first.date)
                    let maxGap = Double(interval) * 2
                    let scale = max(1, peak)
                    let width = max(0, size.width - 4), height = max(0, size.height - 4)
                    var path = Path(), dots = Path()
                    var prior: Date?
                    for (sample, reading) in zip(samples, values) {
                        guard let reading else { prior = nil; continue }
                        let x = duration > 0 ? sample.date.timeIntervalSince(first.date) / duration : 1
                        let point = CGPoint(x: 2 + x * width, y: 2 + (1 - reading / scale) * height)
                        if let prior, sample.date.timeIntervalSince(prior) <= maxGap { path.addLine(to: point) }
                        else { path.move(to: point) }
                        dots.addEllipse(in: CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2))
                        prior = sample.date
                    }
                    context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                    context.fill(dots, with: .color(color))
                }
                .frame(height: 14)
                .accessibilityLabel("\(label) trend")
                .accessibilityValue("\(values.compactMap { $0 }.count) samples")
            } else {
                Text("n/a").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
