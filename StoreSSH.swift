#if APP_STORE
import AppKit
import Darwin
import Foundation

// No OpenSSH invocation reads the selected config directly: Match exec, ProxyCommand,
// providers, forwarding, user sockets, includes and local commands must not cross this boundary.
@MainActor
enum StoreSSH {
    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }
    private static let bookmarkKey = "StoreSSHReadOnlyFolder"
    private struct SessionKey: Hashable { let destination: String; let route: [Hop] }
    private static var sessions: [SessionKey: Child] = [:]
    private static var active: [ObjectIdentifier: Child] = [:]
    private static var generation = 0

    static var hasFolder: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }

    static func chooseFolder() throws -> Bool {
        let panel = NSOpenPanel()
        panel.title = "Choose a trusted SSH configuration folder"
        panel.message = "Allow read-only access to config and SSH keys in this folder for all clusters. Hidden folders are shown."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        _ = try Profile(folder: url)
        let bookmark = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                            includingResourceValuesForKeys: nil, relativeTo: nil)
        stopAll()
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
        return true
    }

    static func forgetFolder() {
        stopAll()
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
    }

    static func forgetTrustedKeys() throws {
        stopAll()
        let file = try root().appending(path: "known_hosts")
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    static func disconnect(_ destination: String) {
        for (key, child) in sessions where key.destination == destination {
            child.stop()
            sessions.removeValue(forKey: key)
        }
    }

    static func stopAll() {
        generation &+= 1
        for child in active.values { child.stop() }
        active.removeAll()
        sessions.removeAll()
    }

    private static func withFolder<T>(_ body: (URL?) throws -> T) throws -> T {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return try body(nil) }
        var stale = false
        let folder: URL
        do {
            folder = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                             relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch { throw Failure(message: "Choose your SSH folder again in Connection Settings, or forget it to use a password host.") }
        guard folder.startAccessingSecurityScopedResource() else { throw Failure(message: "SSH folder access expired. Choose the folder again in Connection Settings.") }
        defer { folder.stopAccessingSecurityScopedResource() }
        if stale {
            let updated = try folder.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(updated, forKey: bookmarkKey)
        }
        return try body(folder)
    }

    static func aliases() throws -> [String] { try withFolder { try Profile(folder: $0).aliases } }

    private struct Hop: Hashable {
        var alias: String
        var host: String
        var user: String?
        var port: Int?
        var jump: String?
        var identities: [URL]
    }

    nonisolated private static func safe(_ text: String, extra: String = "") -> Bool {
        !text.isEmpty && !text.hasPrefix("-") && text.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || ".-_".utf8.contains($0) || extra.utf8.contains($0)
        }
    }

    // Validate every jump component before OpenSSH builds its internal shell command.
    nonisolated private static func alias(_ destination: String, jump: Bool) throws -> String {
        let invalid = Failure(message: "Enter a plain SSH alias or user@hostname. Set custom ports in the SSH folder's config.")
        let parts = destination.split(separator: "@", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.count == 1 || safe(String(parts[0])) else { throw invalid }
        var host = String(parts.last!)
        var port: String?
        if host.hasPrefix("["), let end = host.firstIndex(of: "]") {
            let tail = host[host.index(after: end)...]
            if !tail.isEmpty { guard jump, tail.hasPrefix(":") else { throw invalid }; port = String(tail.dropFirst()) }
            host = String(host[host.index(after: host.startIndex)..<end])
        } else if jump, host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") {
            port = String(host[host.index(after: colon)...]); host = String(host[..<colon])
        }
        if let port { guard let n = UInt16(port), n > 0, port.utf8.allSatisfy({ (48...57).contains($0) }) else { throw invalid } }
        guard safe(host, extra: ":") else { throw invalid }
        return host.lowercased()
    }

    private struct Profile {
        let folder: URL?
        var blocks: [(patterns: [String], values: [(String, String)])] = [(["*"], [])]
        var aliases: [String] {
            Set(blocks.flatMap(\.patterns).filter { StoreSSH.safe($0) }).sorted()
        }

        @MainActor init(folder: URL?) throws {
            self.folder = folder?.resolvingSymlinksInPath().standardizedFileURL
            guard let folder = self.folder else { return }
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  (info.st_uid == getuid() || info.st_uid == 0), info.st_mode & 0o022 == 0 else {
                throw Failure(message: "Choose an SSH folder owned by you or root, not writable by other users.")
            }
            let config = try Self.inside("config", folder: folder)
            guard FileManager.default.fileExists(atPath: config.path) else { return }
            let handle = try Self.openFile(config, key: false)
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: 512 * 1024 + 1) ?? Data()
            guard bytes.count <= 512 * 1024, let text = String(data: bytes, encoding: .utf8) else { throw Failure(message: "SSH config must be a UTF-8 file smaller than 512 KB.") }
            for (index, line) in text.components(separatedBy: .newlines).enumerated() {
                let error = Failure(message: "Unsupported SSH config at line \(index + 1). Choose a folder with a simple Host, HostName, Port, User, ProxyJump and IdentityFile configuration.")
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
                let name = trimmed.prefix { !$0.isWhitespace && $0 != "=" }.lowercased()
                var rest = trimmed.dropFirst(name.count).drop(while: \.isWhitespace)
                if rest.first == "=" { rest = rest.dropFirst().drop(while: \.isWhitespace) }
                var args: [String] = [], token = "", quote: Character?, escaped = false
                for char in rest {
                    if escaped { token.append(char); escaped = false }
                    else if char == "\\" { escaped = true }
                    else if let q = quote { if char == q { quote = nil } else { token.append(char) } }
                    else if char == "\"" || char == "'" { quote = char }
                    else if char == "#", token.isEmpty { break }
                    else if char.isWhitespace { if !token.isEmpty { args.append(token); token = "" } }
                    else { token.append(char) }
                }
                if !token.isEmpty { args.append(token) }
                guard !escaped, quote == nil, !args.isEmpty else { throw error }
                if name == "host" {
                    guard args.allSatisfy({ StoreSSH.safe($0, extra: "!*?:") }) else { throw error }
                    blocks.append((args, []))
                } else if ["hostname", "user", "port", "proxyjump", "identityfile"].contains(name) {
                    guard args.count == 1 else { throw error }
                    blocks[blocks.count - 1].values.append((name, args[0]))
                } else if !["identitiesonly", "addkeystoagent", "usekeychain", "serveraliveinterval", "serveralivecountmax", "forwardagent", "controlmaster", "controlpersist", "controlpath", "stricthostkeychecking", "userknownhostsfile", "globalknownhostsfile", "hashknownhosts", "ignoreunknown"].contains(name) { throw error }
            }
        }

        static func inside(_ path: String, folder: URL) throws -> URL {
            let url: URL
            if path.hasPrefix("/") { url = URL(fileURLWithPath: path) }
            else if path.hasPrefix("~/.ssh/") { url = folder.appending(path: String(path.dropFirst(7))) }
            else if !path.hasPrefix("~"), !path.contains("%"), !path.contains("$") { url = folder.appending(path: path) }
            else { throw Failure(message: "IdentityFile must name a file inside the selected folder, without expansions.") }
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(folder.path + "/") else { throw Failure(message: "SSH config and identity files must stay within the selected folder.") }
            return resolved
        }

        static func openFile(_ url: URL, key: Bool) throws -> FileHandle {
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw Failure(message: "Cannot open SSH file \(url.lastPathComponent). Check the selected folder and file permissions.") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  (info.st_uid == getuid() || info.st_uid == 0), info.st_mode & 0o022 == 0,
                  !key || (info.st_uid == getuid() && info.st_mode & 0o077 == 0 && info.st_size <= 1024 * 1024) else {
                throw Failure(message: key ? "SSH identities must be owner-only regular key files under 1 MB." : "SSH config must be a regular file owned by you or root, not writable by other users.")
            }
            return handle
        }

        @MainActor func route(_ destination: String) throws -> [Hop] {
            var hops: [Hop] = [], visiting: Set<String> = []
            func visit(_ name: String) throws {
                guard visiting.insert(name).inserted, visiting.count <= 16 else { throw Failure(message: "SSH jump route contains a cycle or too many hops.") }
                defer { visiting.remove(name) }
                if hops.contains(where: { $0.alias == name }) { return }
                var hop = Hop(alias: name, host: name, identities: [])
                var seen: Set<String> = []
                for (patterns, values) in blocks {
                    var match = false, excluded = false
                    for pattern in patterns {
                        let negative = pattern.hasPrefix("!")
                        if fnmatch((negative ? String(pattern.dropFirst()) : pattern).lowercased(), name, 0) == 0 {
                            if negative { excluded = true } else { match = true }
                        }
                    }
                    guard match, !excluded else { continue }
                    for (key, value) in values {
                        let first = seen.insert(key).inserted
                        guard first || key == "identityfile" else { continue }
                        switch key {
                        case "hostname": guard StoreSSH.safe(value, extra: ":") else { throw Failure(message: "Invalid SSH HostName.") }; hop.host = value
                        case "user": guard StoreSSH.safe(value) else { throw Failure(message: "Invalid SSH User.") }; hop.user = value
                        case "port": guard let port = UInt16(value), port > 0 else { throw Failure(message: "Invalid SSH Port.") }; hop.port = Int(port)
                        case "proxyjump": if value.lowercased() != "none" { hop.jump = value }
                        case "identityfile": if value.lowercased() != "none", let folder { hop.identities.append(try Self.inside(value, folder: folder)) }
                        default: break
                        }
                    }
                }
                if !seen.contains("identityfile"), let folder {
                    for key in ["id_ed25519", "id_ecdsa", "id_rsa"] {
                        let url = try Self.inside(key, folder: folder)
                        if FileManager.default.fileExists(atPath: url.path) { hop.identities.append(url) }
                    }
                }
                if let jump = hop.jump {
                    for part in jump.split(separator: ",", omittingEmptySubsequences: false) { try visit(StoreSSH.alias(String(part), jump: true)) }
                }
                guard hops.count < 16, hop.identities.count <= 16 else { throw Failure(message: "SSH profiles support at most 16 hops and 16 identities per host.") }
                hops.append(hop)
            }
            try visit(StoreSSH.alias(destination, jump: false))
            return hops
        }
    }

    // All children are registered before yielding. The pipe owners below also give
    // the login and temporary key agent an EOF-based lifetime if the app crashes.
    @MainActor private final class Child {
        let process = Process()
        let end: AsyncStream<Void>
        let diagnostics: FileHandle
        let output: FileHandle?
        var lease: Pipe?
        var cleanup: URL?
        var timedOut = false
        private var timer: Task<Void, Never>?
        private var sizeWatches: [DispatchSourceFileSystemObject] = []
        private var oversized = false

        init(_ executable: String, _ arguments: [String], at cwd: URL, environment: [String: String],
             input: FileHandle? = nil, hold: Bool = false, capture: Bool = false, timeout: Int) throws {
            func scratch() throws -> FileHandle {
                // Unlink immediately: neither diagnostics nor remote output survive a crash.
                var template = Array(cwd.appending(path: "io.XXXXXX").path.utf8CString)
                let fd = mkstemp(&template)
                guard fd >= 0 else { throw Failure(message: "Cannot create private SSH output.") }
                unlink(template)
                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
                return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            }
            diagnostics = try scratch()
            output = capture ? try scratch() : nil
            let stream = AsyncStream<Void>.makeStream()
            end = stream.stream
            process.terminationHandler = { _ in stream.continuation.finish() }
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.currentDirectoryURL = cwd
            process.environment = environment
            if hold { let pipe = Pipe(); lease = pipe; process.standardInput = pipe }
            else { process.standardInput = input ?? FileHandle.nullDevice }
            process.standardOutput = output ?? FileHandle.nullDevice
            process.standardError = diagnostics
            try process.run()
            active[ObjectIdentifier(self)] = self
            // A noisy remote command must not be able to fill the container. Watch
            // the live unlinked files, including stderr for long-lived login sessions.
            func limit(_ handle: FileHandle, to bytes: Int64) {
                let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: handle.fileDescriptor, eventMask: .extend, queue: .main)
                watch.setEventHandler { [weak self] in
                    var info = stat()
                    guard fstat(handle.fileDescriptor, &info) == 0, info.st_size > bytes else { return }
                    MainActor.assumeIsolated {
                        self?.oversized = true
                        self?.stop()
                    }
                }
                sizeWatches.append(watch)
                watch.resume()
            }
            limit(diagnostics, to: 1024 * 1024)
            if let output { limit(output, to: 32 * 1024 * 1024) }
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                self?.timedOut = true; self?.stop()
            }
        }

        func stop() {
            timer?.cancel(); timer = nil
            for watch in sizeWatches { watch.cancel() }
            sizeWatches.removeAll()
            if let lease { try? lease.fileHandleForWriting.close(); self.lease = nil }
            if process.isRunning {
                let pid = process.processIdentifier
                // Do not signal an inherited process group. Foundation normally makes a new one.
                _ = kill(getpgid(pid) == pid ? -pid : pid, SIGKILL)
            }
            active.removeValue(forKey: ObjectIdentifier(self))
            if let cleanup { try? FileManager.default.removeItem(at: cleanup); self.cleanup = nil }
        }

        func waitForExit() async throws {
            for await _ in end {}
            try Task.checkCancellation()
            if timedOut { throw Failure(message: "SSH operation timed out.") }
            if oversized { throw Failure(message: "SSH output exceeded the safety limit.") }
        }

        func diagnostic() throws -> String {
            let end = try diagnostics.seekToEnd()
            try diagnostics.seek(toOffset: end > 4096 ? end - 4096 : 0)
            return String(decoding: try diagnostics.read(upToCount: 4096) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func root() throws -> URL {
        let files = FileManager.default
        let root = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appending(path: "SSH", directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw Failure(message: "The app’s SSH directory is not private.")
        }
        let fd = open(root.appending(path: "known_hosts").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw Failure(message: "Cannot open the app’s private SSH trust file.") }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0 else {
            throw Failure(message: "The app’s SSH trust file is not a private regular file.")
        }
        return root
    }

    static func run(_ host: String, command: String?, script: URL?, timeout: Int) async throws -> (Int32, String) {
        let login = command == nil
        let epoch = generation
        let deadline = ContinuousClock.now + .seconds(timeout)
        func remaining() -> Int { max(1, Int(ContinuousClock.now.duration(to: deadline).components.seconds) + 1) }
        func check() throws {
            try Task.checkCancellation()
            guard generation == epoch else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw Failure(message: "SSH operation timed out.") }
        }
        try check()
        let route = try withFolder { try Profile(folder: $0).route(host) }
        // The literal destination matters: an explicit user@alias overrides the profile user.
        let key = SessionKey(destination: host, route: route)
        let root = try root()
        let tag = UUID().uuidString
        let work = root.appending(path: tag, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: work) } }
        var env = ["PATH": "/usr/bin:/bin", "SHELL": "/bin/sh", "LC_ALL": "C", "SSH_ASKPASS_REQUIRE": login ? "force" : "never"]
        if login {
            let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/SlurmAskpass")
            guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw Failure(message: "SlurmAskpass is missing. Reinstall Slurm Monitor.") }
            env["SSH_ASKPASS"] = helper.path
            env["SLURM_SSH_DESTINATION"] = host
        }
        var mux: String?
        if let master = sessions[key] {
            if master.process.isRunning, let directory = master.cleanup { mux = directory.lastPathComponent + "/mux" }
            else { master.stop(); sessions.removeValue(forKey: key) }
        }
        if login, mux != nil { return (0, "") }
        var agents: [Child] = []
        defer { for agent in agents { agent.stop() } }
        var config = """
        Host *
          BatchMode \(login ? "no" : "yes")
          StrictHostKeyChecking \(login ? "ask" : "yes")
          UserKnownHostsFile known_hosts
          GlobalKnownHostsFile /dev/null
          HashKnownHosts yes
          UpdateHostKeys no
          VerifyHostKeyDNS no
          ForwardAgent no
          ForwardX11 no
          PermitLocalCommand no
          RequestTTY no
          ControlPersist no
          ControlMaster no
          IdentityFile none
          ConnectionAttempts 1
          ConnectTimeout 12
          ServerAliveInterval 15
          ServerAliveCountMax 2
          NumberOfPasswordPrompts 1
          AddKeysToAgent no
          UseKeychain no
        """ + "\n"
        for (i, hop) in route.enumerated() {
            config += "Host \(hop.alias)\n HostName \(hop.host)\n"
            if let user = hop.user { config += " User \(user)\n" }
            if let port = hop.port { config += " Port \(port)\n" }
            if let jump = hop.jump { config += " ProxyJump \(jump)\n" }
            if mux == nil, !hop.identities.isEmpty {
                // Pass selected files as already-open stdin, never as copied private keys.
                // A child cannot be assumed to inherit the Powerbox grant. Keep each hop's
                // identities in its own memory-only agent, with no Keychain or agent forwarding.
                let socket = "\(tag)/a\(i)"
                let agent = try Child("/usr/bin/ssh-agent", ["-a", socket, "-t", "300", "-P", "none", "/bin/cat"], at: root, environment: env, hold: true, timeout: timeout)
                agents.append(agent)
                let startupDeadline = ContinuousClock.now + .seconds(5)
                while !FileManager.default.fileExists(atPath: root.appending(path: socket).path) {
                    try check()
                    guard agent.process.isRunning, ContinuousClock.now < startupDeadline else { throw Failure(message: "Could not start the app-private SSH key agent.") }
                    try await Task.sleep(for: .milliseconds(50))
                }
                var addEnv = env
                addEnv["SSH_AUTH_SOCK"] = socket
                addEnv["SLURM_SSH_DESTINATION"] = hop.alias
                if !login { addEnv["SSH_ASKPASS_REQUIRE"] = "force"; addEnv["SSH_ASKPASS"] = "/usr/bin/false" }
                for url in hop.identities {
                    try check()
                    addEnv["SLURM_SSH_IDENTITY"] = url.lastPathComponent
                    let add = try withFolder { folder -> Child in
                        guard let folder else { throw CancellationError() }
                        let file = try Profile.openFile(Profile.inside(url.path, folder: folder.resolvingSymlinksInPath().standardizedFileURL), key: true)
                        defer { try? file.close() }
                        return try Child("/usr/bin/ssh-add", ["-"], at: root, environment: addEnv, input: file, timeout: min(login ? 300 : 10, remaining()))
                    }
                    defer { add.stop() }
                    try await add.waitForExit(); try check()
                    if add.process.terminationStatus != 0, login { throw Failure(message: "Could not unlock \(url.lastPathComponent) for \(hop.alias). Login was canceled or the key is unsupported.") }
                }
                config += " IdentityAgent \(socket)\n"
            } else { config += " IdentityAgent none\n" }
        }
        try check()
        try Data(config.utf8).write(to: work.appending(path: "config"), options: .atomic)
        var args = ["-F", tag + "/config", "-T"]
        if login { args += ["-o", "ControlMaster=yes", "-S", tag + "/mux"] }
        else if let mux { args += ["-S", mux] }
        args += ["--", host, command ?? "exec cat >/dev/null"]
        let input = try script.map { try FileHandle(forReadingFrom: $0) }
        defer { try? input?.close() }
        let child = try Child("/usr/bin/ssh", args, at: root, environment: env, input: input, hold: login, capture: !login, timeout: login ? 8 * 3600 : remaining())
        defer { if !keep { child.stop() } }
        if login {
            while child.process.isRunning {
                try check()
                if FileManager.default.fileExists(atPath: work.appending(path: "mux").path) {
                    child.cleanup = work; keep = true
                    sessions[key]?.stop(); sessions[key] = child
                    Task { // Remove the master as soon as the session or its eight-hour lease ends.
                        for await _ in child.end {}
                        if sessions[key] === child { sessions.removeValue(forKey: key) }
                        child.stop()
                    }
                    return (0, "")
                }
                try await Task.sleep(for: .milliseconds(150))
            }
        } else { try await child.waitForExit() }
        try check()
        let status = child.process.terminationStatus
        if status == 0, let output = child.output {
            guard try output.seekToEnd() <= 32 * 1024 * 1024 else { throw Failure(message: "The SSH report exceeded 32 MB.") }
            try output.seek(toOffset: 0)
            return (status, String(decoding: try output.readToEnd() ?? Data(), as: UTF8.self))
        }
        return (login && status == 0 ? 255 : status, try child.diagnostic())
    }
}
#endif
