import Foundation

enum ReportParser {
    static func parse(_ report: String, settings: MonitorSettings, now: Date = .now) throws -> Snapshot {
        let sections = sections(in: report)
        for name in ["whoami", "associations", "running", "pending", "usage", "failures", "scrontab", "crontab", "cron-jobs", "paths"] {
            guard sections[Substring(name)] != nil else { throw ParseError.missingSection(name) }
        }
        let remoteUser = sections["whoami"]?.first.map { trimmed($0) } ?? ""
        guard !remoteUser.isEmpty else { throw ParseError.missingRemoteUser }
        let user = settings.user.isEmpty ? String(remoteUser) : settings.user
        let runningRows = rows(sections["running"])
        let pendingRows = rows(sections["pending"])
        let associations = rows(sections["associations"]).compactMap { association($0, user: user) }
        let selected: Association
        if settings.account.isEmpty {
            let runningAccounts = Set(runningRows.map { field($0, 8) })
            let pendingAccounts = Set(pendingRows.map { field($0, 6) })
            guard let primary = associations.first(where: { runningAccounts.contains(Substring($0.account)) })
                ?? associations.first(where: { pendingAccounts.contains(Substring($0.account)) })
                ?? associations.first else { throw ParseError.noAssociation(user: user, account: nil) }
            selected = primary
        } else {
            guard let requested = associations.first(where: { $0.account == settings.account }) else {
                throw ParseError.noAssociation(user: user, account: settings.account)
            }
            selected = requested
        }
        let account = selected.account
        let stats = usage(sections["usage"])
        var running: [RunningJob] = runningRows.compactMap { row in
            guard row.count >= 8, belongs(row, accountAt: 8, to: account), field(row, 2) == "RUNNING",
                  let cpus = nonnegativeInteger(field(row, 3)), !field(row, 0).isEmpty else { return nil }
            let id = field(row, 0)
            let stat = stats[id]
            return RunningJob(id: String(id), name: String(field(row, 1)), partition: String(field(row, 6)),
                              node: String(field(row, 7)), elapsed: String(field(row, 5)), cpus: cpus,
                              memoryBytes: memory(field(row, 4), cpus: cpus, nodes: nonnegativeInteger(field(row, 9))),
                              peakBytes: stat?.peakBytes, cpuTime: stat?.cpuTime.map { String($0.text) },
                              diskWriteBytes: stat?.diskWriteBytes)
        }
        if running.count > 1, let lines = sections["submissions"], !lines.isEmpty {
            var eligibleIDs = Set(running.lazy.map(\.id))
            // Legacy rows without an account can be displayed, but cannot establish a same-account edge.
            for row in runningRows where field(row, 8) != account {
                eligibleIDs.remove(String(field(row, 0)))
            }
            // Other accounts' allocations still count as rival candidates on a shared host.
            let parents = SlurmSubmission.parentIDs(lines.compactMap(submission), runningIDs: eligibleIDs)
            for i in running.indices { running[i].parentID = parents[running[i].id] }
        }
        let pending: [PendingJob] = pendingRows.compactMap { row in
            guard row.count >= 6, belongs(row, accountAt: 6, to: account),
                  let cpus = nonnegativeInteger(field(row, 2)), !field(row, 0).isEmpty else { return nil }
            return PendingJob(id: String(field(row, 0)), name: String(field(row, 1)), cpus: cpus,
                              memoryBytes: memory(field(row, 3), cpus: cpus, nodes: nonnegativeInteger(field(row, 7))),
                              reason: String(field(row, 4)), start: value(field(row, 5)))
        }
        let dates = ReportDates(clock: sections["clock"]?.first)
        let cutoff = now.addingTimeInterval(-86_400)
        var seenFailures = Set<String>()
        let failures = rows(sections["failures"]).compactMap { row -> (Date, Failure)? in
            guard row.count >= 6, belongs(row, accountAt: 9, to: account), !field(row, 0).isEmpty,
                  failureStates.contains(baseState(field(row, 2))),
                  let date = dates.parse(field(row, 5)), date >= cutoff, date <= now else { return nil }
            let failure = Failure(jobID: String(field(row, 0)), name: String(field(row, 1)),
                                  state: String(field(row, 2)), exitCode: String(field(row, 3)),
                                  end: String(field(row, 5)), isNew: false)
            return seenFailures.insert(failure.id).inserted ? (date, failure) : nil
        }.sorted { $0.0 > $1.0 }.map { $0.1 }
        let schedules = schedules(in: sections, account: account, dates: dates)
        var seenPaths = Set<Substring>()
        let availablePaths = (sections["paths"] ?? []).filter { !$0.isEmpty && seenPaths.insert($0).inserted }.map(String.init)
        return Snapshot(updatedAt: now, host: settings.host, user: user, association: selected,
                        running: running, pending: pending, failures: failures, schedules: schedules,
                        cronNotice: sections["cron-unavailable"] == nil ? nil : "crontab: not available on this host",
                        availablePaths: availablePaths)
    }

