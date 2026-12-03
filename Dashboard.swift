import SwiftUI

// Select the property wrapper on SDKs whose Command Line Tools omit the State macro plug-in.
typealias ValueState<Value> = State<Value>

enum DashboardTab: String, CaseIterable {
    case current = "Current", running = "Running", details = "Details", logs = "Logs", cron = "Cron"
}

struct Dashboard<ClusterActions: View>: View {
    let store: MonitorStore
    let size: PanelOverviewSize
    @Binding var tab: DashboardTab
    let openSettings: (() -> Void)?
    let openStorageSettings: (() -> Void)?
    let onClose: () -> Void
    #if APP_STORE
    var isOfflineExample = false
    #endif
    @ViewBuilder var clusterActions: () -> ClusterActions
    @ValueState private var failuresOnly = false
    @ValueState private var logJobID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = store.state.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.yellow).textSelection(.enabled)
            }
            if let snapshot = store.state.snapshot {
                switch tab {
                case .current:
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        PanelOverview(state: store.state, now: context.date, size: size, scrollJobs: true, showHeading: false)
                    }
                case .running:
                    queue(snapshot)
                case .details:
                    details(snapshot)
                case .logs:
                    #if APP_STORE
                    if isOfflineExample {
                        ContentUnavailableView("Logs unavailable offline", systemImage: "doc.text",
                                               description: Text("This example has no remote files. Connect your own cluster to read job logs."))
                    } else { logs(snapshot) }
                    #else
                    logs(snapshot)
                    #endif
                case .cron:
                    ScrollView { cron(snapshot.schedules, notice: snapshot.cronNotice) }
                }
            } else {
                ContentUnavailableView {
                    Label(store.state.settings.host.isEmpty ? "Connect to Slurm" : "No cluster snapshot", systemImage: "server.rack")
                } description: {
                    #if APP_STORE
                    Text(store.state.settings.host.isEmpty ? "Enter your cluster’s SSH connection details, or explore the offline example in Connection Settings." : "Refresh to try again, or choose SSH Login from Cluster Options to authenticate.")
                    #else
                    Text(store.state.settings.host.isEmpty ? "Use your macOS SSH configuration to connect to a cluster." : "Refresh to try again, or log in if SSH requires a password or MFA.")
                    #endif
                } actions: {
                    if let openSettings { Button("Connection Settings…", action: openSettings).buttonStyle(.borderedProminent) }
                }
            }
            controls
        }
        .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(.system(size: 11))
        .preferredColorScheme(.dark)
        .tint(monitorTint)
        .alert("Slurm Monitor", isPresented: Binding(get: { store.localError != nil }, set: { if !$0 { store.localError = nil } })) {
            Button("OK") { store.localError = nil }
        } message: { Text(store.localError ?? "") }
    }

    private func logs(_ snapshot: Snapshot) -> some View {
        LogsPanel(snapshot: snapshot, settings: store.state.settings, jobID: $logJobID)
            .onAppear {
                if logJobID == nil { logJobID = snapshot.running.first?.id ?? snapshot.failures.first?.jobID }
            }
    }

    private func details(_ snapshot: Snapshot) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 13) {
                if !failuresOnly {
                    panel("Account limits and use", icon: "gauge.with.dots.needle.50percent") {
                        AccountMeters(snapshot: snapshot)
                        if let limit = snapshot.association.jobLimit {
                            Meter(name: "JOBS", value: "\(snapshot.running.count) / \(limit)",
                                  ratio: limit > 0 ? Double(snapshot.running.count) / Double(limit) : nil)
                        } else {
                            Text("\(snapshot.running.count) running · no configured job limit").foregroundStyle(.secondary)
                        }
                        Divider()
                        StorageUsage(store: store, openSettings: openStorageSettings)
                        Divider()
                        Label("Resource trends", systemImage: "waveform").foregroundStyle(monitorAccent)
                        ResourceTrends(samples: store.state.resourceHistory ?? [], interval: store.state.settings.interval)
                    }
                }
                failures(snapshot.failures)
                if !failuresOnly {
                    cron(snapshot.schedules, notice: snapshot.cronNotice)
                }
            }.padding(.vertical, 4)
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button { tab = .details } label: {
                if size == .large { Label("Dashboard", systemImage: "arrow.up.right.square") }
                else { Image(systemName: "arrow.up.right.square") }
            }.buttonStyle(.link).accessibilityLabel("Dashboard")
            Spacer(minLength: 2)
            Picker("Dashboard Tab", selection: $tab) {
                ForEach([DashboardTab.current, .running, .logs, .cron], id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            .disabled(store.state.snapshot == nil)

            if store.isWaitingForLogin {
                Text("Waiting for SSH login…").foregroundStyle(.yellow)
            } else if store.isRefreshing {
                ProgressView().accessibilityLabel("Refreshing")
            }
            Button("Refresh", systemImage: "arrow.clockwise") { store.refresh() }
                .buttonStyle(.link)
                .disabled(store.state.settings.host.isEmpty || store.isRefreshing)
                .keyboardShortcut("r")
            Menu {
                Button("SSH Login…") { store.authenticate() }
                    .disabled(store.state.settings.host.isEmpty || store.isWaitingForLogin)
                if let openSettings { Button("Edit Cluster…", action: openSettings).keyboardShortcut(",") }
                if tab == .details { Toggle("Failures only", isOn: $failuresOnly) }
                Divider()
                clusterActions()
            } label: {
                Label("Cluster Options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .help("Cluster Options")
            Button("Close Dashboard", systemImage: "xmark.circle", action: onClose)
                .labelStyle(.iconOnly).buttonStyle(.plain)
                .help("Close Dashboard").keyboardShortcut("w")
        }
        .controlSize(.small)
    }

    private func panel<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(title.uppercased(), systemImage: icon).fontWeight(.bold).foregroundStyle(monitorAccent)
                Divider().frame(height: 1)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }

    private func queue(_ snapshot: Snapshot) -> some View {
        let writeMax = snapshot.running.lazy.compactMap(\.diskWriteBytes).max() ?? 0
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                Label("Running jobs · \(snapshot.running.count)", systemImage: "play.circle")
                    .font(.headline).foregroundStyle(monitorAccent)
                if snapshot.running.isEmpty { empty("No running jobs") }
                ForEach(snapshot.running) { job in
                    runningRow(job, writeMax: writeMax)
                }
                Divider().padding(.vertical, 3)
                Label("Pending jobs · \(snapshot.pending.count)", systemImage: "clock")
                    .font(.headline).foregroundStyle(monitorAccent)
                if snapshot.pending.isEmpty { empty("No pending jobs") }
                ForEach(snapshot.pending) { job in
                    VStack(alignment: .leading, spacing: 5) {
                        jobTitle(job.name, detail: "#\(job.id) · \(job.cpus) CPUs · \(gib(job.memoryBytes))")
                        Text("\(job.reason)  ·  expected start \(job.start ?? "unknown")")
                            .foregroundStyle(.secondary)
                    }
                    .jobCellSurface()
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func runningRow(_ job: RunningJob, writeMax: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                jobTitle(job.name, detail: "#\(job.id) · \(job.cpus) CPUs · \(minuteLabel(job.elapsedMinutes))")
                logButton(job.id)
            }
            Text("\(job.partition)  /  \(job.node)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            let stats = job.cpuTime.map { "  ·  avg CPU \($0)" } ?? ""
            Meter(name: "Peak RAM / allocated" + stats, value: "\(gib(job.peakBytes)) / \(gib(job.memoryBytes))",
                  ratio: job.memoryFraction)
            DiskWriteMeter(job: job, reference: writeMax)
        }
        .jobCellSurface()
    }

    private func failures(_ jobs: [Failure]) -> some View {
        panel("Recent failures · \(jobs.count) in 24h", icon: "exclamationmark.triangle") {
            if jobs.isEmpty { empty("No failures in the last 24 hours") }
            ForEach(jobs) { failure in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        jobTitle(failure.name, detail: "#\(failure.jobID) · \(failure.state) · exit \(failure.exitCode)")
                            .foregroundStyle(.red)
                        logButton(failure.jobID)
                    }
                    HStack(spacing: 8) {
                        if failure.isNew { Text("NEW").foregroundStyle(.yellow).fontWeight(.bold) }
                        Text(failure.end).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 2)
            }
        }
    }

    private func logButton(_ id: String) -> some View {
        Button {
            logJobID = id
            tab = .logs
        } label: { Image(systemName: "doc.text") }
        .accessibilityLabel("Open log for job \(id)")
        .help("Open job log")
    }

    private func cron(_ schedules: [Schedule], notice: String?) -> some View {
        panel("Scheduled jobs · \(schedules.count)", icon: "calendar") {
            CronRows(schedules: schedules, notice: notice)
        }
    }

    private func empty(_ message: String) -> some View { Text(message).foregroundStyle(.secondary) }

    private func jobTitle(_ title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(detail)")
    }
}

