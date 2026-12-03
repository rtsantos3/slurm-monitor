import SwiftUI

enum PanelOverviewSize { case small, medium, large }

struct PanelOverview: View {
    let state: MonitorState
    let now: Date
    let size: PanelOverviewSize
    var scrollJobs = false
    var showHeading = true
    var isWidget = false

    var body: some View {
        VStack(alignment: .leading, spacing: size == .large ? 7 : 4) {
            if showHeading { heading }
            if let snapshot = state.snapshot {
                switch size {
                case .small:
                    if isWidget {
                        optionalWidgetDetail { account(snapshot) }
                    } else { account(snapshot) }
                    queue(snapshot)
                    if isWidget, let job = snapshot.running.first {
                        Text(job.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    } else if !isWidget { running(snapshot, limit: 1) }
                    section("Scheduled", icon: "calendar") { scheduled(snapshot) }
                case .medium, .large:
                    HStack(alignment: .top, spacing: size == .large ? 14 : 8) {
                        VStack(alignment: .leading, spacing: size == .large ? (isWidget ? 5 : 9) : 3) {
                            account(snapshot)
                            if size == .large { Divider() }
                            if isWidget && size == .large {
                                PanelStorage(state: state, snapshot: snapshot, full: false, compact: true)
                            } else if isWidget {
                                optionalWidgetDetail {
                                    PanelStorage(state: state, snapshot: snapshot, full: false, compact: true)
                                }
                            } else {
                                PanelStorage(state: state, snapshot: snapshot, full: size == .large, compact: size == .medium)
                            }
                            if size == .large {
                                section("Trends", icon: "waveform") {
                                    ResourceTrends(samples: state.resourceHistory ?? [], interval: state.settings.interval,
                                                   labelSize: isWidget ? 12 : 10)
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
                            if scrollJobs {
                                ScrollView { running(snapshot).padding(.trailing, 5) }
                                    .scrollIndicators(.visible)
                            } else {
                                ViewThatFits(in: .vertical) {
                                    running(snapshot, limit: 3).fixedSize(horizontal: false, vertical: true)
                                    running(snapshot, limit: 2).fixedSize(horizontal: false, vertical: true)
                                    running(snapshot, limit: 1)
                                }
                                Spacer(minLength: 0)
                            }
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
        .font(.system(size: isWidget ? 13 : size == .large ? 11 : 10))
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // Give fixed widget space to the queue and schedule before optional details.
    private func optionalWidgetDetail<Detail: View>(@ViewBuilder _ detail: () -> Detail) -> some View {
        ViewThatFits(in: .vertical) {
            detail().fixedSize(horizontal: false, vertical: true)
            Color.clear.frame(height: 0)
        }
        .layoutPriority(-1)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Group {
                    if isWidget && size == .small { Text("SLURM MONITOR") }
                    else { Label("SLURM MONITOR", systemImage: "server.rack") }
                }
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
        section(size == .medium || isWidget ? "Account limits" : "Account limits and use", icon: "gauge.with.dots.needle.50percent") {
            AccountMeters(snapshot: snapshot, compactLabels: isWidget || size != .large)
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

    private func running(_ snapshot: Snapshot, limit: Int? = nil) -> some View {
        let jobs = snapshot.running
        let count = min(limit ?? jobs.count, jobs.count)
        let writeMax = size == .large ? jobs.lazy.compactMap(\.diskWriteBytes).max() ?? 0 : 0
        return queueSection("Running", icon: "play.circle", count: jobs.count, shown: count) {
            if jobs.isEmpty {
                Text("No running jobs").foregroundStyle(.secondary)
            } else {
                ForEach(jobs.prefix(count)) { job in
                    RunningJobCell(job: job, writeMax: writeMax, compact: size != .large)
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

// Use the shared dashboard cards at native widget scale.
struct PanelWidgetCanvas: View {
    let state: MonitorState
    let now: Date
    let size: PanelOverviewSize

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PanelOverview(state: state, now: now, size: size, isWidget: true)
            Spacer(minLength: 0)
            if size == .large && !state.settings.host.isEmpty {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .font(.system(size: 12)).foregroundStyle(monitorTint)
            }
        }
        .padding(size == .small ? 9 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
