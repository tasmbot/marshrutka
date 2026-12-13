import Foundation
import Observation

@MainActor @Observable
final class Dashboard {
    private(set) var config: Configuration
    private(set) var selected: UUID?
    enum Surface { case main, menu }
    @ObservationIgnored private var visible = Set<Surface>()
    @ObservationIgnored private var wakeup: Task<Void, Never>?
    var active: Bool { !visible.isEmpty }
    var openBoardRequest = 0
    private(set) var inFlight = Set<UUID>()
    private(set) var snapshots: [UUID: Snapshot] = [:]
    private(set) var notices: [UUID: String] = [:]
    private(set) var retryAfter: Date?
    var storageMessage: String?
    var failureToRead = false

    @ObservationIgnored private let store: ConfigurationStore
    @ObservationIgnored private let factory: (String) -> TransportAPI
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var lastAttempt: [UUID: Date] = [:]
    @ObservationIgnored private var revision: [UUID: Int] = [:]
    @ObservationIgnored private var generation = 0

    init(store: ConfigurationStore = DiskStore(), now: @escaping () -> Date = Date.init,
         factory: @escaping (String) -> TransportAPI = { APIClient(address: $0) }) {
        self.store = store
        self.now = now
        self.factory = factory
        do {
            let config = try store.read()
            self.config = config
            selected = config.defaultID ?? config.boards.first?.id
        } catch {
            config = Configuration()
            failureToRead = true
            storageMessage = "Не удалось прочитать табло. Файл сохранён без изменений."
        }
    }

    var board: Board? { config.boards.first { $0.id == selected } }
    var api: APIClient { APIClient(address: config.preferences.server) }
    var interval: TimeInterval { TimeInterval(max(60, config.preferences.interval)) }

    func select(_ id: UUID?) {
        guard id != selected else { return }
        selected = id
        schedule()
    }

    // One network clock, even when both the main window and the popover are visible.
    func activate(_ value: Bool, surface: Surface = .main) {
        let wasActive = active
        if value { visible.insert(surface) } else { visible.remove(surface) }
        if wasActive != active { schedule() }
    }

    private func schedule() {
        wakeup?.cancel()
        wakeup = nil
        guard active, board != nil else { return }
        wakeup = Task { [weak self] in
            while !Task.isCancelled {
                // A window handoff may cancel the timer, not a request shared by both views.
                guard self?.active == true else { return }
                Task { [weak self] in await self?.refresh() }
                guard self?.config.preferences.automatic == true else { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    @discardableResult
    func change(_ edit: (inout Configuration) -> Void) -> Bool {
        guard !failureToRead else {
            storageMessage = "Исходный файл табло недоступен. Запись отключена."
            return false
        }
        var copy = config
        edit(&copy)
        do {
            try store.write(copy)
            let newServer = copy.preferences.server != config.preferences.server
            for old in config.boards where newServer || !copy.boards.contains(old) {
                revision[old.id, default: 0] += 1
                snapshots[old.id] = nil
                lastAttempt[old.id] = nil
                notices[old.id] = nil
            }
            if newServer { generation += 1; retryAfter = nil }
            config = copy
            if !copy.boards.contains(where: { $0.id == selected }) { selected = copy.defaultID ?? copy.boards.first?.id }
            schedule()
            return true
        } catch {
            storageMessage = "Не удалось записать настройки. Проверьте свободное место."
            return false
        }
    }

    func nextAllowed(for id: UUID) -> Date {
        max(retryAfter ?? .distantPast, lastAttempt[id]?.addingTimeInterval(60) ?? .distantPast)
    }

    func refresh(manual: Bool = false) async {
        guard active, !Task.isCancelled, let board, !inFlight.contains(board.id) else { return }
        let id = board.id
        let now = now()
        guard now >= nextAllowed(for: id) else { return }
        if !manual, let last = lastAttempt[id],
           (!config.preferences.automatic || now.timeIntervalSince(last) < interval) { return }
        let token = revision[id, default: 0]
        let origin = generation
        inFlight.insert(id)
        lastAttempt[id] = now
        defer { inFlight.remove(id) }
        do {
            let snapshot = try await factory(config.preferences.server).load(board)
            guard origin == generation, token == revision[id, default: 0] else { return }
            if Task.isCancelled { lastAttempt[id] = nil; return }
            snapshots[id] = snapshot
            notices[id] = nil
        } catch {
            guard origin == generation, token == revision[id, default: 0] else { return }
            if error is CancellationError || Task.isCancelled || (error as? URLError)?.code == .cancelled {
                lastAttempt[id] = nil
                return
            }
            if case APIError.limited(let until) = error { retryAfter = until }
            notices[id] = Self.describe(error)
        }
    }

    static func describe(_ error: Error) -> String {
        if let message = (error as? APIError)?.errorDescription { return message }
        if let failure = error as? URLError {
            switch failure.code {
            case .timedOut: return "Сервер не ответил вовремя."
            case .notConnectedToInternet: return "Нет сети. Показаны последние доступные данные."
            default: return "Сервер недоступен. Проверьте подключение в настройках."
            }
        }
        return "Не удалось обновить данные."
    }
}