struct StorageUsage: View {
    let store: MonitorStore
    let openSettings: (() -> Void)?

    var body: some View {
        let state = store.state
        let paths = state.settings.storagePaths.isEmpty ? state.snapshot?.availablePaths ?? [] : state.settings.storagePaths
        HStack {
            Label("Storage", systemImage: "internaldrive").foregroundStyle(monitorAccent)
            Spacer(minLength: 0)
            if let openSettings {
                Button("Storage Settings…", action: openSettings)
                    .buttonStyle(.link)
                    .accessibilityLabel("Storage Settings")
                    .help("Change storage paths, warning, and cap")
            }
        }
        Text("Warn \(state.settings.warnTB.formatted()) TB · cap \(state.settings.capTB.formatted()) TB")
            .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        if store.isMeasuring {
            Text("Measuring…").foregroundStyle(.secondary)
        } else if paths.isEmpty {
            Text("No storage paths configured").foregroundStyle(.secondary)
        }
        if let time = state.storageMeasured { Text("Measured \(time, style: .relative) ago").foregroundStyle(.secondary) }
        if let error = state.storageError { Text(error).foregroundStyle(.yellow).textSelection(.enabled) }
        ForEach(paths, id: \.self) { path in
            if let reading = state.storage.first(where: { $0.path == path }) {
                let tb = reading.bytes / 1e12
                let intensity = tb >= state.settings.capTB ? 0.9 : tb >= state.settings.warnTB ? 0.7 : 0
                Meter(name: path, value: "\(tb.formatted(.number.precision(.fractionLength(0...2)))) TB",
                      ratio: tb / state.settings.capTB, barColor: levelColor(intensity))
                    .help(path)
            } else {
                let error = state.storageError?.split(whereSeparator: \.isNewline).first { $0.hasPrefix(path + ": ") }
                let status = error.map { $0.hasSuffix("measurement timed out.") ? "Timed out" : "Unavailable" } ?? "Not measured"
                Text("\(path) · \(status)")
                    .foregroundStyle(error == nil ? Color.secondary : .yellow)
                    .lineLimit(1).truncationMode(.middle).help(error.map(String.init) ?? path)
            }
        }
    }
}

