import OSLog
import SwiftUI
import WidgetKit

private struct SlurmEntry: TimelineEntry {
    let date: Date
    let id: UUID?
    let state: MonitorState
    var isPlaceholder = false
}

private struct SlurmTimeline: TimelineProvider {
    private static let logger = Logger(subsystem: "org.slurmmonitor.desktop.widget", category: "Snapshot")

    private func readState() -> (id: UUID?, state: MonitorState) {
        do { return try ClusterFiles.live.widget() }
        catch {
            let error = error as NSError
            Self.logger.notice("Widget state unavailable (\(error.domain, privacy: .public) \(error.code))")
            var unavailable = MonitorState()
            unavailable.error = "Cannot read the saved cluster snapshot: \(error.localizedDescription)"
            return (nil, unavailable)
        }
    }

    func placeholder(in context: Context) -> SlurmEntry {
        let now = Date.now
        var state = MonitorState()
        state.snapshot = Snapshot(updatedAt: now, host: "cluster", user: "user",
                                  association: Association(account: "account", cpuLimit: 320, memoryBytes: 1_099_511_627_776, jobLimit: 100),
                                  running: [], pending: [], failures: [], schedules: [], cronNotice: nil, availablePaths: [])
        return SlurmEntry(date: now, id: nil, state: state, isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (SlurmEntry) -> Void) {
        let loaded = readState()
        completion(SlurmEntry(date: .now, id: loaded.id, state: loaded.state))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SlurmEntry>) -> Void) {
        let now = Date.now
        let loaded = readState()
        let state = loaded.state
        var entries = [SlurmEntry(date: now, id: loaded.id, state: state)]
        if let staleAt = state.staleAt, staleAt > now, state.error == nil {
            entries.append(SlurmEntry(date: staleAt, id: loaded.id, state: state))
        }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(900))))
    }
}

private struct SlurmWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SlurmEntry

    private var size: PanelOverviewSize {
        switch family {
        case .systemLarge, .systemExtraLarge: .large
        case .systemMedium: .medium
        default: .small
        }
    }

    var body: some View {
        PanelWidgetCanvas(state: entry.state, now: entry.date, size: size)
            .redacted(reason: entry.isPlaceholder ? .placeholder : [])
            .environment(\.colorScheme, .dark)
            .containerBackground(monitorBackground, for: .widget)
            .widgetURL(MonitorLink.refresh(entry.id))
    }
}

@main
struct SlurmWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: monitorWidgetKind, provider: SlurmTimeline()) { SlurmWidgetView(entry: $0) }
            .configurationDisplayName("Slurm Monitor")
            .description("Account limits, storage, and job queues for the selected cluster.")
            .contentMarginsDisabled()
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}
