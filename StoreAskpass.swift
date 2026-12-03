#if APP_STORE
import AppKit
import Darwin

@main
struct StoreAskpass {
    @MainActor static func main() {
        let env = ProcessInfo.processInfo.environment
        guard CommandLine.arguments.count == 2, let destination = env["SLURM_SSH_DESTINATION"], !destination.isEmpty else { exit(1) }
        let hint = env["SSH_ASKPASS_PROMPT"]
        if hint == "none" { return } // Non-interactive notification; nothing to send back.
        let prompt = CommandLine.arguments[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let trust = prompt.hasPrefix("The authenticity of host ") && prompt.hasSuffix("(yes/no/[fingerprint])?")
        let confirm = trust || hint == "confirm" || prompt.hasSuffix("continue connecting (yes/no)?")
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let alert = NSAlert()
        if let identity = env["SLURM_SSH_IDENTITY"] { alert.messageText = "Unlock SSH key: \(identity)" }
        else { alert.messageText = trust ? "Verify the new SSH host key" : (confirm ? "Confirm SSH request" : "SSH authentication") }
        alert.informativeText = "Slurm Monitor · \(destination)\n\n" + prompt + (trust ? "\n\nCompare this fingerprint with your administrator through a trusted channel before accepting." : "")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        if confirm {
            // Return/Escape must never accept a new host key by accident.
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
            alert.addButton(withTitle: trust ? "Trust This Key" : "Allow").keyEquivalent = ""
        } else {
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        }
        alert.window.sharingType = .none
        let parent = getppid()
        let deadline = ContinuousClock.now + .seconds(300)
        // ssh may be killed by cancellation, app exit or a timeout while its prompt is modal.
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            if parent <= 1 || getppid() != parent || ContinuousClock.now >= deadline { exit(1) }
        }
        RunLoop.main.add(timer, forMode: .common)
        app.activate()
        let response = alert.runModal()
        timer.invalidate()
        defer { field.stringValue = "" }
        if confirm {
            let allowed = response == .alertSecondButtonReturn
            FileHandle.standardOutput.write(Data((allowed ? "yes\n" : "no\n").utf8))
            if !allowed { exit(1) }
        } else {
            guard response == .alertFirstButtonReturn else { exit(1) }
            FileHandle.standardOutput.write(Data(field.stringValue.utf8))
            FileHandle.standardOutput.write(Data([10]))
        }
    }
}
#endif