struct CronRows: View {
    let schedules: [Schedule]
    let notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if schedules.isEmpty { Text("No recurring jobs found").foregroundStyle(.secondary) }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            ForEach(schedules.indices, id: \.self) { index in
                let schedule = schedules[index]
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(schedule.command).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(schedule.lastRunFailed ? Color.red : .primary)
                            .help(schedule.command)
                        Spacer(minLength: 0)
                        Text(schedule.source + (schedule.jobID.map { " #\($0)" } ?? ""))
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text("\(schedule.expression)  ·  next \(schedule.nextRun ?? "unknown")\(schedule.restarts.map { "  ·  \($0) restarts" } ?? "")")
                        .foregroundStyle(.secondary)
                    if let stdout = schedule.stdout {
                        Text("stdout: \(stdout)").foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if schedule.recent.isEmpty && schedule.source == "scrontab" {
                        Text("No recorded runs").foregroundStyle(.secondary)
                    }
                    ForEach(schedule.recent.indices, id: \.self) { index in
                        let run = schedule.recent[index]
                        Text("\(run.end)  ·  \(run.state)  ·  exit \(run.exitCode)\(run.failed ? " · Failed" : "")")
                            .foregroundStyle(run.failed ? Color.red : .secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SetupView: View {
    let title: String
    let defaults: [String]
    let storageOnly: Bool
    let save: (MonitorSettings) -> Bool
    @Environment(\.dismiss) private var dismiss
    @ValueState private var draft: MonitorSettings
    @ValueState private var paths: String
    @ValueState private var refreshMinutes: Double
    @ValueState private var saveFailed = false
    #if APP_STORE
    private let exploreExample: (() -> Void)?
    @ValueState private var hasSSHFolder: Bool
    @ValueState private var sshFolderError: String?
    @ValueState private var resetTrust = false
    @ValueState private var aliases: [String]
    #else
    private let aliases: [String]
    #endif

    init(title: String, settings: MonitorSettings, defaults: [String] = [], storageOnly: Bool = false,
         exploreExample: (() -> Void)? = nil, save: @escaping (MonitorSettings) -> Bool) {
        self.title = title
        self.defaults = defaults
        self.storageOnly = storageOnly
        #if APP_STORE
        self.exploreExample = exploreExample
        _hasSSHFolder = State(initialValue: StoreSSH.hasFolder)
        do {
            _aliases = State(initialValue: storageOnly ? [] : try StoreSSH.aliases())
            _sshFolderError = State(initialValue: nil)
        } catch {
            _aliases = State(initialValue: [])
            _sshFolderError = State(initialValue: error.localizedDescription)
        }
        #else
        aliases = storageOnly ? [] : sshHosts()
        #endif
        self.save = save
        _draft = State(initialValue: settings)
        _paths = State(initialValue: settings.storagePaths.joined(separator: "\n"))
        _refreshMinutes = State(initialValue: settings.intervalMinutes)
    }

    private var canConnect: Bool {
        !draft.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && MonitorSettings.intervalSeconds(forMinutes: refreshMinutes) != nil
            && draft.warnTB.isFinite && draft.capTB.isFinite && draft.warnTB > 0 && draft.capTB >= draft.warnTB
            && storagePaths.allSatisfy { $0.hasPrefix("/") }
    }

    private var storagePaths: [String] {
        var unique: Set<String> = []
        return paths.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && unique.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(title).font(.title2.bold())
            if !storageOnly {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Set up SSH").font(.headline)
                    #if APP_STORE
                    Text("Enter user@hostname for password or MFA login. Save, then choose SSH Login… in Cluster Options. Verify a new host’s fingerprint with your administrator before trusting it.")
                    Text("For aliases, keys or ProxyJump, choose a trusted SSH folder for all clusters. Use a simple config with Host, HostName, User, Port, ProxyJump and IdentityFile. Includes, commands, system agents and Keychain are not supported.")
                    HStack {
                        Button(hasSSHFolder ? "Change SSH Folder…" : "Choose SSH Folder…") {
                            do {
                                guard try StoreSSH.chooseFolder() else { return }
                                hasSSHFolder = true
                                aliases = try StoreSSH.aliases()
                                sshFolderError = nil
                            } catch { sshFolderError = error.localizedDescription }
                        }
                        if hasSSHFolder {
                            Button("Forget Folder") {
                                StoreSSH.forgetFolder()
                                aliases = []; hasSSHFolder = false; sshFolderError = nil
                            }
                        }
                        Button("Reset Host Trust…") { resetTrust = true }
                            .confirmationDialog("Forget all verified SSH host keys?", isPresented: $resetTrust) {
                                Button("Disconnect and Forget All Host Keys", role: .destructive) {
                                    do { try StoreSSH.forgetTrustedKeys(); sshFolderError = nil }
                                    catch { sshFolderError = error.localizedDescription }
                                }
                            } message: {
                                Text("All SSH sessions will close. Verify each new fingerprint with your administrator before trusting it again.")
                            }
                    }
                    if let sshFolderError { Text(sshFolderError).foregroundStyle(.yellow) }
                    #else
                    Text("First connect in Terminal with `ssh user@login.example.org` or `ssh my-cluster`. Verify a new host fingerprint with your cluster administrator before accepting it. For a custom port or jump host, use an alias from `~/.ssh/config`.")
                    Text("Set up a cluster").font(.headline)
                    Text("Enter the same SSH destination below. Leave Cluster user and Slurm account blank to detect them. Select Save & Connect. If the dashboard asks for authentication, select SSH Login… and complete the prompts in Terminal.")
                    #endif
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Form {
                if !storageOnly {
                    HStack {
                        TextField("SSH destination", text: $draft.host, prompt: Text("SSH alias or user@hostname"))
                        if !aliases.isEmpty {
                            Menu("SSH Hosts") {
                                ForEach(aliases, id: \.self) { alias in Button(alias) { draft.host = alias } }
                            }.fixedSize()
                        }
                    }
                    TextField("Cluster user", text: $draft.user, prompt: Text("Automatic (remote whoami)"))
                    TextField("Slurm account", text: $draft.account, prompt: Text("Automatic"))
                    TextField("Refresh interval (minutes)", value: $refreshMinutes, format: .number)
                }
                TextField("Storage warning (TB)", value: $draft.warnTB, format: .number)
                TextField("Storage cap (TB)", value: $draft.capTB, format: .number)
                LabeledContent("Storage paths") {
                    TextEditor(text: $paths).frame(height: 52).accessibilityLabel("Storage paths, one per line")
                        .border(.white.opacity(0.16))
                }
                if paths.isEmpty, !defaults.isEmpty {
                    Text(defaults.joined(separator: "\n")).foregroundStyle(.secondary)
                }
            }.formStyle(.columns)
            Text(storageOnly
                 ? "Enter one absolute path on the cluster per line. Leave blank to discover work and group paths. New paths appear immediately; usage is measured on the next storage scan."
                 : "Enter one absolute cluster path per line, or leave the storage paths blank to discover work and group paths.")
                .foregroundStyle(.secondary)
            if saveFailed { Text("Could not save this cluster.").foregroundStyle(.yellow) }
            HStack {
                #if APP_STORE
                if let exploreExample, !storageOnly { Button("Explore Offline Example", action: exploreExample) }
                #endif
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(storageOnly ? "Save" : "Save & Connect") {
                    guard let interval = MonitorSettings.intervalSeconds(forMinutes: refreshMinutes) else { return }
                    draft.interval = interval
                    draft.host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.user = draft.user.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.account = draft.account.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.storagePaths = storagePaths
                    if save(draft) { dismiss() } else { saveFailed = true }
                }.keyboardShortcut(.defaultAction).disabled(!canConnect)
            }
        }.frame(width: 480).padding(22)
    }
}
