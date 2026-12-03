import Foundation

struct MonitorSettings: Codable, Equatable, Sendable {
    var host = ""
    var user = ""
    var account = ""
    var storagePaths: [String] = []
    var warnTB = 10.0
    var capTB = 20.0
    var interval = 120

    var intervalMinutes: Double { Double(interval) / 60 }

    static func intervalSeconds(forMinutes minutes: Double) -> Int? {
        guard (0.25...60).contains(minutes) else { return nil }
        return Int((minutes * 60).rounded())
    }
}

struct Snapshot: Codable, Sendable {
    let updatedAt: Date
    let host: String
    let user: String
    let association: Association
    let running: [RunningJob]
    let pending: [PendingJob]
    var failures: [Failure]
    let schedules: [Schedule]
    let cronNotice: String?
    let availablePaths: [String]

    var reservedCPUs: Int { running.reduce(0) { $0 + $1.cpus } }
    var reservedMemory: Double? { totalMemory(running) }
}

struct Association: Codable, Sendable {
    let account: String
    let cpuLimit: Int?
    let memoryBytes: Double?
    let jobLimit: Int?
}

struct RunningJob: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let partition: String
    let node: String
    let elapsed: String
    let cpus: Int
    let memoryBytes: Double?
    let peakBytes: Double?
    let cpuTime: String?
    let diskWriteBytes: Double?
    var parentID: String? = nil

    var elapsedMinutes: Double? { slurmDuration(elapsed[...]).map { $0 / 60 } }

    var memoryFraction: Double? {
        guard let requested = memoryBytes, requested > 0, let peakBytes else { return nil }
        return peakBytes / requested
    }
}

extension RunningJob {
    private enum CodingKeys: String, CodingKey {
        case id, name, partition, node, elapsed, cpus, memoryBytes, peakBytes, cpuTime, diskWriteBytes
        case parentID
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let cpuTime = try values.decodeIfPresent(String.self, forKey: .cpuTime)
        self.init(id: try values.decode(String.self, forKey: .id),
                  name: try values.decode(String.self, forKey: .name),
                  partition: try values.decode(String.self, forKey: .partition),
                  node: try values.decode(String.self, forKey: .node),
                  elapsed: try values.decode(String.self, forKey: .elapsed),
                  cpus: try values.decode(Int.self, forKey: .cpus),
                  memoryBytes: try values.decodeIfPresent(Double.self, forKey: .memoryBytes),
                  peakBytes: try values.decodeIfPresent(Double.self, forKey: .peakBytes),
                  cpuTime: cpuTime.flatMap { slurmAverageCPUSeconds($0[...]) == nil ? nil : $0 },
                  diskWriteBytes: try values.decodeIfPresent(Double.self, forKey: .diskWriteBytes),
                  parentID: try values.decodeIfPresent(String.self, forKey: .parentID))
    }
}

struct RunningJobRow: Identifiable {
    let job: RunningJob
    let depth: Int
    var id: String { job.id }
}

extension RunningJob {
    /// Display order only. The snapshot keeps its original scheduler order and accounting.
    static func hierarchy(_ jobs: [RunningJob]) -> [RunningJobRow] {
        guard jobs.contains(where: { $0.parentID != nil }) else {
            return jobs.map { RunningJobRow(job: $0, depth: 0) }
        }
        let ids = Set(jobs.map(\.id))
        var roots: [RunningJob] = [], children: [String: [RunningJob]] = [:]
        for job in jobs {
            if let parent = job.parentID, ids.contains(parent) {
                children[parent, default: []].append(job)
            } else {
                roots.append(job)
            }
        }
        var stack = roots.reversed().map { RunningJobRow(job: $0, depth: 0) }
        var result: [RunningJobRow] = []
        result.reserveCapacity(jobs.count)
        while let row = stack.popLast() {
            result.append(row)
            if let nested = children[row.id] {
                for child in nested.reversed() { stack.append(RunningJobRow(job: child, depth: row.depth + 1)) }
            }
        }
        return result
    }
}

struct SlurmSubmission {
    let jobID, submitHost, session, batchHost, submitted, started, directory: String

