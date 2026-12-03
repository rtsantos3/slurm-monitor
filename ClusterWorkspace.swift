import Foundation
import Observation
import ServiceManagement
import WidgetKit

@MainActor @Observable
final class ClusterWorkspace {
    private(set) var index: ClusterIndex
    private(set) var stores: [MonitorStore] = []
    var error: String?
    private(set) var loginEnabled = SMAppService.mainApp.status == .enabled

    @ObservationIgnored private let storage: Result<ClusterFiles, Error>
    private var files: ClusterFiles { get throws { try storage.get() } }
    @ObservationIgnored private let loadError: String?

    init(files providedFiles: ClusterFiles? = nil) {
        #if APP_STORE
        storage = Result { try providedFiles ?? ClusterFiles.live }
        #else
        storage = .success(providedFiles ?? .live)
        #endif
        do {
            index = try storage.get().open()
            loadError = nil
        } catch {
            index = ClusterIndex()
            loadError = "Could not open saved clusters: \(error.localizedDescription)"
        }
        error = loadError
        if let loadError {
            stores = [makeStore(id: index.selected, state: MonitorState(error: loadError))]
            return
        }
        for id in index.ids {
            do { stores.append(makeStore(id: id, state: try files.read(id))) }
            catch { stores.append(makeStore(id: id, state: MonitorState(error: error.localizedDescription))) }
        }
    }

    var active: MonitorStore { stores.first(where: { $0.id == index.selected }) ?? stores[0] }

    func store(_ id: UUID) -> MonitorStore? { stores.first(where: { $0.id == id }) }

    func start() { for store in stores { store.start() } }

    func select(_ id: UUID) {
        guard index.selected != id, store(id) != nil else { return }
        var next = index
        next.selected = id
        if save(next) { WidgetCenter.shared.reloadTimelines(ofKind: monitorWidgetKind) }
    }

    func canConfigure() -> Bool {
        if let loadError { error = loadError; return false }
        return true
    }

    func add(_ settings: MonitorSettings) -> MonitorStore? {
        guard canConfigure() else { return nil }
        if let existing = stores.first(where: {
            let saved = $0.state.settings
            return saved.host == settings.host && saved.user == settings.user && saved.account == settings.account
        }) {
            existing.apply(settings)
            select(existing.id)
            return existing
        }
        if stores.count == 1, active.state.settings.host.isEmpty {
            active.apply(settings)
            return active
        }
        let id = UUID()
        let state = MonitorState(settings: settings)
        var next = index
        next.add(id)
        do {
            try files.write(state, for: id)
            do { try files.write(next) } catch {
                try? files.discardSnapshot(id)
                throw error
            }
        } catch {
            self.error = error.localizedDescription
            return nil
        }
        let store = makeStore(id: id, state: state)
        stores.append(store)
        index = next
        WidgetCenter.shared.reloadAllTimelines()
        store.start()
        return store
    }

    func remove(_ id: UUID) {
        guard stores.count > 1, let store = store(id) else { return }
        var next = index
        next.remove(id)
        guard save(next) else { return }
        store.stop()
        stores.removeAll { $0.id == id }
        do { try files.discardSnapshot(id) } catch { self.error = error.localizedDescription }
        WidgetCenter.shared.reloadAllTimelines()
    }

    func updateLogin(_ enable: Bool) {
        do {
            if enable { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { self.error = error.localizedDescription }
        loginEnabled = SMAppService.mainApp.status == .enabled
    }

    private func makeStore(id: UUID, state: MonitorState) -> MonitorStore {
        MonitorStore(id: id, state: state) { [weak self] state in
            guard let self else { return }
            try checkWritable()
            try files.write(state, for: id)
            if index.selected == id { WidgetCenter.shared.reloadTimelines(ofKind: monitorWidgetKind) }
        }
    }

    private func checkWritable() throws {
        if let loadError { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: loadError]) }
    }

    private func save(_ next: ClusterIndex) -> Bool {
        guard next != index else { return false }
        do {
            try checkWritable()
            try files.write(next)
            index = next
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
