import AppKit
import Foundation
import Observation

@MainActor @Observable
final class MonitorStore {
    let id: UUID
    private(set) var state: MonitorState
    private(set) var isRefreshing = false
    private(set) var isMeasuring = false
    private(set) var isWaitingForLogin = false
    var localError: String?
    @ObservationIgnored private let save: (MonitorState) throws -> Void

    @ObservationIgnored private var reportTask: Task<Void, Never>?
    @ObservationIgnored private var storageTask: Task<Void, Never>?
    @ObservationIgnored private var loginTask: Task<Void, Never>?
    @ObservationIgnored private var scheduledRefresh: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var needsLogin = false

    init(id: UUID, state: MonitorState, save: @escaping (MonitorState) throws -> Void) {
        self.id = id
        self.state = state
        self.save = save
    }

    var label: String {
        let settings = state.settings
        guard !settings.host.isEmpty else { return "Not connected" }
        let host = settings.user.isEmpty ? settings.host : "\(settings.user) · \(settings.host)"
        return settings.account.isEmpty ? host : "\(host) / \(settings.account)"
    }

    func start() {
        guard !started else { return }
        started = true
        refresh()
    }

    func stop() {
        started = false
        scheduledRefresh?.cancel()
        reportTask?.cancel()
        storageTask?.cancel()
        loginTask?.cancel()
        #if APP_STORE
        StoreSSH.disconnect(state.settings.host)
        #endif
    }

    private func scheduleNext() {
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        guard started, !needsLogin, !isWaitingForLogin, !isRefreshing, !state.settings.host.isEmpty else { return }
        let next = state.lastAttempt?.addingTimeInterval(Double(state.settings.interval)) ?? .now
        scheduledRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    func apply(_ settings: MonitorSettings) {
        let old = state.settings
        guard settings != old else { return }
        let connectionChanged = old.host != settings.host || old.user != settings.user || old.account != settings.account
        if connectionChanged {
            #if APP_STORE
            if old.host != settings.host { StoreSSH.disconnect(old.host) }
            #endif
            reportTask?.cancel()
            loginTask?.cancel()
            isRefreshing = false
            isWaitingForLogin = false
            needsLogin = false
            state = MonitorState(settings: settings)
        }
        if connectionChanged || old.storagePaths != settings.storagePaths {
            storageTask?.cancel()
            isMeasuring = false
            let keep = settings.storagePaths.isEmpty ? state.snapshot?.availablePaths ?? [] : settings.storagePaths
            state.storage.removeAll { !keep.contains($0.path) }
            if state.storage.isEmpty { state.storageMeasured = nil }
            state.storageError = nil
        }
        state.settings = settings
        persist()
        if connectionChanged || state.snapshot == nil {
            refresh()
        } else if let snapshot = state.snapshot {
            measureStorage(for: snapshot)
            scheduleNext()
        }
    }

    func refresh() {
        guard !isRefreshing, !state.settings.host.isEmpty else { return }
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        isRefreshing = true
        let settings = state.settings
        let startedAt = Date.now
        reportTask = Task {
            do {
                let report = try await Remote.report(settings)
                try Task.checkCancellation()
                var snapshot = try ReportParser.parse(report, settings: settings, now: startedAt)
                if let previous = state.snapshot {
                    let ids = Set(previous.failures.map(\.id))
                    for index in snapshot.failures.indices {
                        snapshot.failures[index].isNew = !ids.contains(snapshot.failures[index].id)
                    }
                }
                state.record(snapshot)
                state.error = nil
                needsLogin = false
                measureStorage(for: snapshot)
            } catch {
                guard !Task.isCancelled else { return }
                let message = error.localizedDescription
                let text = message.lowercased()
                needsLogin = text.contains("permission denied") || text.contains("host key verification failed")
                    || text.contains("authentication failed") || text.contains("too many authentication failures")
                state.error = message
            }
            state.lastAttempt = startedAt
            isRefreshing = false
            persist()
            scheduleNext()
        }
    }

    private func measureStorage(for snapshot: Snapshot) {
        guard !isMeasuring,
              state.storageAttempt.map({ Date.now.timeIntervalSince($0) >= 3600 }) ?? true else { return }
        var settings = state.settings
        settings.storagePaths = state.storageScanOrder(discovered: snapshot.availablePaths)
        guard !settings.storagePaths.isEmpty else { return }
        settings.user = snapshot.user
        isMeasuring = true
        state.storageAttempt = .now
        persist()
        storageTask = Task {
            defer { if !Task.isCancelled { isMeasuring = false; persist() } }
            do {
                let report = try await Remote.storage(settings)
                try Task.checkCancellation()
                let readings = ReportParser.storage(report)
                let errors = report.components(separatedBy: "@@SLURM_MONITOR storage-error\n").dropFirst()
                    .compactMap { $0.components(separatedBy: "@@SLURM_MONITOR ").first?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                state.storageError = errors.isEmpty ? nil : errors.joined(separator: "\n")
                if !readings.isEmpty {
                    state.recordStorage(readings, at: .now)
                } else if state.storageError == nil {
                    state.storageError = "No storage measurements returned. Check the configured paths."
                }
            } catch {
                guard !Task.isCancelled else { return }
                state.storageError = error.localizedDescription
            }
        }
    }

    func authenticate() {
        guard !isWaitingForLogin, !state.settings.host.isEmpty else { return }
        #if APP_STORE
        let settings = state.settings
        reportTask?.cancel()
        isRefreshing = false
        isWaitingForLogin = true
        scheduleNext()
        loginTask = Task {
            do {
                try await Remote.authenticate(settings)
                try Task.checkCancellation()
                needsLogin = false
                isWaitingForLogin = false
                refresh()
            } catch {
                guard !Task.isCancelled else { return }
                isWaitingForLogin = false
                localError = error.localizedDescription
                scheduleNext()
            }
        }
        #else
        do {
            let settings = state.settings
            let command = try Remote.authenticationCommand(settings)
            let file = FileManager.default.temporaryDirectory.appending(path: "Slurm SSH \(UUID()).command")
            let data = Data("#!/bin/sh\n/bin/rm -f -- \"$0\"\n\(command)\n".utf8)
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                try FileManager.default.removeItem(at: file)
                localError = "Terminal is unavailable. Connect to this host with macOS SSH, then click Refresh."
                return
            }
            isWaitingForLogin = true
            scheduleNext()
            NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: .init()) { [weak self] _, error in
                guard let error else { return }
                let message = error.localizedDescription
                Task { @MainActor in
                    try? FileManager.default.removeItem(at: file)
                    self?.loginTask?.cancel()
                    self?.isWaitingForLogin = false
                    self?.localError = message
                    self?.scheduleNext()
                }
            }
            loginTask = Task {
                let deadline = Date.now.addingTimeInterval(300)
                while !Task.isCancelled, Date.now < deadline {
                    if await Remote.isConnected(settings) {
                        guard !Task.isCancelled else { return }
                        isWaitingForLogin = false
                        needsLogin = false
                        refresh()
                        return
                    }
                    try? await Task.sleep(for: .seconds(3))
                }
                guard !Task.isCancelled else { return }
                isWaitingForLogin = false
                scheduleNext()
            }
        } catch {
            localError = error.localizedDescription
        }
        #endif
    }