    static func storage(_ report: String) -> [StorageReading] {
        var paths = Set<Substring>()
        return (sections(in: report)["storage"] ?? []).compactMap { line in
            guard let tab = line.firstIndex(of: "\t"), let bytes = Double(trimmed(line[..<tab])),
                  bytes.isFinite, bytes >= 0 else { return nil }
            let path = line[line.index(after: tab)...]
            guard !path.isEmpty, paths.insert(path).inserted else { return nil }
            return StorageReading(path: String(path), bytes: bytes)
        }
    }

    private enum ParseError: LocalizedError {
        case missingSection(String)
        case missingRemoteUser
        case noAssociation(user: String, account: String?)

        var errorDescription: String? {
            switch self {
            case .missingSection(let name): "The Slurm report is missing the \(name) section."
            case .missingRemoteUser: "The cluster did not report its login user."
            case .noAssociation(let user, let account):
                if let account { "User \(user) has no Slurm association for account \(account)." }
                else { "User \(user) has no usable Slurm account association." }
            }
        }
    }

    private typealias Sections = [Substring: [Substring]]

    private static func sections(in report: String) -> Sections {
        let marker = "@@SLURM_MONITOR "
        var result: Sections = [:]
        var current: Substring?
        for line in report.split(whereSeparator: \.isNewline) {
            if line.hasPrefix(marker) {
                let key = trimmed(line.dropFirst(marker.count))
                if result[key] == nil { result[key] = [] }
                current = key
            } else if let current {
                result[current, default: []].append(line)
            }
        }
        return result
    }

    private static func rows(_ section: [Substring]?) -> [[Substring]] {
        (section ?? []).map { $0.split(separator: "|", omittingEmptySubsequences: false) }
    }

    private static func submission(_ line: Substring) -> SlurmSubmission? {
        let row = line.split(separator: "|", maxSplits: 6, omittingEmptySubsequences: false)
        guard row.count >= 6, !field(row, 0).isEmpty else { return nil }
        return SlurmSubmission(jobID: String(field(row, 0)), submitHost: String(field(row, 1)),
                               session: String(field(row, 2)), batchHost: String(field(row, 3)),
                               submitted: String(field(row, 4)), started: String(field(row, 5)),
                               directory: String(field(row, 6)))
    }

    private static func trimmed(_ text: Substring) -> Substring {
        let start = text.firstIndex(where: { !$0.isWhitespace }) ?? text.endIndex
        let slice = text[start...]
        let end = slice.lastIndex(where: { !$0.isWhitespace }).map { slice.index(after: $0) } ?? slice.endIndex
        return slice[..<end]
    }

    private static func field(_ fields: [Substring], _ index: Int) -> Substring {
        fields.indices.contains(index) ? trimmed(fields[index]) : ""
    }

    private static func belongs(_ fields: [Substring], accountAt index: Int, to account: String) -> Bool {
        // Original Slurm command formats lack the account column and may end in a pipe.
        let reported = field(fields, index)
        return reported.isEmpty || reported == account
    }

    private static func value(_ text: Substring) -> String? {
        switch text.lowercased() {
        case "", "n/a", "unknown", "none", "(null)", "not_set", "invalid": nil
        default: String(text)
        }
    }

    private static func nonnegativeInteger(_ text: Substring) -> Int? {
        guard let number = Int(text), number >= 0 else { return nil }
        return number
    }