    private struct Session: Hashable {
        let host, sid: String
    }

    // Slurm records the submitting session, not an explicit parent ID.
    // Work directories can distinguish co-located controllers; names and ID order cannot.
    static func parentIDs(_ metadata: [Self], runningIDs: Set<String>) -> [String: String] {
        func timestamp(_ s: String) -> Bool { s.count == 19 && s[s.index(s.startIndex, offsetBy: 10)] == "T" }
        func host(_ s: String) -> Bool { !s.isEmpty && !["(null)", "N/A", "Unknown", "None"].contains(s) }
        var sessions: [Session: [Self]] = [:], allocations: [String: [Self]] = [:]
        for m in metadata {
            if host(m.batchHost), timestamp(m.started) {
                allocations[m.batchHost, default: []].append(m)
            }
            if host(m.submitHost), let sid = UInt32(m.session), sid > 0,
               timestamp(m.submitted), timestamp(m.started), m.submitted <= m.started {
                sessions[Session(host: m.submitHost, sid: m.session), default: []].append(m)
            }
        }
        var result: [String: String] = [:]
        for (session, members) in sessions {
            guard let candidates = allocations[session.host],
                  let firstSubmit = members.lazy.map(\.submitted).min() else { continue }
            let eligible = candidates.filter { $0.started < firstSubmit }
            let parent: Self
            if eligible.count == 1 {
                parent = eligible[0]
            } else {
                guard eligible.count > 1, eligible.allSatisfy({ $0.directory.hasPrefix("/") }) else { continue }
                let enclosing = eligible.filter { allocation in
                    let dir = allocation.directory
                    guard dir != "/" else { return false }
                    let prefix = dir.hasSuffix("/") ? dir : dir + "/"
                    return members.allSatisfy { $0.directory == dir || $0.directory.hasPrefix(prefix) }
                }
                guard enclosing.count == 1 else { continue }
                parent = enclosing[0]
            }
            let candidate = parent.jobID
            guard runningIDs.contains(candidate) else { continue }
            for child in members where runningIDs.contains(child.jobID) { result[child.jobID] = candidate }
        }
        return result
    }
}

func slurmDuration(_ text: Substring) -> Double? {
    let dayParts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard dayParts.count == 1 || dayParts.count == 2, let time = dayParts.last else { return nil }
    let components = time.split(separator: ":", omittingEmptySubsequences: false)
    guard components.count == 2 || components.count == 3 else { return nil }
    var seconds: Double = 0
    for part in components {
        guard let value = Double(part), value.isFinite, value >= 0 else { return nil }
        seconds = seconds * 60 + value
    }
    if dayParts.count == 2 {
        guard let days = Int(dayParts[0]), days >= 0 else { return nil }
        seconds += Double(days) * 86_400
    }
    return seconds.isFinite ? seconds : nil
}

func slurmAverageCPUSeconds(_ text: Substring) -> Double? {
    // sstat can format the UINT64_MAX millisecond sentinel as an elapsed time.
    guard let seconds = slurmDuration(text), seconds > 0, seconds < Double(UInt64.max / 1_000) else { return nil }
    return seconds
}

func minuteLabel(_ minutes: Double?) -> String {
    guard let minutes else { return "n/a" }
    if minutes > 0, minutes < 1 { return "<1 min" }
    return "\(minutes.rounded(.down).formatted(.number.precision(.fractionLength(0)))) min"
}

func totalMemory(_ jobs: [RunningJob]) -> Double? {
    var total = 0.0
    for job in jobs {
        guard let bytes = job.memoryBytes else { return nil }
        total += bytes
    }
    return total
}

struct PendingJob: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let cpus: Int
    let memoryBytes: Double?
    let reason: String
    let start: String?
}

struct Failure: Codable, Identifiable, Sendable {
    let jobID: String
    let name: String
    let state: String
    let exitCode: String
    let end: String
    var isNew: Bool

    var id: String { "\(jobID)|\(end)|\(state)" }
}

struct Schedule: Codable, Sendable {
    let source: String
    let expression: String
    let command: String
    let jobID: String?
    let nextRun: String?
    let restarts: Int?
    let stdout: String?
    let recent: [RunResult]

