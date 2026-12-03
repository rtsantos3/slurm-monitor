import Foundation

@main
struct MCPMain {
    @MainActor static func main() throws {
        let server = SlurmMCPServer(files: .live)
        let stdout = FileHandle.standardOutput
        while let line = readLine() {
            guard let response = server.respond(to: line) else { continue }
            var data = try JSONSerialization.data(withJSONObject: response)
            data.append(0x0a)
            try stdout.write(contentsOf: data)
        }
    }
}
