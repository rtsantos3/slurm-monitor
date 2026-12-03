import SwiftUI

enum PanelOverviewSize { case small, medium, large }

struct PanelOverview: View {
    let state: MonitorState
    let now: Date
    let size: PanelOverviewSize
    var scrollJobs = false
    var showHeading = true

    var body: some View {
        VStack(alignment: .leading, spacing: size == .large ? 7 : 4) {
            if showHeading { heading }
            if let snapshot = state.snapshot {
                let rows = RunningJob.hierarchy(snapshot.running)
                let writeMax = size == .large ? snapshot.running.lazy.compactMap(\.diskWriteBytes).max() ?? 0 : 0
                switch size {
                case .small:
                    account(snapshot)
                    queue(snapshot)
                    runningList(rows, writeMax: writeMax)
                    section("Scheduled", icon: "calendar") { scheduled(snapshot) }
                case .medium, .large:
                    HStack(alignment: .top, spacing: size == .large ? 14 : 8) {
                        VStack(alignment: .leading, spacing: size == .large ? 9 : 3) {
                            account(snapshot)
                            if size == .large { Divider() }
                            PanelStorage(state: state, snapshot: snapshot, full: size == .large, compact: size == .medium)
                            if size == .large {
                                section("Trends", icon: "waveform") {
                                    ResourceTrends(samples: state.resourceHistory ?? [], interval: state.settings.interval)
                                }
                                section("Queue", icon: "chart.bar.xaxis") { queue(snapshot) }
                                section("Failures · 24h", icon: "exclamationmark.triangle") {
                                    Text("\(snapshot.failures.count) jobs")
                                        .foregroundStyle(snapshot.failures.isEmpty ? Color.secondary : .red)
                                }
                            } else {
                                queue(snapshot)
                                failures(snapshot)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: size == .large ? 6 : 3) {
                            runningList(rows, writeMax: writeMax)
                            section("Scheduled", icon: "calendar") { scheduled(snapshot) }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            } else {
                Text(state.error ?? (state.settings.host.isEmpty
                     ? "Open Slurm Monitor to connect a cluster." : "Waiting for the first cluster reading."))
                    .foregroundStyle(state.error == nil ? Color.secondary : .yellow)
                    .lineLimit(size == .small ? 4 : nil)
            }
        }
        .font(.system(size: size == .large ? 11 : 10))
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Label("SLURM MONITOR", systemImage: "server.rack")
                    .fontWeight(.bold).tracking(0.5).foregroundStyle(monitorAccent)
                if size != .small {
                    Spacer(minLength: 3)
                    MonitorStatus(state: state, now: now)
                }
            }
            if let snapshot = state.snapshot {
                Text("\(snapshot.user)@\(snapshot.host) / \(snapshot.association.account)")
                    .lineLimit(1).truncationMode(.middle).fontWeight(.medium)
            } else if !state.settings.host.isEmpty {
                Text(state.settings.host).lineLimit(1).truncationMode(.middle)
            }
            if size == .small { MonitorStatus(state: state, now: now) }
        }
    }

    private func account(_ snapshot: Snapshot) -> some View {
        section(size == .medium ? "Account limits" : "Account limits and use", icon: "gauge.with.dots.needle.50percent") {
            AccountMeters(snapshot: snapshot, compactLabels: size != .large)
        }
    }

    private func queue(_ snapshot: Snapshot) -> some View {
        Text("\(snapshot.running.count) running · \(snapshot.pending.count) pending")
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.9)
    }

    private func failures(_ snapshot: Snapshot) -> some View {
        Text("\(snapshot.failures.count) failed · 24h")
            .foregroundStyle(snapshot.failures.isEmpty ? Color.secondary : .red)
            .lineLimit(1)
    }

    private func scheduled(_ snapshot: Snapshot) -> some View {
        let failed = snapshot.schedules.lazy.filter(\.lastRunFailed).count
        return VStack(alignment: .leading, spacing: 2) {
            if snapshot.schedules.isEmpty {
                Text("No scheduled jobs").foregroundStyle(.secondary)
            } else {
                ForEach(snapshot.schedules.prefix(size == .large ? 3 : 1).indices, id: \.self) { i in
                    let job = snapshot.schedules[i]
                    Text(job.command).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(job.lastRunFailed ? Color.red : .primary)
                        .help("\(job.expression) · \(job.command)")
                }
                if failed > 0 { Text("\(failed) / \(snapshot.schedules.count) failed") }
            }
        }
        .foregroundStyle(failed == 0 ? Color.secondary : .red)
    }

    @ViewBuilder
    private func runningList(_ rows: [RunningJobRow], writeMax: Double) -> some View {
        if scrollJobs {
            ScrollView { running(rows, writeMax: writeMax).padding(.trailing, 5) }
                .scrollIndicators(.visible)
        } else if size == .small {
            running(rows, writeMax: writeMax, limit: 1)
        } else {
            ViewThatFits(in: .vertical) {
                running(rows, writeMax: writeMax, limit: 3).fixedSize(horizontal: false, vertical: true)
                running(rows, writeMax: writeMax, limit: 2).fixedSize(horizontal: false, vertical: true)
                running(rows, writeMax: writeMax, limit: 1)
            }
            Spacer(minLength: 0)
        }
    }

    private func running(_ rows: [RunningJobRow], writeMax: Double, limit: Int? = nil) -> some View {
        let visible = rows.prefix(limit ?? rows.count)
        return queueSection("Running", icon: "play.circle", count: rows.count, shown: visible.count) {
            if rows.isEmpty {
                Text("No running jobs").foregroundStyle(.secondary)
            } else {
                ForEach(visible, id: \.id) { row in
                    RunningJobCell(job: row.job, writeMax: writeMax, compact: size != .large)
                        .runningJobBranch(row)
                }
            }
        }
    }

    private func queueSection<Content: View>(_ title: String, icon: String, count: Int, shown: Int,
                                             @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: size == .large ? 4 : 2) {
            HStack(spacing: 3) {
                Label("\(title) · \(count)", systemImage: icon).fontWeight(.semibold).foregroundStyle(monitorAccent)
                if count > shown {
                    Spacer(minLength: 0)
                    Text("+\(count - shown)").foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            content()
        }
    }

    private func section<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: size == .large ? 4 : 2) {
            Label(title, systemImage: icon).fontWeight(.semibold).foregroundStyle(monitorAccent).lineLimit(1)
            content()
        }
    }
}

