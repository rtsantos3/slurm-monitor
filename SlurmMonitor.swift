import AppKit
import SwiftUI

@main
struct SlurmMonitorApp: App {
    @NSApplicationDelegateAdaptor(MonitorAppDelegate.self) private var app

    var body: some Scene {
        MenuBarExtra {
            ClusterMenu(app: app)
        } label: {
            Image(systemName: "server.rack").accessibilityLabel("Slurm Monitor")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor @Observable
final class MonitorAppDelegate: NSObject, NSApplicationDelegate {
    let workspace = ClusterWorkspace()
    private var dashboard: NSWindow?
    private var mcpSetupPanel: NSPanel?
    #if APP_STORE
    private(set) var reviewDemoStore: MonitorStore?
    #endif
    var dashboardTab: DashboardTab = .current
    var dashboardSheet: DashboardSheet?
    private(set) var panelSize: PanelOverviewSize = .large

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let settings = launchSettings() {
            #if APP_STORE
            _ = workspace.add(settings)
            #else
            if workspace.active.state.settings.host.isEmpty { workspace.active.apply(settings) }
            else { _ = workspace.add(settings) }
            #endif
        }
        workspace.start()
        if notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == true,
           workspace.active.state.settings.host.isEmpty {
            showDashboard(sheet: .connection)
        }
    }

    #if APP_STORE
    func applicationWillTerminate(_ notification: Notification) {
        StoreSSH.stopAll()
    }
    #endif

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Reopening the menu-bar app isn't a request for a dashboard.
        false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first(where: { MonitorLink.destination(of: $0) != nil }),
              let destination = MonitorLink.destination(of: url) else { return }
        let store = MonitorLink.cluster(in: url).flatMap(workspace.store) ?? workspace.active
        switch destination {
        case .monitor, .dashboard: showDashboard(for: store.id)
        case .running: showDashboard(.running, for: store.id)
        case .logs: showDashboard(.logs, for: store.id)
        case .cron: showDashboard(.cron, for: store.id)
        case .refresh: store.refresh()
        }
    }

    func showDashboard(_ tab: DashboardTab = .current, for id: UUID? = nil, sheet: DashboardSheet? = nil) {
        #if APP_STORE
        reviewDemoStore = nil
        #endif
        if let id { workspace.select(id) }
        workspace.active.refresh()
        dashboardTab = tab
        dashboardSheet = sheet
        presentDashboard()
    }

    #if APP_STORE
    func showReviewDemo() {
        dashboardSheet = nil
        dashboardTab = .current
        reviewDemoStore = StoreReviewDemo.makeStore()
        presentDashboard()
    }

    fileprivate func exitReviewDemo() {
        reviewDemoStore = nil
        dashboardTab = .current
        presentDashboard()
    }
    #endif

    private func presentDashboard() {
        if dashboard == nil {
            let window = DashboardWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 453),
                                         styleMask: [.closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.isRestorable = false
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isMovableByWindowBackground = true
            window.hasShadow = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentMinSize = NSSize(width: 380, height: 270)
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            #if APP_STORE
            let hosting = FirstClickHostingView(rootView: StorePanelRoot(app: self))
            #else
            let hosting = FirstClickHostingView(rootView: ClusterDashboard(app: self))
            #endif
            hosting.sizingOptions = []
            window.contentView = hosting
            if !window.setFrameUsingName("SlurmDesktop", force: true) { window.center() }
            panelSize = window.frame.width < 420 ? .small : window.frame.width < 500 ? .medium : .large
            window.setFrameAutosaveName("SlurmDesktop")
            dashboard = window
        }
        updateTitle()
        dashboard?.level = dashboardTab == .current && dashboardSheet == nil
            ? .init(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1) : .normal
        NSApp.activate(ignoringOtherApps: true)
        dashboard?.makeKeyAndOrderFront(nil)
    }

    func resizePanel(_ size: PanelOverviewSize) {
        guard let window = dashboard else { return }
        let dimensions: CGSize = switch size {
        case .small: CGSize(width: 380, height: 270)
        case .medium: CGSize(width: 465, height: 340)
        case .large: CGSize(width: 520, height: 453)
        }
        let frame = window.frame
        panelSize = size
        window.setFrame(NSRect(x: frame.maxX - dimensions.width, y: frame.maxY - dimensions.height,
                               width: dimensions.width, height: dimensions.height), display: true)
    }

    func closeDashboard() {
        dashboard?.close()
        dashboard = nil
        #if APP_STORE
        reviewDemoStore = nil
        #endif
    }

    func addCluster() {
        showDashboard(sheet: workspace.active.state.settings.host.isEmpty ? .connection : .add)
    }

    func showMCPSetup() {
        if mcpSetupPanel == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow],
                                backing: .buffered, defer: false)
            panel.title = "Slurm MCP Setup"
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = true
            let hosting = NSHostingView(rootView: MCPSetupPopup {
                [weak panel] in panel?.close()
            })
            panel.contentView = hosting
            panel.setContentSize(hosting.fittingSize)
            panel.center()
            mcpSetupPanel = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        mcpSetupPanel?.makeKeyAndOrderFront(nil)
    }

    func saveNewCluster(_ settings: MonitorSettings) -> Bool {
        guard let store = workspace.add(settings) else { return false }
        showDashboard(for: store.id)
        return true
    }

    func updateTitle() {
        #if APP_STORE
        if reviewDemoStore != nil {
            dashboard?.title = "Slurm Monitor — Offline Example"
            return
        }
        #endif
        let store = workspace.active
        dashboard?.title = store.state.settings.host.isEmpty ? "Slurm Monitor" : "Slurm Monitor — \(store.label)"
    }

    func remove(_ id: UUID) {
        workspace.remove(id)
        guard workspace.store(id) == nil else { return }
        showDashboard()
    }

    func selectCluster(_ id: UUID) {
        #if APP_STORE
        if reviewDemoStore != nil {
            showDashboard(for: id)
            return
        }
        #endif
        guard workspace.active.id != id else { return }
        dashboardSheet = nil
        workspace.select(id)
        updateTitle()
    }

    private func launchSettings() -> MonitorSettings? {
        var host: String?, user: String?, interval: Int?
        let args = CommandLine.arguments.dropFirst()
        for (key, value) in zip(args, args.dropFirst()) {
            switch key {
            case "--host": host = value
            case "--user": user = value
            case "--interval": if let seconds = Int(value), (15...3600).contains(seconds) { interval = seconds }
            default: break
            }
        }
        guard host != nil || user != nil || interval != nil else { return nil }
        let current = workspace.active.state.settings
        var settings = workspace.stores.first(where: { $0.state.settings.host == (host ?? current.host) })?.state.settings
            ?? MonitorSettings()
        settings.host = host ?? current.host
        if let user { settings.user = user }
        if let interval { settings.interval = interval }
        return settings
    }
}

private final class DashboardWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
}

struct MonitorGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if reduceTransparency { monitorBackground }
            else { MonitorBackdrop().overlay(monitorBackground.opacity(0.50)) }
        }
        .allowsHitTesting(false)
    }
}

private struct MonitorBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

#if APP_STORE
private struct StorePanelRoot: View {
    @Bindable var app: MonitorAppDelegate

    var body: some View {
        if let example = app.reviewDemoStore {
            StoreReviewDemoPanel(store: example, size: app.panelSize, tab: $app.dashboardTab,
                                 onExit: app.exitReviewDemo, onClose: app.closeDashboard)
                .background { MonitorGlass().clipShape(RoundedRectangle(cornerRadius: 14)) }
        } else {
            ClusterDashboard(app: app)
        }
    }
}
#endif
