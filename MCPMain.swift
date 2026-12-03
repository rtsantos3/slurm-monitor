#if APP_STORE
import Darwin
import MachO
#endif
import Foundation

@main
struct MCPMain {
    #if APP_STORE
    // A stdio client launches the Mach-O directly, possibly through a symlink.
    // Read the helper's own processed Info.plist, not the host app's or the client's.
    private static func helperBundle() -> Bundle? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        guard size > 0 else { return nil }
        var path = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&path, &size) == 0 else { return nil }
        let executable = URL(fileURLWithFileSystemRepresentation: path, isDirectory: false, relativeTo: nil).resolvingSymlinksInPath()
        let macOS = executable.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents" else { return nil }
        return Bundle(url: contents.deletingLastPathComponent())
    }
    #endif

    @MainActor static func main() throws {
        #if APP_STORE
        let files: ClusterFiles
        do { files = try .appGroup(in: helperBundle()) }
        catch {
            try FileHandle.standardError.write(contentsOf: Data("SlurmMCP: \(error.localizedDescription)\n".utf8))
            exit(EX_CONFIG)
        }
        let server = SlurmMCPServer(files: files)
        #else
        let server = SlurmMCPServer(files: .live)
        #endif
        let stdout = FileHandle.standardOutput
        while let line = readLine() {
            guard let response = server.respond(to: line) else { continue }
            var data = try JSONSerialization.data(withJSONObject: response)
            data.append(0x0a)
            try stdout.write(contentsOf: data)
        }
    }
}