    var lastRunFailed: Bool { recent.first?.failed ?? false }
}

struct RunResult: Codable, Sendable {
    let state: String
    let exitCode: String
    let end: String

    var failed: Bool {
        switch state.split(separator: " ").first {
        case "FAILED", "CANCELLED", "TIMEOUT", "OUT_OF_MEMORY", "NODE_FAIL", "BOOT_FAIL", "DEADLINE", "PREEMPTED": true
        default: exitCode.split(separator: ":").contains { Int($0).map { $0 != 0 } ?? false }
        }
    }
}

struct StorageReading: Codable, Identifiable, Sendable {
    let path: String
    let bytes: Double
    var id: String { path }
}

struct ResourceSample: Codable, Sendable {
    let date: Date
    let cpu: Double
    let ram: Double?
    let writesPerSecond: Double?

    init(_ snapshot: Snapshot, since previous: Snapshot? = nil, within maxGap: TimeInterval = 0) {
        date = snapshot.updatedAt
        cpu = Double(snapshot.reservedCPUs)
        ram = snapshot.reservedMemory
        writesPerSecond = previous.flatMap {
            let elapsed = snapshot.updatedAt.timeIntervalSince($0.updatedAt)
            guard elapsed > 0, elapsed <= maxGap else { return nil }
            var counters: [String: Double] = [:]
            for job in $0.running { counters[job.id] = job.diskWriteBytes }
            var bytes: Double?
            for job in snapshot.running {
                guard let old = counters[job.id], let current = job.diskWriteBytes, current >= old else { continue }
                bytes = (bytes ?? 0) + (current - old)
            }
            return bytes.map { $0 / elapsed }
        }
    }
}

struct MonitorState: Codable, Sendable {
    var settings = MonitorSettings()
    var snapshot: Snapshot?
    var error: String?
    var lastAttempt: Date?
    var storage: [StorageReading] = []
    var storageMeasured: Date?
    var storageAttempt: Date?
    var storageError: String?
    private(set) var resourceHistory: [ResourceSample]?

    func storageScanOrder(discovered: [String]) -> [String] {
        let paths = settings.storagePaths.isEmpty ? discovered : settings.storagePaths
        let measured = Set(storage.lazy.map(\.path))
        return paths.filter { !measured.contains($0) } + paths.filter { measured.contains($0) }
    }

    mutating func recordStorage(_ readings: [StorageReading], at date: Date) {
        guard !readings.isEmpty else { return }
        let updated = Set(readings.lazy.map(\.path))
        storage.removeAll { updated.contains($0.path) }
        storage.append(contentsOf: readings)
        storageMeasured = date
    }

    mutating func record(_ next: Snapshot) {
        let previous = snapshot.flatMap {
            $0.association.account == next.association.account && $0.updatedAt < next.updatedAt ? $0 : nil
        }
        let cutoff = next.updatedAt.addingTimeInterval(-7200)
        var samples: [ResourceSample] = []
        if let previous, previous.updatedAt >= cutoff {
            if let resourceHistory {
                samples = Array(resourceHistory.suffix(119).drop(while: { $0.date < cutoff }))
            } else {
                samples.append(ResourceSample(previous))
            }
        }
        samples.append(ResourceSample(next, since: previous, within: Double(settings.interval) * 2))
        resourceHistory = samples
        snapshot = next
    }

    var staleAt: Date? {
        snapshot?.updatedAt.addingTimeInterval(Double(settings.interval) * 2)
    }
}

func gib(_ bytes: Double?) -> String {
    guard let bytes else { return "n/a" }
    return "\((bytes / 1_073_741_824).formatted(.number.precision(.fractionLength(0...1)))) GiB"
}

func diskSize(_ bytes: Double?) -> String {
    guard let bytes else { return "n/a" }
    let units = ["B", "KiB", "MiB", "GiB", "TiB"]
    var size = bytes, unit = 0
    while size >= 1024, unit < units.count - 1 { size /= 1024; unit += 1 }
    return "\(size.formatted(.number.precision(.fractionLength(0...1)))) \(units[unit])"
}
