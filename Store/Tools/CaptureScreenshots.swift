import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

// Standalone asset generator. Compile with the host's panel and Store transport sources, not the app entry point.
// Does not start a workspace, order a window on screen, read profiles or access the display's pixels.
@main @MainActor
struct CaptureScreenshots {
    static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        let store = StoreReviewDemo.makeStore()
        for (tab, name) in [(DashboardTab.current, "01-Mac-Overview"), (.running, "02-Mac-Queue")] {
            let panel = StoreReviewDemoPanel(store: store, size: .large, tab: .constant(tab),
                                            onExit: { app.terminate(nil) }, onClose: { app.terminate(nil) })
                .frame(width: 720, height: 450)
                // Solid panel material, as with Reduce Transparency, for an opaque Store image.
                .background(monitorBackground)
                .environment(\.locale, Locale(identifier: "en_US"))
            try capture(panel, to: output.appendingPathComponent(name).appendingPathExtension("png"))
        }
    }

    static func capture(_ panel: some View, to url: URL) throws {
        let rect = NSRect(x: 0, y: 0, width: 720, height: 450)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.appearance = NSAppearance(named: .darkAqua)
        let hosting = NSHostingView(rootView: panel)
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        window.contentView = hosting
        window.setContentSize(rect.size)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        hosting.displayIfNeeded()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1440, pixelsHigh: 900, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 1440, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        rep.size = rect.size
        hosting.cacheDisplay(in: rect, to: rep)
        guard let captured = rep.cgImage else { throw CocoaError(.fileReadCorruptFile) }
        context.draw(captured, in: CGRect(x: 0, y: 0, width: 1440, height: 900))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        window.close()
    }
}