extension View {
    @ViewBuilder
    func runningJobBranch(_ row: RunningJobRow) -> some View {
        if row.depth > 0, let parentID = row.job.parentID {
            let relationship = "Inferred parent: job #\(parentID)"
            HStack(alignment: .top, spacing: 3) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9)).foregroundStyle(.secondary)
                    .padding(.top, 4)
                    .accessibilityLabel(relationship)
                    .help(relationship)
                self
            }
            .padding(.leading, CGFloat(min(row.depth - 1, 3)) * 5)
        } else {
            self
        }
    }
}

// Fit the same panel to WidgetKit's fixed canvas; do not maintain a second set of cards.
struct PanelWidgetCanvas: View {
    let state: MonitorState
    let now: Date
    let size: PanelOverviewSize

    var body: some View {
        GeometryReader { proxy in
            let width: CGFloat = switch size {
            case .small: 240
            case .medium: 425
            case .large: 480
            }
            let scale = min(1, proxy.size.width / width)
            if scale > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    PanelOverview(state: state, now: now, size: size)
                    Spacer(minLength: 0)
                    if size != .small && !state.settings.host.isEmpty {
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .font(.system(size: 11)).foregroundStyle(monitorTint)
                    }
                }
                .padding(size == .large ? 14 : 9)
                .frame(width: proxy.size.width / scale, height: proxy.size.height / scale, alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
            }
        }
    }
}

private struct PanelStorage: View {
    let state: MonitorState
    let snapshot: Snapshot
    let full: Bool
    let compact: Bool

    var body: some View {
        let paths = state.settings.storagePaths.isEmpty ? snapshot.availablePaths : state.settings.storagePaths
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Label("Storage", systemImage: "internaldrive").fontWeight(.semibold).foregroundStyle(monitorAccent)
                if compact, let diagnostic = state.storageError {
                    Spacer(minLength: 0)
                    Text(diagnostic.localizedCaseInsensitiveContains("timed out") ? "Timed out" : "Read error")
                        .foregroundStyle(.yellow).help(diagnostic).accessibilityLabel(diagnostic)
                } else if compact, let date = state.storageMeasured {
                    Spacer(minLength: 0)
                    Text("\(date, style: .relative) ago").foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityLabel(Text("Last storage read \(date, style: .relative) ago"))
                }
            }
            if full { Text("Warn \(state.settings.warnTB.formatted()) TB · cap \(state.settings.capTB.formatted()) TB").foregroundStyle(.secondary) }
            if full {
                ForEach(paths, id: \.self) { path in reading(path) }
            } else if let path = paths.first(where: { path in state.storage.contains { $0.path == path } }) ?? paths.first {
                reading(path)
            }
            if paths.isEmpty { Text("No storage paths").foregroundStyle(.secondary) }
            if !compact, let diagnostic = state.storageError {
                Text(diagnostic).lineLimit(full ? nil : 1).truncationMode(.middle).foregroundStyle(.yellow).help(diagnostic)
            } else if !compact, let date = state.storageMeasured {
                Text("Last read \(date, style: .relative) ago").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func reading(_ path: String) -> some View {
        if let measurement = state.storage.first(where: { $0.path == path }) {
            let tb = measurement.bytes / 1e12
            let cap = state.settings.capTB
            Meter(name: path, value: "\(tb.formatted(.number.precision(.fractionLength(0...2)))) TB",
                  ratio: cap > 0 ? tb / cap : nil,
                  barColor: tb >= cap ? .red : tb >= state.settings.warnTB ? .yellow : monitorTint)
                .help(path)
        } else if state.storageError == nil || full {
            Text("\(path) · Not measured").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }
}
