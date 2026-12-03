import Foundation

@main
struct ParserTests {
    private static let now = ISO8601DateFormatter().date(from: "2026-12-02T16:00:00Z")!
    private static let gib = Double(1 << 30)
    private static let mib = Double(1 << 20)

    @MainActor static func main() throws {
        try accountAndJobs()
        try jobCellsAndMinutes()
        try runningHierarchy()
        try resourceTrends()
        try mcpReadsCachedJobs()
        try recentFailures()
        try cronMatchingAndHistory()
        try accountErrorsAndFallback()
        try storageReadings()
        try partialStorageRefresh()
        try clusterWorkspaceFiles()
        print("Parser and cluster workspace tests passed")
    }

    private static func clusterWorkspaceFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = ClusterFiles(directory: directory)
        let source = settings()
        let snapshot = try ReportParser.parse(report(), settings: source, now: now)
        let legacy = MonitorState(settings: source, snapshot: snapshot, lastAttempt: now)
        try JSONEncoder().encode(legacy).write(to: directory.appending(path: "state.json"))

        let preMigration = try files.widget()
        var index = try files.open()
        let original = index.selected
        let migrated = try files.read(original)
        try expect(preMigration.id == original && migrated.settings == source &&
                   migrated.snapshot?.running.map(\.id) == snapshot.running.map(\.id) && migrated.lastAttempt == now,
                   "the old widget must remain linked to its configured cluster and cached jobs through migration")

        let other = UUID()
        let otherSettings = MonitorSettings(host: "other-cluster", interval: 240)
        index.add(other)
        try files.write(MonitorState(settings: otherSettings, error: "connection unavailable"), for: other)
        try files.write(index)
        let selected = try files.widget()
        let originalState = try files.read(original)
        try expect(selected.id == other && selected.state.snapshot == nil && selected.state.error == "connection unavailable"
                   && originalState.snapshot?.association.account == snapshot.association.account,
                   "the widget must show the selected profile without overwriting the other cluster's jobs")
        for (link, destination) in [(MonitorLink.dashboard(other), MonitorLink.Destination.dashboard),
                                    (MonitorLink.running(other), .running),
                                    (MonitorLink.logs(other), .logs), (MonitorLink.cron(other), .cron),
                                    (MonitorLink.refresh(other), .refresh)] {
            try expect(MonitorLink.destination(of: link) == destination && MonitorLink.cluster(in: link) == other,
                       "panel actions must target the displayed cluster")
        }
        let dashboard = URL(string: "slurm-monitor://dashboard?cluster=\(original.uuidString)")!
        try expect(MonitorLink.destination(of: dashboard) == .dashboard && MonitorLink.cluster(in: dashboard) == original
                   && MonitorLink.destination(of: URL(string: "https://monitor")!) == nil,
                   "explicit dashboard links must still work without accepting other URL schemes")

        index.selected = original
        try files.write(index)
        let switched = try files.widget()
        try expect(switched.id == original && switched.state.snapshot?.running.map(\.id) == snapshot.running.map(\.id),
                   "switching back must restore the chosen cluster's jobs")

