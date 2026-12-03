import Darwin
import Foundation
#if APP_STORE
import Security
#endif

struct ClusterIndex: Codable, Equatable, Sendable {
    static let original = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    var ids = [original]
    var selected = original

    mutating func add(_ id: UUID) {
        ids.append(id)
        selected = id
    }

    mutating func remove(_ id: UUID) {
        guard ids.count > 1, ids.contains(id) else { return }
        ids.removeAll { $0 == id }
        if selected == id { selected = ids[0] }
    }

    fileprivate func validated() throws -> Self {
        let unique = Set(ids)
        guard unique.count == ids.count, unique.contains(selected) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return self
    }
}

struct ClusterFiles: Sendable {
    #if APP_STORE
    static var live: Self { get throws { try appGroup(in: .main) } }

    static func appGroup(in bundle: Bundle?) throws -> Self {
        guard let id = bundle?.infoDictionary?["SlurmAppGroup"] as? String, !id.isEmpty, !id.contains("$") else {
            throw GroupError.configuration
        }
        // On macOS even an unentitled process can receive a non-nil container URL.
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
              groups.contains(id) else { throw GroupError.entitlement }
        let manager = FileManager.default
        guard let root = manager.containerURL(forSecurityApplicationGroupIdentifier: id),
              (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              manager.isReadableFile(atPath: root.path) else { throw GroupError.unavailable }
        return Self(directory: root.appending(path: "Library/Application Support/Slurm Monitor", directoryHint: .isDirectory))
    }

    private enum GroupError: String, LocalizedError {
        case configuration = "The SlurmAppGroup setting is missing or unresolved."
        case entitlement = "This executable is not signed for the configured App Group."
        case unavailable = "macOS could not open the shared App Group container."

        var errorDescription: String? {
            "\(rawValue) Reinstall Slurm Monitor from the Mac App Store. For a custom build, check the App Group signing settings."
        }
    }
    #else
    static let live: Self = {
        // The extension's Foundation home directory can point into its sandbox.
        let home = getpwuid(getuid()).map { URL(fileURLWithPath: String(cString: $0.pointee.pw_dir), isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        return Self(directory: home.appending(path: "Library/Application Support/Slurm Monitor", directoryHint: .isDirectory))
    }()
    #endif

    let directory: URL
    private var indexFile: URL { directory.appending(path: "profiles.json") }
    private var legacy: URL { directory.appending(path: "state.json") }

    private func snapshotFile(_ id: UUID) -> URL {
        directory.appending(path: "Profiles", directoryHint: .isDirectory).appending(path: id.uuidString + ".json")
    }

    func open() throws -> ClusterIndex {
        if let index = try loadIndex() { return index }
        let index = ClusterIndex()
        let state = try load(MonitorState.self, from: legacy) ?? MonitorState()
        try write(state, for: index.selected)
        try write(index)
        return index
    }

    func read(_ id: UUID) throws -> MonitorState {
        try load(MonitorState.self, from: snapshotFile(id)) ?? MonitorState()
    }

    func widget() throws -> (id: UUID?, state: MonitorState) {
        if let index = try loadIndex() {
            return (index.selected, try read(index.selected))
        }
        return (ClusterIndex.original, try load(MonitorState.self, from: legacy) ?? MonitorState())
    }

    func write(_ state: MonitorState, for id: UUID) throws {
        try save(state, to: snapshotFile(id))
    }

    func write(_ index: ClusterIndex) throws {
        try save(index.validated(), to: indexFile)
    }

    func discardSnapshot(_ id: UUID) throws {
        do { try FileManager.default.removeItem(at: snapshotFile(id)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    func loadIndex() throws -> ClusterIndex? {
        try load(ClusterIndex.self, from: indexFile)?.validated()
    }

    private func load<T: Decodable>(_ type: T.Type, from file: URL) throws -> T? {
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func save<T: Encodable>(_ value: T, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
}

let monitorWidgetKind = "SlurmMonitorDesktop"

enum MonitorLink {
    enum Destination: String {
        case monitor, dashboard, running, logs, cron, refresh
    }

    static func dashboard(_ id: UUID?) -> URL { url(.dashboard, id) }
    static func running(_ id: UUID?) -> URL { url(.running, id) }
    static func logs(_ id: UUID?) -> URL { url(.logs, id) }
    static func cron(_ id: UUID?) -> URL { url(.cron, id) }
    static func refresh(_ id: UUID?) -> URL { url(.refresh, id) }

    private static func url(_ destination: Destination, _ id: UUID?) -> URL {
        var url = URLComponents()
        url.scheme = "slurm-monitor"
        url.host = destination.rawValue
        if let id { url.queryItems = [URLQueryItem(name: "cluster", value: id.uuidString)] }
        return url.url!
    }

    static func destination(of url: URL) -> Destination? {
        guard url.scheme == "slurm-monitor", let host = url.host else { return nil }
        return Destination(rawValue: host)
    }

    static func cluster(in url: URL) -> UUID? {
        guard destination(of: url) != nil,
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "cluster" })?.value
        else { return nil }
        return UUID(uuidString: value)
    }
}
