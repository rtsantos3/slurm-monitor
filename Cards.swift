import SwiftUI

let monitorTint = Color(red: 0.38, green: 0.92, blue: 0.72)
let monitorBackground = Color(red: 0.075, green: 0.095, blue: 0.11)

let monitorAccent = Color(red: 0.78, green: 0.67, blue: 0.89)

func levelColor(_ ratio: Double) -> Color {
    if ratio >= 0.9 { return .red }
    if ratio >= 0.7 { return .yellow }
    return monitorTint
}

struct Meter: View {
    let name: String
    let value: String
    let ratio: Double?

    var barColor: Color? = nil
    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                title
                Spacer(minLength: 0)
                reading
            }
            track
        }
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(name).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
    }

    private var reading: some View {
        Text(value).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
    }

    private var track: some View {
        GeometryReader { geo in
            Capsule().fill(.white.opacity(0.12)).overlay(alignment: .leading) {
                if let ratio {
                    Capsule().fill(barColor ?? levelColor(ratio))
                        .frame(width: geo.size.width * min(max(ratio, 0), 1))
                }
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

struct AccountMeters: View {
    var snapshot: Snapshot
    var compactLabels = false

    var body: some View {
        let account = snapshot.association
        let reservedCPUs = snapshot.reservedCPUs
        Meter(name: "CPU", value: "\(reservedCPUs) / \(account.cpuLimit.map(String.init) ?? "—")",
              ratio: account.cpuLimit.flatMap { $0 > 0 ? Double(reservedCPUs) / Double($0) : nil })
        let reserved = snapshot.reservedMemory
        Meter(name: compactLabels ? "RAM" : "RAM allocated",
              value: "\(gib(reserved)) / \(account.memoryBytes.map { gib($0) } ?? "—")",
              ratio: account.memoryBytes.flatMap { limit in limit > 0 ? reserved.map { $0 / limit } : nil })
    }
}

struct MonitorStatus: View {
    let state: MonitorState
    var now = Date.now

    var body: some View {
        if let snapshot = state.snapshot {
            let stale = state.error != nil || state.staleAt.map { now >= $0 } == true
            HStack(spacing: 5) {
                Circle().fill(stale ? .yellow : monitorTint).frame(width: 5, height: 5)
                    .accessibilityHidden(true)
                if stale { Text("Stale").foregroundStyle(.yellow) }
                Text(snapshot.updatedAt, style: .relative)
                    .monospacedDigit().foregroundStyle(.secondary)
                Text("ago").foregroundStyle(.secondary)
            }
            .lineLimit(1)
        } else {
            Text(state.error != nil ? (state.settings.host.isEmpty ? "State unavailable" : "Connection unavailable")
                 : state.settings.host.isEmpty ? "Not configured" : "Awaiting snapshot")
                .foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct RunningJobCell: View {
    let job: RunningJob
    let writeMax: Double
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 1 : 3) {
            Text(job.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(job.name)
            if compact {
                Text("\(job.cpus) CPU · \(gib(job.peakBytes)) peak")
                    .foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("#\(job.id) · \(job.cpus) CPU · \(minuteLabel(job.elapsedMinutes))")
                    .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                Meter(name: "Peak RAM", value: "\(gib(job.peakBytes)) / \(gib(job.memoryBytes))", ratio: job.memoryFraction)
                    .help("Peak RAM / allocated RAM")
                DiskWriteMeter(job: job, reference: writeMax)
            }
        }
        .jobCellSurface(inset: compact ? 3 : 5)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    func jobCellSurface(inset: CGFloat = 8) -> some View {
        padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct DiskWriteMeter: View {
    var job: RunningJob
    var reference: Double

    var body: some View {
        Meter(name: "Disk writes", value: diskSize(job.diskWriteBytes),
              ratio: job.diskWriteBytes.map { reference > 0 ? $0 / reference : 0 }, barColor: monitorAccent)
            .help("Peak bytes written by a single task, compared with the busiest running job. Not a transfer rate.")
    }
}
