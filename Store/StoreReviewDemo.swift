#if APP_STORE
import SwiftUI

@MainActor
enum StoreReviewDemo {
    // The snapshot has descriptive names; the connection settings deliberately have no destination.
    // This store never enters a workspace, starts polling, or writes an app-group snapshot.
    static func makeStore(now: Date = .now) -> MonitorStore {
        let gibibyte = 1_073_741_824.0
        let path = "/scratch/example"
        let pending = PendingJob(id: "4212", name: "mesh-refinement", cpus: 16, memoryBytes: 32 * gibibyte,
                                 reason: "Resources", start: nil)
        let schedule = Schedule(source: "scrontab", expression: "0 6 * * *", command: "render-daily-atlas",
                                jobID: "4213", nextRun: "06:00", restarts: 0, stdout: nil,
                                recent: [RunResult(state: "COMPLETED", exitCode: "0:0", end: "06:14")])
        var state = MonitorState()
        for step in 0..<12 {
            let date = now.addingTimeInterval(Double(step - 11) * Double(state.settings.interval))
            var jobs: [RunningJob] = []
            func job(_ id: String, _ name: String, _ node: String, _ cpus: Int, _ ram: Double,
                     _ peak: Double, _ elapsed: Int, _ writes: Double) -> RunningJob {
                RunningJob(id: id, name: name, partition: "compute", node: node,
                           elapsed: String(format: "%02d:%02d:00", elapsed / 60, elapsed % 60),
                           cpus: cpus, memoryBytes: ram * gibibyte, peakBytes: peak * gibibyte,
                           cpuTime: nil, diskWriteBytes: writes * gibibyte)
            }
            let t = Double(step)
            jobs.append(job("4201", "ocean-currents", "node-01", 24, 64, 24 + t, 52 + step * 2, 1 + t * t / 22))
            if step < 4 { jobs.append(job("4202", "grid-check", "node-02", 8, 16, 6, 3 + step * 2, t / 8)) }
            if step >= 6 { jobs.append(job("4208", "terrain-tiles", "node-03", 12, 32, 10 + t / 2, (step - 6) * 2, (t - 6) / 3)) }
            if step >= 9 { jobs.append(job("4210", "map-preview", "node-04", 4, 16, 4, (step - 9) * 2, (t - 9) / 8)) }
            state.record(Snapshot(updatedAt: date, host: "example.invalid", user: "example",
                                  association: Association(account: "atlas", cpuLimit: 96, memoryBytes: 256 * gibibyte, jobLimit: 24),
                                  running: jobs, pending: [pending], failures: [], schedules: [schedule],
                                  cronNotice: nil, availablePaths: [path]))
        }
        state.recordStorage([StorageReading(path: path, bytes: 6.4e12)], at: now.addingTimeInterval(-480))
        return MonitorStore(id: UUID(), state: state) { _ in throw CocoaError(.fileWriteNoPermission) }
    }
}

struct StoreReviewDemoPanel: View {
    let store: MonitorStore
    let size: PanelOverviewSize
    @Binding var tab: DashboardTab
    let onExit: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("SLURM MONITOR", systemImage: "server.rack").fontWeight(.bold).foregroundStyle(monitorAccent)
                    Spacer()
                    Button("Exit Example", action: onExit).buttonStyle(.link)
                }
                Label("Offline example · Sample cluster data", systemImage: "network.slash")
                    .foregroundStyle(monitorTint)
            }
            .font(.system(size: 11)).controlSize(.small)
            .padding([.horizontal, .top], 14)
            Dashboard(store: store, size: size, tab: $tab, openSettings: nil, openStorageSettings: nil,
                      onClose: onClose, isOfflineExample: true) {
                Button("Exit Offline Example", action: onExit)
            }
        }
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.12)).allowsHitTesting(false) }
        .preferredColorScheme(.dark)
    }
}
#endif