    private func persist() {
        do {
            try save(state)
        } catch {
            localError = "Could not save the widget snapshot: \(error.localizedDescription)"
        }
    }
}

#if !APP_STORE
func sshHosts() -> [String] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let ssh = home.appending(path: ".ssh", directoryHint: .isDirectory)
    var visited: Set<String> = []
    var hosts: Set<String> = []
    func read(_ url: URL) {
        let url = url.resolvingSymlinksInPath()
        guard visited.insert(url.path).inserted,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        for line in text.split(whereSeparator: \.isNewline) {
            let body = line.prefix(while: { $0 != "#" })
            let fields = body.split(whereSeparator: { $0.isWhitespace || $0 == "=" })
            guard let keyword = fields.first?.lowercased() else { continue }
            let values = fields.dropFirst().map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
            if keyword == "host" {
                hosts.formUnion(values.filter { !$0.isEmpty && $0.rangeOfCharacter(from: CharacterSet(charactersIn: "*?[]!")) == nil })
            } else if keyword == "include" {
                for value in values where !value.isEmpty {
                    let path = (value as NSString).expandingTildeInPath
                    let pattern = path.hasPrefix("/") ? path : ssh.appending(path: path).path
                    var matches = glob_t()
                    defer { globfree(&matches) }
                    if glob(pattern, 0, nil, &matches) == 0, let entries = matches.gl_pathv {
                        for index in 0..<Int(matches.gl_matchc) {
                            if let match = entries[index] { read(URL(fileURLWithPath: String(cString: match))) }
                        }
                    }
                }
            }
        }
    }
    read(ssh.appending(path: "config"))
    return hosts.sorted()
}
#endif
