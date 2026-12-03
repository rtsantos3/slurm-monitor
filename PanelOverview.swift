import SwiftUI

enum PanelOverviewSize { case small, medium, large }

struct PanelOverview: View {
    let state: MonitorState
    let now: Date
    let size: PanelOverviewSize
    // Widgets have a fixed canvas. The full panel scrolls the entire queue.
    var jobLimit: Int? = 2
    var queueURL: URL? = nil
    var showHeading = true

    private var full: Bool { size == .large && jobLimit == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: size == .large ? 7 : 4) {
            if showHeading { heading }
            if let snapshot = state.snapshot {
                switch size {
                case .small:
                    account(snapshot)
                    queue(snapshot)
                    failures(snapshot)
                case .medium, .large:
                    HStack(alignment: .top, spacing: full ? 14 : size == .large ? 10 : 8) {
                        VStack(alignment: .leading, spacing: full ? 9 : size == .large ? 6 : 3) {
                            account(snapshot)
                            if full { Divider() }
                            PanelStorage(state: state, snapshot: snapshot, full: full, compact: size == .medium)
                            if size == .large {
                                section("Trends", icon: "waveform") {
                                    ResourceTrends(samples: state.resourceHistory ?? [], interval: state.settings.interval)
                                }
                                section("Queue", icon: "chart.bar.xaxis") { queue(snapshot) }
                                section("Failures · 24h", icon: "exclamationmark.triangle") {
                                    Text("\(snapshot.failures.count) jobs")
                                        .foregroundStyle(snapshot.failures.isEmpty ? Color.secondary : .red)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        if !full { Divider() }
                        VStack(alignment: .leading, spacing: size == .large ? 6 : 3) {
                            if full {
                                ScrollView {
                                    running(snapshot).padding(.trailing, 5)
                                }
                                .scrollIndicators(.visible)
                            } else {
                                running(snapshot)
                                pending(snapshot)
                            }
                            if size == .medium {
                                HStack(spacing: 5) {
                                    failures(snapshot)
                                    Spacer(minLength: 0)
                                    scheduled(snapshot)
                                }
                            } else {
                                section("Scheduled", icon: "calendar") { scheduled(snapshot) }
                            }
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
            AccountMeters(snapshot: snapshot, compactLabels: !full)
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
            if size == .medium {
                Label("\(snapshot.schedules.count)", systemImage: "calendar")
                    .accessibilityLabel("\(snapshot.schedules.count) scheduled, \(failed) failed")
            } else {
                Text(failed == 0 ? "\(snapshot.schedules.count) jobs" : "\(failed) / \(snapshot.schedules.count) failed")
                if !full, let notice = snapshot.cronNotice { Text(notice).foregroundStyle(.secondary).lineLimit(2) }
            }
        }
        .foregroundStyle(failed == 0 ? Color.secondary : .red)
    }

    private func running(_ snapshot: Snapshot) -> some View {
        let jobs = snapshot.running
        let count = full ? jobs.count : min(size == .medium || !snapshot.pending.isEmpty ? 1 : jobLimit ?? jobs.count, jobs.count)
        let writeMax = size == .medium ? 0 : jobs.lazy.compactMap(\.diskWriteBytes).max() ?? 0
        return queueSection("Running", icon: "play.circle", count: jobs.count, shown: count) {
            if jobs.isEmpty {
                Text("No running jobs").foregroundStyle(.secondary)
            } else {
                ForEach(jobs.prefix(count)) { job in
                    RunningJobCell(job: job, writeMax: writeMax, compact: size == .medium)
                }
            }
        }
    }

    private func pending(_ snapshot: Snapshot) -> some View {
        let jobs = snapshot.pending
        let count = full ? jobs.count : min(size == .medium ? 1 : snapshot.running.isEmpty ? 4 : 2, jobs.count)
        return queueSection("Pending", icon: "hourglass", count: jobs.count, shown: count) {
            ForEach(jobs.prefix(count)) { job in
                if size == .medium {
                    HStack(spacing: 3) {
                        Text(job.name).lineLimit(1).truncationMode(.middle)
                        Text(job.reason).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(job.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Text(job.reason).foregroundStyle(.secondary).lineLimit(full ? nil : 1)
                        if full {
                            Text("#\(job.id) · \(job.cpus) CPU · \(gib(job.memoryBytes))")
                            if let start = job.start { Text("Start: \(start)") }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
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
                    if let queueURL {
                        Link("+\(count - shown) ↗", destination: queueURL)
                            .buttonStyle(.plain).foregroundStyle(monitorTint)
                            .accessibilityLabel("Open all \(count) \(title.lowercased()) jobs")
                    } else {
                        Text("+\(count - shown)").foregroundStyle(.secondary)
                    }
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
