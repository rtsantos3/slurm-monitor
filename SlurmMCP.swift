import CoreFoundation
import Foundation

@MainActor
struct SlurmMCPServer {
    let files: ClusterFiles

    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let tools: [[String: Any]] = [
        ["name": "list_slurm_clusters", "description": "List configured Slurm monitors and their snapshot timestamps. Reads the local cache; does not contact SSH.",
         "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
         "annotations": ["readOnlyHint": true, "openWorldHint": false]],
        ["name": "get_slurm_jobs", "description": "Read cached running, pending, or recently failed jobs. Returns snapshot freshness, counts, and a page of jobs. Does not contact SSH.",
         "inputSchema": ["type": "object", "additionalProperties": false, "properties": [
            "cluster": ["type": "string", "description": "Profile ID or exact SSH destination. Defaults to the selected cluster."],
            "state": ["type": "string", "enum": ["all", "running", "pending", "failed"], "default": "all"],
            "limit": ["type": "integer", "minimum": 1, "maximum": 250, "default": 100],
            "offset": ["type": "integer", "minimum": 0, "default": 0],
         ]], "annotations": ["readOnlyHint": true, "openWorldHint": false]],
    ]

    func respond(to line: String, now: Date = .now) -> [String: Any]? {
        let object: Any
        do { object = try JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed) }
        catch { return rpcError(nil, -32700, "Parse error") }
        guard let request = object as? [String: Any], request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return rpcError(nil, -32600, "Invalid request") }
        guard let id = request["id"] else { return nil }
        guard id is String || (id as? NSNumber).map({ CFGetTypeID($0) != CFBooleanGetTypeID() }) == true else {
            return rpcError(nil, -32600, "Invalid request ID")
        }
        guard request["params"] == nil || request["params"] is [String: Any] else { return rpcError(id, -32602, "Invalid parameters") }
        let params = request["params"] as? [String: Any] ?? [:]
        let result: [String: Any]
        switch method {
        case "initialize":
            guard let version = params["protocolVersion"] as? String else { return rpcError(id, -32602, "Missing protocol version") }
            result = ["protocolVersion": Self.versions.contains(version) ? version : Self.versions[0],
                      "serverInfo": ["name": "slurm-monitor", "version": "1.0"], "capabilities": ["tools": [:]],
                      "instructions": "Use the cached Slurm snapshot instead of SSH. Check stale and updatedAt before relying on job state."]
        case "ping": result = [:]
        case "tools/list": result = ["tools": Self.tools]
        case "tools/call":
            guard let name = params["name"] as? String, Self.tools.contains(where: { $0["name"] as? String == name }) else {
                return rpcError(id, -32602, "Unknown Slurm Monitor tool")
            }
            guard params["arguments"] == nil || params["arguments"] is [String: Any] else {
                return rpcError(id, -32602, "Tool arguments must be an object")
            }
            do {
                result = try call(name, arguments: params["arguments"] as? [String: Any] ?? [:], now: now)
            } catch {
                let message = (error as? ToolError)?.message ?? "Could not read Slurm Monitor's cached state."
                result = ["isError": true, "content": [["type": "text", "text": message]]]
            }
        default: return rpcError(id, -32601, "Method not found")
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func rpcError(_ id: Any?, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }

    private struct ToolError: Error { let message: String; init(_ message: String) { self.message = message } }

    private struct Profile {
        let id: UUID
        let state: MonitorState

        func info(now: Date) -> [String: Any] {
            let snapshot = state.snapshot
            let iso = ISO8601DateFormatter()
            return ["id": id.uuidString, "host": state.settings.host, "user": snapshot?.user ?? state.settings.user,
                    "account": snapshot?.association.account ?? state.settings.account,
                    "hasSnapshot": snapshot != nil,
                    "updatedAt": snapshot.map { iso.string(from: $0.updatedAt) } as Any? ?? NSNull(),
                    "lastAttempt": state.lastAttempt.map { iso.string(from: $0) } as Any? ?? NSNull(),
                    "stale": snapshot == nil || state.error != nil || state.staleAt.map { now >= $0 } == true,
                    "refreshFailed": state.error != nil]
        }
    }

    private func call(_ name: String, arguments: [String: Any], now: Date) throws -> [String: Any] {
        let index = try files.loadIndex()
        let selected = index?.selected ?? ClusterIndex.original
        let ids = index?.ids ?? [selected]
        func load(_ id: UUID) throws -> Profile? {
            let state = index == nil ? try files.widget().state : try files.read(id)
            return state.settings.host.isEmpty ? nil : Profile(id: id, state: state)
        }
        if name == "list_slurm_clusters" {
            guard arguments.isEmpty else { throw ToolError("This tool takes no arguments.") }
            let profiles = try ids.compactMap(load)
            return try content(["clusters": profiles.map { $0.info(now: now) },
                                "selected": profiles.contains { $0.id == selected } ? selected.uuidString as Any : NSNull()])
        }
        guard Set(arguments.keys).isSubset(of: ["cluster", "state", "limit", "offset"]) else { throw ToolError("Unknown job filter.") }
        let filter = try string(arguments, "state") ?? "all"
        guard ["all", "running", "pending", "failed"].contains(filter) else { throw ToolError("State must be all, running, pending, or failed.") }
        let limit = try integer(arguments, "limit", default: 100, range: 1...250)
        let offset = try integer(arguments, "offset", default: 0, range: 0...Int.max)
        let candidates: [Profile]
        if let query = try string(arguments, "cluster") {
            if let id = UUID(uuidString: query), ids.contains(id) {
                candidates = try [load(id)].compactMap { $0 }
            } else {
                candidates = try ids.compactMap(load).filter { $0.state.settings.host == query }
            }
        } else {
            candidates = try [load(selected)].compactMap { $0 }
        }
        guard candidates.count <= 1 else { throw ToolError("That SSH destination has multiple profiles. Choose an ID from list_slurm_clusters.") }
        guard let profile = candidates.first else { throw ToolError("No matching cluster. Use list_slurm_clusters or configure a cluster in Slurm Monitor.") }
        guard let snapshot = profile.state.snapshot else {
            return try content(["cluster": profile.info(now: now), "jobs": NSNull(), "message": "No cached snapshot yet. Open Slurm Monitor and let this cluster refresh."])
        }
        var jobs: [[String: Any]] = []
        let total = (filter == "all" || filter == "running" ? snapshot.running.count : 0)
                  + (filter == "all" || filter == "pending" ? snapshot.pending.count : 0)
                  + (filter == "all" || filter == "failed" ? snapshot.failures.count : 0)
        var skipped = offset
        let encoder = JSONEncoder()
        func append<T: Encodable>(_ records: [T], state: String) throws {
            if jobs.count == limit { return }
            if skipped >= records.count { skipped -= records.count; return }
            for record in records.dropFirst(skipped).prefix(limit - jobs.count) {
                var row = try JSONSerialization.jsonObject(with: encoder.encode(record)) as? [String: Any] ?? [:]
                row["queueState"] = state
                jobs.append(row)
            }
            skipped = 0
        }
        if filter == "all" || filter == "running" { try append(snapshot.running, state: "running") }
        if filter == "all" || filter == "pending" { try append(snapshot.pending, state: "pending") }
        if filter == "all" || filter == "failed" { try append(snapshot.failures, state: "failed") }
        let next: Any = offset < total && jobs.count < total - offset ? offset + jobs.count as Any : NSNull()
        return try content(["cluster": profile.info(now: now), "jobs": jobs, "total": total,
                            "nextOffset": next, "counts": ["running": snapshot.running.count, "pending": snapshot.pending.count,
                                                           "failed24h": snapshot.failures.count]])
    }

    private func string(_ args: [String: Any], _ key: String) throws -> String? {
        guard let value = args[key] else { return nil }
        guard let string = value as? String, !string.isEmpty else { throw ToolError("\(key) must be a nonempty string.") }
        return string
    }

    private func integer(_ args: [String: Any], _ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let value = args[key] else { return fallback }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let integer = Int(number.stringValue), range.contains(integer) else {
            throw ToolError("\(key) must be an integer between \(range.lowerBound) and \(range.upperBound).")
        }
        return integer
    }

    private func content(_ payload: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
    }
}
