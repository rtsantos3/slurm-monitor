import Foundation

enum Remote {
    static func report(_ settings: MonitorSettings) async throws -> String {
        try await read("report", settings: settings, timeout: 45)
    }

    static func storage(_ settings: MonitorSettings) async throws -> String {
        // The remote helper measures one directory at a time, with its own timeout.
        try await read("storage", settings: settings, timeout: 21 * 60 * max(1, settings.storagePaths.count))
    }

    static func logs(_ settings: MonitorSettings, jobID: String) async throws -> String {
        try await read("logs", settings: settings, timeout: 20, arguments: [jobID])
    }

    #if APP_STORE
    static func authenticate(_ settings: MonitorSettings) async throws {
        let (status, text) = try await StoreSSH.run(settings.host, command: nil, script: nil, timeout: 300)
        guard status == 0 else { throw ReadError.connection(text) }
    }
    #else
    static func authenticationCommand(_ settings: MonitorSettings) throws -> String {
        (["/bin/bash"] + (try transport("login", settings: settings))).map(shellQuote).joined(separator: " ")
    }

    static func isConnected(_ settings: MonitorSettings) async -> Bool {
        guard let arguments = try? transport("check", settings: settings),
              let result = try? await execute(arguments, input: nil, timeout: 5) else { return false }
        return result.status == 0
    }
    #endif

    private static func read(_ mode: String, settings: MonitorSettings, timeout: Int, arguments extra: [String]? = nil) async throws -> String {
        let fields = [settings.user, settings.account] + (extra ?? settings.storagePaths)
        guard !fields.contains(where: { value in
            value.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
        }) else { throw ReadError.invalidSettings("User, account and storage paths cannot contain control characters.") }
        guard settings.storagePaths.allSatisfy({ $0.hasPrefix("/") }) else {
            throw ReadError.invalidSettings("Storage paths must be absolute paths on the cluster.")
        }
        let parameters = ([mode] + fields).map(shellQuote).joined(separator: " ")
        #if APP_STORE
        let command = "env BASH_ENV= ENV= bash --noprofile --norc -s -- " + parameters
        guard let input = Bundle.main.url(forResource: "cluster-read", withExtension: "sh") else { throw ReadError.missingScript }
        let (status, text) = try await StoreSSH.run(settings.host, command: command, script: input, timeout: timeout)
        let result = Exit(status: status, text: text)
        #else
        let command = "bash -s -- " + parameters
        let arguments = try transport("read", settings: settings)
        let input = URL(fileURLWithPath: arguments[0])
        let result = try await execute(arguments + [command], input: input, timeout: timeout)
        #endif
        switch result.status {
        case 0: return result.text
        case 255: throw ReadError.connection(result.text)
        default: throw ReadError.cluster(result.text, result.status)
        }
    }

    #if !APP_STORE
    private static func transport(_ mode: String, settings: MonitorSettings) throws -> [String] {
        let host = settings.host
        guard !host.isEmpty, !host.hasPrefix("-"),
              !host.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) ||
                  CharacterSet.controlCharacters.contains($0) }) else {
            throw ReadError.invalidSettings("Enter an SSH host alias or user@host without spaces.")
        }
        guard let script = Bundle.main.url(forResource: "cluster-read", withExtension: "sh") else {
            throw ReadError.missingScript
        }
        return [script.path, "ssh", host, mode]
    }
    #endif

    private static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private struct Exit {
        let status: Int32
        let text: String
    }

    #if !APP_STORE
    private static func execute(_ arguments: [String], input: URL?, timeout: Int) async throws -> Exit {
        try Task.checkCancellation()
        let result: Exit = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try run(arguments, input: input, timeout: timeout) })
            }
        }
        try Task.checkCancellation()
        return result
    }

    private static func run(_ arguments: [String], input: URL?, timeout: Int) throws -> Exit {
        // Files avoid pipe pressure and let us return even if a child inherited an open descriptor.
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("slurm-monitor-\(UUID().uuidString)")
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let stdout = directory.appendingPathComponent("stdout")
        let stderr = directory.appendingPathComponent("stderr")
        try Data().write(to: stdout)
        try Data().write(to: stderr)
        let output = try FileHandle(forWritingTo: stdout)
        let diagnostics = try FileHandle(forWritingTo: stderr)
        let script = try input.map { try FileHandle(forReadingFrom: $0) }
        defer {
            try? output.close()
            try? diagnostics.close()
            try? script?.close()
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = arguments
        process.standardInput = script ?? FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = diagnostics
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + .seconds(timeout)) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + .seconds(2)) == .timedOut, process.isRunning {
                _ = kill(process.processIdentifier, SIGKILL)
            }
            throw ReadError.timeout(timeout)
        }
        let status = process.terminationStatus
        if status == 0 {
            return Exit(status: status, text: String(decoding: try Data(contentsOf: stdout), as: UTF8.self))
        }
        let handle = try FileHandle(forReadingFrom: stderr)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if end > 4_096 { try handle.seek(toOffset: end - 4_096) }
        else { try handle.seek(toOffset: 0) }
        let detail = try handle.read(upToCount: 4_096) ?? Data()
        return Exit(status: status, text: String(decoding: detail, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }
    #endif

    private enum ReadError: LocalizedError {
        case missingScript
        case invalidSettings(String)
        case connection(String)
        case cluster(String, Int32)
        case timeout(Int)

        var errorDescription: String? {
            switch self {
            case .missingScript: "The app bundle is missing cluster-read.sh. Reinstall Slurm Monitor."
            case .invalidSettings(let message): message
            case .connection(let detail):
                #if APP_STORE
                "SSH could not connect. For a new host, password or MFA, choose SSH Login… in Cluster Options."
                    + (detail.isEmpty ? "" : "\n\(detail)")
                #else
                "SSH could not connect. If authentication is needed, sign in through Terminal from the app, then refresh."
                    + (detail.isEmpty ? "" : "\n\(detail)")
                #endif
            case .cluster(let detail, let status):
                detail.isEmpty ? "Cluster read failed (exit \(status))." : detail
            case .timeout(let seconds): "Cluster read timed out after \(seconds) seconds."
            }
        }
    }
}