    private static func association(_ row: [Substring], user: String) -> Association? {
        let account = field(row, 0)
        guard row.count >= 6, !account.isEmpty, field(row, 1) == user else { return nil }
        var cpu: Int?
        var bytes: Double?
        for index in [2, 3] {
            for tres in field(row, index).split(separator: ",") {
                let pair = tres.split(separator: "=", maxSplits: 1)
                guard pair.count == 2 else { continue }
                switch trimmed(pair[0]) {
                case "cpu": cpu = tightest(cpu, nonnegativeInteger(trimmed(pair[1])))
                case "mem": bytes = tightest(bytes, memory(trimmed(pair[1])))
                default: break
                }
            }
        }
        return Association(account: String(account), cpuLimit: cpu, memoryBytes: bytes,
                           jobLimit: tightest(nonnegativeInteger(field(row, 4)), nonnegativeInteger(field(row, 5))))
    }

    private static func tightest<T: Comparable>(_ lhs: T?, _ rhs: T?) -> T? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return min(lhs, rhs)
    }

    private static func memory(_ text: Substring, defaultPower: Int = 2, cpus: Int? = nil, nodes: Int? = nil) -> Double? {
        var magnitude = text
        var multiplier = 1
        if text.last == "c", let cpus {
            magnitude = text.dropLast()
            multiplier = cpus
        } else if text.last == "n", cpus != nil {
            magnitude = text.dropLast()
            multiplier = nodes ?? 1
        }
        let split = magnitude.firstIndex { !$0.isASCII || (!$0.isNumber && $0 != ".") } ?? magnitude.endIndex
        guard let quantity = Double(magnitude[..<split]), quantity.isFinite else { return nil }
        let power: Int
        switch magnitude[split...].uppercased() {
        case "": power = defaultPower
        case "B": power = 0
        case "K", "KB", "KIB": power = 1
        case "M", "MB", "MIB": power = 2
        case "G", "GB", "GIB": power = 3
        case "T", "TB", "TIB": power = 4
        case "P", "PB", "PIB": power = 5
        default: return nil
        }
        let bytes = quantity * Double(1 << (10 * power)) * Double(multiplier)
        return bytes.isFinite ? bytes : nil
    }

    private struct Usage {
        var peakBytes: Double?
        var cpuTime: (text: Substring, seconds: Double)?
        var diskWriteBytes: Double?
    }

    private static func usage(_ section: [Substring]?) -> [Substring: Usage] {
        var result: [Substring: Usage] = [:]
        for row in rows(section) where row.count >= 3 {
            let step = field(row, 0)
            let id = step.prefix(while: { $0 != "." })
            guard !id.isEmpty else { continue }
            let rss = memory(field(row, 1), defaultPower: 1)
            let cpu = field(row, 2)
            var current = result[id] ?? Usage()
            if let rss, rss > (current.peakBytes ?? 0) { current.peakBytes = rss }
            // AveCPU is a per-step average, so repeated rows and steps are not added.
            if let seconds = slurmAverageCPUSeconds(cpu), seconds > (current.cpuTime?.seconds ?? 0) {
                current.cpuTime = (cpu, seconds)
            }
            if let written = memory(field(row, 3), defaultPower: 0), written > (current.diskWriteBytes ?? -1) {
                current.diskWriteBytes = written
            }
            result[id] = current
        }
        return result
    }

    private static let failureStates: Set<Substring> = ["FAILED", "CANCELLED", "TIMEOUT", "OUT_OF_MEMORY", "NODE_FAIL"]
    private static let completedStates = failureStates.union([
        "BOOT_FAIL", "COMPLETED", "DEADLINE", "PREEMPTED", "REQUEUED", "REVOKED", "SPECIAL_EXIT",
    ])

    private static func baseState(_ state: Substring) -> Substring {
        state.prefix(while: { !$0.isWhitespace && $0 != "+" })
    }

    private struct ReportDates {
        private let wall = DateFormatter()
        private let zoned = ISO8601DateFormatter()

        init(clock: Substring?) {
            wall.locale = Locale(identifier: "en_US_POSIX")
            wall.calendar = Calendar(identifier: .gregorian)
            wall.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
            wall.timeZone = TimeZone(secondsFromGMT: 0)
            let parts = clock?.split(separator: "|", maxSplits: 1) ?? []
            if parts.count == 2, let epoch = Double(parts[0]),
               let local = wall.date(from: String(parts[1])) {
                let offset = local.timeIntervalSince1970 - epoch
                if abs(offset) <= 18 * 3600, let zone = TimeZone(secondsFromGMT: Int(offset.rounded())) {
                    wall.timeZone = zone
                    return
                }
            }
            wall.timeZone = .current
        }

        func parse(_ text: Substring) -> Date? {
            guard text.count >= 19 else { return nil }
            let string = String(text)
            return text.count == 19 ? wall.date(from: string) : zoned.date(from: string)
        }
    }

    private struct CronEntry {
        let expression: String
        let command: String
        let words: [String]
        let jobName: String?
    }

    private struct CronJob {
        let id: String
        let name: String?
        let words: [String]
        let nextRun: String?
        let restarts: Int?
        let stdout: String?
    }

    private static func schedules(in sections: Sections, account: String, dates: ReportDates) -> [Schedule] {
        let slurm = cronEntries(sections["scrontab"], slurm: true)
        let user = cronEntries(sections["crontab"], slurm: false)
        var seen = Set<String>()
        let jobs = (sections["cron-jobs"] ?? []).compactMap { line -> CronJob? in
            let fields = controlFields(line)
            guard let id = fields["JobId"], !id.isEmpty,
                  fields["Account"].map({ $0 == account }) ?? true,
                  fields["JobState"].map({ $0 == "PENDING" }) ?? true,
                  fields["Reason"].map({ $0 == "BeginTime" }) ?? true,
                  seen.insert(String(id)).inserted else { return nil }
            return CronJob(id: String(id), name: fields["JobName"].flatMap(value),
                           words: fields["Command"].flatMap(value).map { shellWords(Substring($0)) } ?? [],
                           nextRun: fields["EligibleTime"].flatMap(value) ?? fields["StartTime"].flatMap(value),
                           restarts: fields["Restarts"].flatMap(nonnegativeInteger),
                           stdout: fields["StdOut"].flatMap(value))
        }
        let matches = cronMatches(entries: slurm, jobs: jobs)
        return slurm.enumerated().map { index, entry in
            let job = matches[index].map { jobs[$0] }
            let recent = job.map { history(sections[Substring("history \($0.id)")], dates: dates) } ?? []
            return Schedule(source: "scrontab", expression: entry.expression, command: entry.command,
                            jobID: job?.id, nextRun: job?.nextRun, restarts: job?.restarts,
                            stdout: job?.stdout, recent: recent)
        } + user.map { entry in
            Schedule(source: "crontab", expression: entry.expression, command: entry.command,
                     jobID: nil, nextRun: nil, restarts: nil, stdout: nil, recent: [])
        }
    }

    private static func history(_ section: [Substring]?, dates: ReportDates) -> [RunResult] {
        let runs = rows(section).compactMap { row -> (Date, RunResult)? in
            let state = field(row, 0)
            let end = field(row, 2)
            guard completedStates.contains(baseState(state)), let date = dates.parse(end) else { return nil }
            return (date, RunResult(state: String(state), exitCode: String(field(row, 1)), end: String(end)))
        }.sorted { $0.0 > $1.0 }
        return runs.prefix(3).map { $0.1 }
    }

    private static let cronMacros: Set<Substring> = [
        "@reboot", "@yearly", "@annually", "@monthly", "@weekly", "@daily", "@midnight", "@hourly",
    ]
    private static let variablePattern = try! NSRegularExpression(pattern: "^[A-Za-z_][A-Za-z0-9_]*[ \\t]*=")

    private static func cronEntries(_ section: [Substring]?, slurm: Bool) -> [CronEntry] {
        var name: String?
        var entries: [CronEntry] = []
        for raw in section ?? [] {
            let line = trimmed(raw)
            if line.hasPrefix("#") {
                if slurm, let split = line.firstIndex(where: \.isWhitespace),
                   line[..<split] == "#SCRON" || line[..<split] == "#SBATCH" {
                    if let explicit = directiveName(shellWords(line[split...])) { name = explicit }
                }
                continue
            }
            let string = String(line)
            if variablePattern.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil { continue }
            let head = line.prefix(while: { !$0.isWhitespace })
            let count = cronMacros.contains(head) ? 1 : 5
            let fields = line.split(maxSplits: count, whereSeparator: \.isWhitespace)
            guard fields.count == count + 1, !head.hasPrefix("@") || count == 1,
                  count == 1 || head.first.map({ $0.isNumber || "*?/".contains($0) }) == true else { continue }
            let command = trimmed(fields[count])
            guard !command.isEmpty else { continue }
            entries.append(CronEntry(expression: fields.prefix(count).joined(separator: " "), command: String(command),
                                     words: shellWords(command), jobName: name))
            name = nil
        }
        return entries
    }

    private static func directiveName(_ words: [String]) -> String? {
        for (index, word) in words.enumerated() {
            if word == "--job-name" || word == "-J" {
                if index + 1 < words.count, !words[index + 1].isEmpty { return words[index + 1] }
            } else if word.hasPrefix("--job-name=") {
                let name = word.dropFirst("--job-name=".count)
                if !name.isEmpty { return String(name) }
            } else if word.hasPrefix("-J") {
                var name = word.dropFirst(2)
                if name.first == "=" { name = name.dropFirst() }
                if !name.isEmpty { return String(name) }
            }
        }
        return nil
    }

    private static func shellWords(_ text: Substring) -> [String] {
        var words: [String] = []
        var word = ""
        var quote: Character?
        var escaping = false
        var started = false
        for character in text {
            if escaping {
                word.append(character)
                escaping = false
            } else if character == "\\", quote != "'" {
                escaping = true
                started = true
            } else if let active = quote {
                if character == active { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character.isWhitespace {
                if started { words.append(word); word = ""; started = false }
            } else {
                word.append(character)
                started = true
            }
        }
        guard quote == nil, !escaping else { return [] }
        if started { words.append(word) }
        return words
    }

    private static let controlPattern = try! NSRegularExpression(pattern: "(?:^|[ \\t])([A-Za-z][A-Za-z0-9]*)=")

    private static func controlFields(_ line: Substring) -> [Substring: Substring] {
        let string = String(line)
        let matches = controlPattern.matches(in: string, range: NSRange(string.startIndex..., in: string))
        var result: [Substring: Substring] = [:]
        for (index, match) in matches.enumerated() {
            guard let key = Range(match.range(at: 1), in: string), let marker = Range(match.range, in: string) else { continue }
            let end = index + 1 < matches.count ? Range(matches[index + 1].range, in: string)?.lowerBound : nil
            result[string[key]] = trimmed(string[marker.upperBound..<(end ?? string.endIndex)])
        }
        return result
    }

    private static func cronMatches(entries: [CronEntry], jobs: [CronJob]) -> [Int: Int] {
        var edges = entries.enumerated().flatMap { index, entry in
            jobs.enumerated().compactMap { jobIndex, job in
                cronScore(entry, job).map { (entry: index, job: jobIndex, score: $0) }
            }
        }
        var matches: [Int: Int] = [:]
        while !edges.isEmpty {
            let byEntry = Dictionary(grouping: edges, by: \.entry)
            let byJob = Dictionary(grouping: edges, by: \.job)
            var matchedJobs = Set<Int>()
            for edge in edges {
                // Both sides must prefer the match uniquely; never assign by row order.
                guard byEntry[edge.entry]?.contains(where: { $0.job != edge.job && $0.score >= edge.score }) == false,
                      byJob[edge.job]?.contains(where: { $0.entry != edge.entry && $0.score >= edge.score }) == false else { continue }
                matches[edge.entry] = edge.job
                matchedJobs.insert(edge.job)
            }
            if matchedJobs.isEmpty { break }
            edges.removeAll { matches[$0.entry] != nil || matchedJobs.contains($0.job) }
        }
        return matches
    }

    private static func cronScore(_ entry: CronEntry, _ job: CronJob) -> Int? {
        let explicitScore: Int
        if let name = entry.jobName {
            if name == job.name { explicitScore = 8 }
            else if let jobName = job.name, basename(name) == basename(jobName) { explicitScore = 4 }
            else { return nil }
        } else {
            explicitScore = 0
        }
        if let executable = entry.words.first, executable == job.words.first {
            if entry.words == job.words { return explicitScore + 3 }
            if job.words.count == 1 { return explicitScore + 2 }
            // When the controller provides arguments, a mismatch is meaningful.
            return nil
        }
        if explicitScore > 0 { return explicitScore }
        if job.words.isEmpty, let executable = entry.words.first, let jobName = job.name,
           basename(executable) == jobName { return 1 }
        return nil
    }

    private static func basename(_ path: String) -> Substring {
        path.split(separator: "/").last ?? ""
    }
}