        index.selected = other
        index.remove(other)
        try files.write(index)
        try files.discardSnapshot(other)
        let remaining = try files.widget()
        try expect(remaining.id == original && index.ids == [original],
                   "removing the selected cluster must restore a valid widget selection")
    }

    private static func jobCellsAndMinutes() throws {
        let jobs = try ReportParser.parse(report(running: """
        42_2|parallel worker with a different name|RUNNING|4|4G|00:45|common|node-a|example-lab|1
        42_1|prepare-input (sample-a)|RUNNING|4|4G|2-01:02:59|common|node-b|example-lab|1
        43|prepare-input (sample-a)|RUNNING|1|2G|Unknown|common|node-c|example-lab|1
        44+0|heterogeneous first|RUNNING|1|2G|00:00|common|node-d|example-lab|1
        44+1|heterogeneous second|RUNNING|1|2G|01:00|common|node-e|example-lab|1
        """), settings: settings(), now: now).running
        try expect(jobs.map(\.id) == ["42_2", "42_1", "43", "44+0", "44+1"],
                   "each array task and heterogeneous component must retain its place in the scheduler queue")
        try expect(jobs.map { minuteLabel($0.elapsedMinutes) } == ["<1 min", 2942.formatted() + " min", "n/a", "0 min", "1 min"],
                   "elapsed time must handle sub-minutes, multi-day jobs, and unknown time")
        let settings = MonitorSettings(interval: 61)
        try expect(MonitorSettings(interval: 120).intervalMinutes == 2
                   && MonitorSettings.intervalSeconds(forMinutes: settings.intervalMinutes) == 61
                   && MonitorSettings.intervalSeconds(forMinutes: 0.25) == 15
                   && MonitorSettings.intervalSeconds(forMinutes: 60) == 3600
                   && MonitorSettings.intervalSeconds(forMinutes: .infinity) == nil
                   && MonitorSettings.intervalSeconds(forMinutes: 0) == nil,
                   "minute-based settings must preserve saved cadence and enforce the refresh bounds")
    }

    private static func runningHierarchy() throws {
        let flat = """
        42_1|worker|RUNNING|2|1G|0:10|batch|node-c|example-lab|1
        13|unrelated|RUNNING|1|1G|0:10|batch|node-d|example-lab|1
        21|controller|RUNNING|1|1G|0:20|batch|node-b|example-lab|1
        42_2|worker|RUNNING|2|1G|0:10|batch|node-b|example-lab|1
        11|launcher|RUNNING|1|1G|0:30|batch|node-a|example-lab|1
        """
        let base = report(running: flat)
        let metadata = """
        \n@@SLURM_MONITOR submissions
        42_1|node-b|7|node-c|2026-12-02T10:15:00|2026-12-02T10:15:02
        13|login|4|node-d|2026-12-02T10:00:00|2026-12-02T10:01:00
        21|node-a|7|node-b|2026-12-02T10:10:00|2026-12-02T10:10:01
        42_2|node-b|7|node-b|2026-12-02T10:14:00|2026-12-02T10:14:01
        11|login|1|node-a|2026-12-02T10:00:00|2026-12-02T10:01:00
        """
        let snapshot = try ReportParser.parse(base + metadata, settings: settings(), now: now)
        let rows = RunningJob.hierarchy(snapshot.running)
        try expect(rows.map(\.id) == ["13", "11", "21", "42_1", "42_2"] && rows.map(\.depth) == [0, 0, 1, 2, 2],
                   "running trees must put parents first, retain sibling order and distinguish sessions on different hosts")
        try expect(snapshot.reservedCPUs == 7 && snapshot.running.first?.id == "42_1",
                   "display grouping must not double-count jobs or change scheduler order in the snapshot")
        let saved = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(snapshot))
        try expect(saved.running.first?.parentID == "21", "the widget cache must retain the inferred parent")
        var legacyJob = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot.running[0])) as! [String: Any]
        legacyJob.removeValue(forKey: "parentID")
        let legacy = try JSONDecoder().decode(RunningJob.self, from: JSONSerialization.data(withJSONObject: legacyJob))
        try expect(legacy.parentID == nil, "snapshots saved before grouping must remain readable")
        let ambiguous = flat + "\n15|other|RUNNING|1|1G|0:20|batch|node-b|example-lab|1"
        let collision = metadata + "\n15|login|55|node-b|2026-12-02T10:00:00|2026-12-02T10:01:00"
        let mixed = try ReportParser.parse(report(running: ambiguous) + collision, settings: settings(), now: now)
        try expect(mixed.running.filter { $0.id.hasPrefix("42_") }.allSatisfy { $0.parentID == nil },
                   "two eligible jobs on a submit host must not produce a guessed parent")
        func withDirectories(rival: String) -> String {
            let paths = ["42_1": "/workflow/run/work/01", "42_2": "/workflow/run/work/02",
                         "21": "/workflow/run", "15": rival, "13": "/other", "11": "/launch"]
            return "\n" + collision.split(separator: "\n").map { line in
                guard let id = line.split(separator: "|").first, let path = paths[String(id)] else { return String(line) }
                return "\(line)|\(path)"
            }.joined(separator: "\n")
        }
        let shared = try ReportParser.parse(report(running: ambiguous) + withDirectories(rival: "/workflow/ru"), settings: settings(), now: now)
        try expect(shared.running.filter { $0.id.hasPrefix("42_") }.allSatisfy { $0.parentID == "21" },
                   "on a shared host, match the enclosing directory, not a partial path component")
        let tied = try ReportParser.parse(report(running: ambiguous) + withDirectories(rival: "/workflow/run"), settings: settings(), now: now)
        try expect(tied.running.filter { $0.id.hasPrefix("42_") }.allSatisfy { $0.parentID == nil },
                   "shared work directories must not break a genuine tie")
        let old = try ReportParser.parse(base, settings: settings(), now: now)
        try expect(RunningJob.hierarchy(old.running).map(\.id) == old.running.map(\.id),
                   "missing optional metadata must keep the complete flat queue")
    }

    private static func resourceTrends() throws {
        let source = settings()
        let first = try ReportParser.parse(report(), settings: source, now: now)
        let second = try ReportParser.parse(report().replacingOccurrences(of: "|1.5G", with: "|2.5G")
            .replacingOccurrences(of: "|512\n", with: "|4\n"), settings: source, now: now.addingTimeInterval(120))
        var state = MonitorState(settings: source, snapshot: first)
        state.record(second)
        let samples = state.resourceHistory ?? []
        try expect(samples.count == 2 && samples.first?.writesPerSecond == nil &&
                   samples.last?.writesPerSecond == gib / 120 &&
                   samples.last?.cpu == Double(second.reservedCPUs) && samples.last?.ram == second.reservedMemory,
                   "trend samples must seed from the cached snapshot and exclude counters that reset")

        let third = try ReportParser.parse(report(), settings: source, now: now.addingTimeInterval(7321))
        state.record(third)
        try expect(state.resourceHistory?.count == 1 && state.resourceHistory?.first?.writesPerSecond == nil,
                   "trend history must expire and must not calculate writes across stale intervals")
    }

    @MainActor private static func mcpReadsCachedJobs() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let files = ClusterFiles(directory: folder)
        let server = SlurmMCPServer(files: files)
        defer { try? FileManager.default.removeItem(at: folder) }
        func request(_ method: String, params: [String: Any] = [:]) throws -> [String: Any] {
            let data = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 7, "method": method, "params": params])
            guard let response = server.respond(to: String(decoding: data, as: UTF8.self), now: now) else {
                throw TestFailure(description: "MCP request produced no response")
            }
            return response
        }
        func tool(_ name: String, _ arguments: [String: Any] = [:]) throws -> ([String: Any], String) {
            let response = try request("tools/call", params: ["name": name, "arguments": arguments])
            let reply = response["result"] as? [String: Any] ?? [:]
            let text = (reply["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
            if reply["isError"] as? Bool == true { return ([:], text) }
            let payload = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
            return (payload, "")
        }
        let greeting = try request("initialize", params: ["protocolVersion": "2025-06-18"])
        try expect((greeting["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18",
                   "MCP must negotiate the version used by the client")
        try expect(server.respond(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil,
                   "MCP notifications must not emit a response")
        let empty = try tool("list_slurm_clusters").0
        try expect((empty["clusters"] as? [[String: Any]])?.isEmpty == true &&
                   !FileManager.default.fileExists(atPath: folder.path),
                   "MCP reads must not create or migrate a workspace")

        let settings = settings()
        let snapshot = try ReportParser.parse(report(), settings: settings, now: now.addingTimeInterval(-600))
        var index = try files.open()
        let mainID = index.selected
        let state = MonitorState(settings: settings, snapshot: snapshot)
        let json = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        let legacy = json.replacingOccurrences(of: #""cpuTime":"00:00.050""#,
                                               with: #""cpuTime":"213503982334-14:25:51""#)
        try Data(legacy.utf8).write(to: folder.appending(path: "Profiles/\(mainID.uuidString).json"))
        let other = UUID()
        index.add(other)
        try files.write(MonitorState(settings: MonitorSettings(host: "other.example")), for: other)
        try files.write(index)
        let selected = try tool("get_slurm_jobs").0
        try expect(selected["jobs"] is NSNull, "an unavailable selected cluster must not return jobs from another cluster")
        let firstPage = try tool("get_slurm_jobs", ["cluster": mainID.uuidString, "state": "running", "limit": 1]).0
        let job = (firstPage["jobs"] as? [[String: Any]])?.first
        let cluster = firstPage["cluster"] as? [String: Any]
        try expect(job?["id"] as? String == "42_1" && job?["queueState"] as? String == "running" &&
                   job?["cpuTime"] as? String == "01-01:00:00" &&
                   cluster?["stale"] as? Bool == true && firstPage["nextOffset"] as? Int == 1,
                   "agent reads must identify stale data and support pagination without mixing queue states")
        let later = try tool("get_slurm_jobs", ["cluster": settings.host, "state": "running", "limit": 1, "offset": 1]).0
        let cached = (later["jobs"] as? [[String: Any]])?.first
        try expect(cached?["id"] as? String == "43" && cached?["cpuTime"] == nil &&
                   cached?["diskWriteBytes"] as? Int == 512,
                   "a cached sentinel CPU time must not reach an agent or suppress other job metrics")
        let invalid = try tool("get_slurm_jobs", ["limit": true])
        try expect(!invalid.1.isEmpty, "incorrect tool arguments must return an MCP tool error")
    }

    private static func accountAndJobs() throws {
        let parsed = try ReportParser.parse(report(), settings: settings(), now: now)
        try expect(parsed.user == "example-user", "an unset user should use remote whoami")
        try expect(parsed.association.account == "example-lab", "running account should win over the first or merely pending association")
        try expect(parsed.association.cpuLimit == 128 && parsed.association.memoryBytes == 250_000 * mib
                   && parsed.association.jobLimit == 250, "association limits should use Slurm's binary units and MaxJobs, not MaxSubmit")
        try expect(parsed.running.map(\.id) == ["42_1", "43", "44", "45"], "running jobs should be scoped to the account and not consume pending or malformed rows")
        let rows = parsed.running
        try expect(rows[0].name == "prepare-input (sample-a)" && rows[0].node == "node-a"
                   && rows[0].partition == "common" && rows[0].elapsed == "01:05", "running job columns should survive intact")
        try expect(rows.map(\.memoryBytes) == [4 * gib, 6 * gib, 600 * gib, 512 * mib], "requested memory should account for M/G and CPU/node multipliers")
        try expect(rows[0].peakBytes == 2 * gib && rows[0].cpuTime == "01-01:00:00",
                   "sstat must keep the largest valid step duration when another step reports the sentinel")
        try expect(rows[1].peakBytes == 1024 * 1024 && rows[1].cpuTime == "00:00.050",
                   "KiB RSS and fractional CPU seconds must survive intact")
        try expect(rows[2].peakBytes == nil && rows[2].cpuTime == nil && rows[3].peakBytes == nil,
                   "zero, sentinel, and absent CPU readings must stay missing")
        try expect(rows.map(\.diskWriteBytes) == [1.5 * gib, 512, nil, nil],
                   "disk writes should use raw bytes or a Slurm unit, keep the maximum across steps, and retain missing data")
        try expect(parsed.pending.map(\.id) == ["46", "101", "102"], "pending rows should be scoped to the selected account")
        try expect(parsed.pending[0].reason == "Resources" && parsed.pending[0].memoryBytes == 2 * 1024 * gib
                   && parsed.pending[0].start == nil, "T requests and unknown start times should parse independently")
        try expect(parsed.pending[1].start == "2026-12-02T12:00:00", "known pending start time should be preserved")
        try expect(parsed.availablePaths == ["/work/example-user", "/hpc/group/example-lab/users/example-user"], "path options should preserve order without duplicates")

        let alternate = try ReportParser.parse(report(), settings: settings(account: "alternate"), now: now)
        try expect(alternate.association.cpuLimit == 10 && alternate.association.memoryBytes == 2 * gib
                   && alternate.association.jobLimit == 3, "the tighter of group and max limits should apply")
        try expect(alternate.pending.map(\.id) == ["48"], "an explicit account should override active account discovery")
    }

    private static func recentFailures() throws {
        let initial = try ReportParser.parse(report(), settings: settings(), now: now)
        try expect(initial.failures.map(\.jobID) == ["54", "51", "51", "50"],
                   "failures should be ordered newest-first, include the 24-hour cutoff, and exclude stale, future, duplicate, and foreign ends")
        try expect(initial.failures[1].state == "CANCELLED by 12345" && initial.failures[0].state == "OUT_OF_MEMORY",
                   "failure state classification should preserve the full Slurm state for display")
        try expect(initial.failures[1].id != initial.failures[2].id, "restarts of one job must have distinct failure identities")
        try expect(initial.failures.allSatisfy { !$0.isNew }, "one snapshot cannot determine whether failures are new")
        let later = try ReportParser.parse(report(), settings: settings(), now: now.addingTimeInterval(1))
        try expect(later.failures.map(\.id) == Array(initial.failures.prefix(3).map(\.id)),
                   "the refresh should preserve failure identities and age out ends after 24 elapsed hours")
    }

    private static func cronMatchingAndHistory() throws {
        let parsed = try ReportParser.parse(report(), settings: settings(), now: now)
        let jobs = parsed.schedules
        try expect(jobs.count == 9, "valid Slurm and user entries should remain visible, including unmatched entries")
        try expect(jobs[0].expression == "0 * * * *" && jobs[0].command == "/work/example-user/archive.sh"
                   && jobs[0].source == "scrontab" && jobs[0].jobID == "101", "use SCRON --job-name to match a generated command")
        let guardJob = jobs[1]
        try expect(guardJob.command == "/work/example-user/check-scratch.sh --report"
                   && guardJob.jobID == "102" && guardJob.nextRun == "2026-12-03T08:00:00"
                   && guardJob.restarts == 12 && guardJob.stdout == "/work/example-user/log files/check scratch.out",
                   "explicit cron names should match independently of queue order and retain metadata with spaces")
        try expect(guardJob.recent.map(\.state) == ["REQUEUED", "REQUEUED", "CANCELLED by 12345"]
                   && guardJob.recent.map(\.exitCode) == ["141:0", "2:0", "0:15"],
                   "cron history should include the last three completed runs, even older than 24 hours")
        try expect(guardJob.lastRunFailed && !jobs[0].lastRunFailed,
                   "a recurring job's nonzero exit fails the run even when Slurm reports it requeued")
        try expect(jobs[2].jobID == "20" && jobs[3].jobID == "21", "argument-aware matching should separate invocations of one script")
        try expect(jobs[4].jobID == nil && jobs[5].jobID == nil,
                   "indistinguishable cron entries should never be assigned a Slurm job by position")
        try expect(jobs[6].jobID == nil, "the same script name in a different directory should not identify a Slurm cron job")
        try expect(jobs[7].source == "crontab" && jobs[7].expression == "@daily" && jobs[7].command == "test -f /tmp/cron.flag # inline shell comment"
                   && jobs[8].expression == "1 2 * * 1-5", "user crontab should parse macros and regular entries without treating environment variables as entries")
        try expect(parsed.cronNotice == nil, "successful crontab should not show a host restriction notice")
        let denied = try ReportParser.parse(report(userCron: "", cronUnavailable: true), settings: settings(), now: now)
        try expect(denied.cronNotice == "crontab: not available on this host" && denied.schedules.count == 7,
                   "PAM denial should be a friendly notice and not suppress the Slurm schedules")
    }

    private static func accountErrorsAndFallback() throws {
        let inactive = try ReportParser.parse(report(running: "", pending: ""), settings: settings(), now: now)
        try expect(inactive.association.account == "alternate", "an idle user should prefer the first usable association")
        let waiting = try ReportParser.parse(report(running: "", pending: "46|waiting|1||Resources|Unknown|example-lab|1"),
                                             settings: settings(), now: now)
        try expect(waiting.association.account == "example-lab", "a pending account should win if no association has a running job")
        try expectParseError(report(), settings(account: "nonexistent"), containing: "account nonexistent")
        try expectParseError(report(), settings(user: "not-associated"), containing: "no usable Slurm account association")
        try expectParseError("@@SLURM_MONITOR whoami\nexample-user", settings(), containing: "associations section")
    }

    private static func storageReadings() throws {
        let report = """
        @@SLURM_MONITOR storage
        1099511627776\t/work/example-user
        1024\t/path with spaces
        50\t/work/example-user
        0\t/empty
        -2\t/negative
        NaN\t/invalid
        unreadable\t/bad
        42
        @@SLURM_MONITOR storage-error
        123\t/diagnostic is not a reading
        """.replacingOccurrences(of: "\n", with: "\r\n")
        let readings = ReportParser.storage(report)
        try expect(readings.map(\.path) == ["/work/example-user", "/path with spaces", "/empty"]
                   && readings.map(\.bytes) == [1_099_511_627_776, 1024, 0],
                   "storage should parse bytes and tab-separated paths without mixing them with diagnostics or double-counting paths")
    }

    private static func partialStorageRefresh() throws {
        let work = "/work/example"
        let group = "/hpc/group/example/users/example"
        let other = "/scratch/new path"
        var state = MonitorState()
        state.recordStorage([StorageReading(path: work, bytes: 100)], at: now)
        try expect(state.storageScanOrder(discovered: [work, group]) == [group, work],
                   "an unmeasured group directory must be scanned before directories with readings")
        state.settings.storagePaths = [work, group, other]
        try expect(state.storageScanOrder(discovered: ["/unused"]) == [group, other, work],
                   "explicit paths must replace discovered paths and preserve order within each priority")
        state.recordStorage([StorageReading(path: group, bytes: 200)], at: now.addingTimeInterval(60))
        state.recordStorage([StorageReading(path: work, bytes: 300)], at: now.addingTimeInterval(120))
        try expect(state.storage.count == 2 && state.storage.first { $0.path == work }?.bytes == 300
                   && state.storage.first { $0.path == group }?.bytes == 200,
                   "a successful scan must update that directory without erasing another directory's last reading")
    }

    private static func settings(account: String = "", user: String = "") -> MonitorSettings {
        MonitorSettings(host: "login.example.org", user: user, account: account, storagePaths: [], warnTB: 10, capTB: 20, interval: 120)
    }

    private static let runningSample = """
    42_1|prepare-input (sample-a)|RUNNING|8|512Mc|01:05|common|node-a|example-lab|1
    43|fetch-input|RUNNING|3|2Gn|1:10:00|common|node-[b-d]|example-lab|3
    44|process-batch|RUNNING|1|600G|20:00|common|node-e|example-lab|1
    45|another-step|RUNNING|1|512|0:01|common|node-e|example-lab|1
    49|foreign-work|RUNNING|4|4G|1:00|common|node-f|foreign|1
    57|invalid-cpus|RUNNING|bad|8G|00:10|common|node-e|example-lab|1
    """

    private static let pendingSample = """
    46|large-job|2|2T|Resources|Unknown|example-lab|1
    101|archive-output|1|512M|BeginTime|2026-12-02T12:00:00|example-lab|1
    102|check-scratch|1|512M|BeginTime|2026-12-03T08:00:00|example-lab|1
    48|queued-on-alternate|1||Dependency|N/A|alternate|1
    """

    private static let userCronSample = """
    # User entries
    MAILTO = ops@example.invalid
    @daily test -f /tmp/cron.flag # inline shell comment
    1 2 * * 1-5 /usr/local/bin/hourly --quiet
    """

    private static func report(running: String = runningSample, pending: String = pendingSample,
                               userCron: String = userCronSample, cronUnavailable: Bool = false) -> String {
        """
        @@SLURM_MONITOR whoami
        example-user
        @@SLURM_MONITOR clock
        \(Int(now.timeIntervalSince1970))|2026-12-02T11:00:00
        @@SLURM_MONITOR associations
        other-user|not-associated-here|cpu=1|cpu=1||2|
        alternate|example-user|cpu=10,mem=3G|cpu=20,mem=2G|3|4|20
        example-lab|example-user|cpu=128,mem=250000M|||250|
        foreign|someone-else|cpu=100||50|100|
        @@SLURM_MONITOR running
        \(running)
        @@SLURM_MONITOR pending
        \(pending)
        @@SLURM_MONITOR usage
        42_1.batch|2G|01-01:00:00|1.5G
        42_1.batch|2G|01-01:00:00|1.5G
        42_1.0|1000M|12:00:00|900M
        42_1.extern||213503982334-14:25:51
        43.extern|1024K|00:00.050|512
        44.batch|0|00:00:00
        44.0||213503982334-14:25:51
        44.extern||
        @@SLURM_MONITOR failures
        50|at-cutoff|FAILED|5:0|2026-12-01T10:00:00|2026-12-01T11:00:00|01:00:00|||example-lab
        51|cancelled-work|CANCELLED by 12345|0:15||2026-12-02T10:30:00||||example-lab
        51|redo|FAILED|2:0||2026-12-02T09:30:00||||example-lab
        51|redo|FAILED|2:0||2026-12-02T09:30:00||||example-lab
        52|too-old|NODE_FAIL|0:0||2026-12-01T10:59:59||||example-lab
        53|unknown-end|TIMEOUT|0:0||Unknown||||example-lab
        54|exceeded-memory|OUT_OF_MEMORY|0:0||2026-12-02T15:59:00Z||||example-lab
        55|other-account|FAILED|5:0||2026-12-02T10:00:00||||alternate
        56|success|COMPLETED|0:0||2026-12-02T10:00:00||||example-lab
        57|future-end|FAILED|2:0||2026-12-02T11:05:00||||example-lab
        @@SLURM_MONITOR scrontab
        #SCRON --job-name="archive-output"
        0 * * * * /work/example-user/archive.sh
        #SBATCH -J check-scratch
        0 8 * * * /work/example-user/check-scratch.sh --report
        0 7 * * * /work/example-user/sync "sample group"
        0 9 * * * /work/example-user/sync control
        15 0 * * * /work/example-user/ambiguous a
        15 1 * * * /work/example-user/ambiguous b
        0 12 * * * /work/example-user/nightly.sh
        @@SLURM_MONITOR crontab
        \(userCron)
        \(cronUnavailable ? "@@SLURM_MONITOR cron-unavailable\nnot allowed to access to (crontab) because of pam configuration" : "")
        @@SLURM_MONITOR cron-jobs
        JobId=102 JobName=check-scratch Account=example-lab JobState=PENDING Reason=BeginTime Restarts=12 EligibleTime=2026-12-03T08:00:00 Command=/var/spool/slurmd/generated StdOut=/work/example-user/log files/check scratch.out StdIn=/dev/null
        JobId=21 JobName=sync Account=example-lab JobState=PENDING Reason=BeginTime EligibleTime=Unknown Command=/work/example-user/sync control
        JobId=101 JobName=archive-output Account=example-lab JobState=PENDING Reason=BeginTime Restarts=4 EligibleTime=2026-12-02T12:00:00 Command=/var/spool/slurmd/generated StdOut=/work/example-user/archive.log
        JobId=20 JobName=sync Account=example-lab JobState=PENDING Reason=BeginTime Command=/work/example-user/sync "sample group"
        JobId=22 JobName=ambiguous Account=example-lab JobState=PENDING Reason=BeginTime Command=/work/example-user/ambiguous
        JobId=23 JobName=sync Account=alternate JobState=PENDING Reason=BeginTime Command=/work/example-user/sync "sample group"
        JobId=24 JobName=sync Account=example-lab JobState=PENDING Reason=Resources Command=/work/example-user/sync "sample group"
        JobId=25 JobName=nightly.sh Account=example-lab JobState=PENDING Reason=BeginTime Command=/other/path/nightly.sh
        @@SLURM_MONITOR history 102
        REQUEUED|2:0|2026-12-01T08:15:00
        PENDING|0:0|Unknown
        RUNNING|0:0|2026-12-02T09:15:00
        COMPLETED|0:0|2026-11-29T08:00:00
        REQUEUED|141:0|2026-12-02T08:15:00
        CANCELLED by 12345|0:15|2026-11-30T08:15:00
        FAILED|2:0|Unknown
        @@SLURM_MONITOR history 101
        REQUEUED|0:0|2026-12-02T10:15:00
        @@SLURM_MONITOR paths
        /work/example-user
        /hpc/group/example-lab/users/example-user
        /work/example-user
        """
    }

    private struct TestFailure: Error, CustomStringConvertible {
        let description: String
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw TestFailure(description: message) }
    }

    private static func expectParseError(_ report: String, _ settings: MonitorSettings, containing message: String) throws {
        do {
            _ = try ReportParser.parse(report, settings: settings, now: now)
        } catch {
            try expect(error.localizedDescription.contains(message), "expected a clear report error mentioning '\(message)', got '\(error.localizedDescription)'")
            return
        }
        throw TestFailure(description: "expected parsing to reject the report with '\(message)'")
    }
}
