import SwiftUI

struct LogsPanel: View {
    let snapshot: Snapshot
    let settings: MonitorSettings
    @Binding var jobID: String?
    @ValueState private var reload = 0
    @ValueState private var output: Output?

    private struct Request: Equatable {
        var settings: MonitorSettings
        var jobID: String
        var reload: Int
    }

    private struct Output {
        var request: Request
        var text: String
        var isError: Bool
    }

    private var request: Request? {
        guard let jobID else { return nil }
        var connection = settings
        connection.user = snapshot.user
        connection.account = snapshot.association.account
        return Request(settings: connection, jobID: jobID, reload: reload)
    }

    private var failedJobs: [Failure] {
        var visible = Set(snapshot.running.map(\.id))
        return snapshot.failures.filter { visible.insert($0.jobID).inserted }
    }

    var body: some View {
        let pending = request
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Picker("Job", selection: $jobID) {
                    Text("Select a job").tag(nil as String?)
                    if let jobID, !snapshot.running.contains(where: { $0.id == jobID }),
                       !snapshot.failures.contains(where: { $0.jobID == jobID }) {
                        Text("#\(jobID) (previous selection)").tag(Optional(jobID))
                    }
                    Section("Running") {
                        ForEach(snapshot.running) { job in
                            Text("#\(job.id) · \(job.name)").tag(Optional(job.id))
                        }
                    }
                    Section("Recent failures") {
                        ForEach(failedJobs) { job in
                            Text("#\(job.jobID) · \(job.name) · \(job.state)").tag(Optional(job.jobID))
                        }
                    }
                }
                Button("Reload Log", systemImage: "arrow.clockwise") { reload += 1 }
                    .disabled(pending == nil || output?.request != pending)
            }
            Text("Last 32 KiB per file. Reads stdout and stderr from the SSH login host.")
                .foregroundStyle(.secondary)
            if let output, output.request == pending {
                ScrollView([.horizontal, .vertical]) {
                    Text(output.text)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(output.isError ? Color.yellow : .primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            } else if pending != nil {
                ProgressView("Reading Slurm logs…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Choose a job", systemImage: "doc.text", description: Text("Select a running job or recent failure to read its logs."))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: pending) {
            guard let pending else { return }
            do {
                let text = try await Remote.logs(pending.settings, jobID: pending.jobID)
                try Task.checkCancellation()
                output = Output(request: pending, text: text, isError: false)
            } catch {
                guard !Task.isCancelled else { return }
                output = Output(request: pending, text: error.localizedDescription, isError: true)
            }
        }
    }
}
