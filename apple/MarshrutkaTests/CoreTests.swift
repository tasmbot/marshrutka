import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import MarshrutkaCore
#else
@testable import Marshrutka
#endif

// Synthetic API fixture; no real service response.
private let sample = """
{
 "as_of":"2024-01-02T12:43:36.000000+03:00",
 "partial":true,
 "platforms":[
 {"platform_id":"sample-platform","status":"available","issues":[]},
 {"platform_id":"missing","status":"unknown_platform","issues":["unknown_platform"]}],
 "arrivals":[{
 "provider_id":"fixture","stop_id":"sample-stop","route_id":"sample-line","trip_id":"example",
 "number":"7","destination":"Вокзал","path_id":"sample-path",
 "fetched_at":"2024-01-02T09:43:36.000000Z","source_updated_at":null,
 "valid_until":"2024-01-02T09:45:06Z",
 "scheduled_arrival_at":null,"estimated_arrival_at":"2024-01-02T12:53:46+03:00",
 "effective_arrival_at":"2024-01-02T12:53:46+03:00","source_type":"realtime",
 "is_stale":false,"cancelled":false,"stop_name":"Примерная",
 "platform_id":"sample-platform","variant_id":"sample-path","direction_id":"sample-direction",
 "direction":"Вокзал","next_stop":"Парк","transport_type":"bus",
 "leave_at":"2024-01-02T12:48:46+03:00","origin":"telemetry","status":"available"}]
}
"""

private func result(_ json: String = sample) throws -> Snapshot {
    try APIClient.decode(Snapshot.self, Data(json.utf8))
}
private func demo(_ name: String = "К вокзалу") -> Board {
    Board(name: name, platforms: [Boarding(platformId: "sample-platform", stopId: "sample-stop", stopName: "Примерная", label: "К вокзалу")])
}

@Test func timestampsAndNulls() throws {
    let snap = try result()
    let row = try #require(snap.arrivals.first)
    #expect(row.sourceUpdatedAt == nil && row.scheduledArrivalAt == nil)
    #expect(ClockText.time(snap.asOf) == "12:43")
    #expect(abs(snap.asOf.timeIntervalSince(row.fetchedAt)) < 0.01)
    #expect(row.sourceLabel == "По движению")
    #expect(snap.partial && snap.platforms.count == 2 && snap.upcoming(at: snap.asOf).count == 1)
}

@Test func countdownAndDeadline() throws {
    let snap = try result()
    let row = try #require(snap.arrivals.first)
    let expiry = try #require(row.validUntil)
    #expect(row.visible(at: expiry.addingTimeInterval(-1)))
    #expect(!row.visible(at: expiry))
    #expect(ClockText.minutes(until: expiry, now: expiry.addingTimeInterval(-61)) == 2)
    #expect(ClockText.minutes(until: expiry, now: expiry.addingTimeInterval(10)) == 0)
}
@Test func unsupportedOriginsAndExpiry() throws {
    for change in [("telemetry","unknown_origin"), ("realtime","experimental"),
                   ("\"cancelled\":false","\"cancelled\":true"), ("\"is_stale\":false","\"is_stale\":true"),
                   ("\"2024-01-02T09:45:06Z\"","null"), ("12:48:46","12:42:46"), ("12:53:46","12:42:46")] {
        let snap = try result(sample.replacingOccurrences(of: change.0, with: change.1))
        #expect(snap.upcoming(at: snap.asOf).isEmpty)
    }
}
@Test func fallbackIsServerOwned() throws {
    for source in ["schedule", "cached_schedule"] {
        let snap = try result(sample.replacingOccurrences(of: "realtime", with: source)
            .replacingOccurrences(of: "telemetry", with: "plan")
            .replacingOccurrences(of: "\"is_stale\":false", with: "\"is_stale\":true"))
        #expect(snap.upcoming(at: snap.asOf).first?.sourceLabel.contains("≈") == true)
    }
}
@Test func decodeFailure() {
    #expect(throws: APIError.self) { try result("{}") }
}
@Test func routeSequence() {
    let values = [Waypoint(position: 1, stopId: "s1", platformId: "a", name: "Первая"),
                  Waypoint(position: 2, stopId: nil, platformId: nil, name: "Ориентир")]
    #expect(Waypoint.downstream(of: "a", on: values) == [values[1]])
    #expect(Waypoint.downstream(of: "wrong", on: values).isEmpty)
    var panel = demo().platforms[0]
    panel.select(values[1])
    #expect(panel.towards == "Ориентир" && panel.destinationStopId == nil)
    panel.select(values[0])
    #expect(panel.destinationStopId == "s1" && panel.towards == nil)
}
@Test func editingAndRecovery() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let disk = DiskStore(file: folder.appending(path: "boards.json"))
    defer { try? FileManager.default.removeItem(at: folder) }
    var config = try disk.read()
    var board = demo()
    config.save(board)
    board.name = "В город"
    board.platforms[0].walkMinutes = 11
    config.save(board)
    let second = demo("Домой")
    config.save(second)
    config.boards.swapAt(0, 1)
    try disk.write(config)
    let restored = try disk.read()
    #expect(restored == config && restored.boards.count == 2)
    #expect(restored.defaultID == board.id)
    config.remove(board.id)
    #expect(config.defaultID == second.id)
}
@Test func invalidConfigurations() {
    var board = demo()
    board.platforms.append(board.platforms[0])
    #expect(!board.isValid)
    #expect(!demo("  ").isValid)
    #expect(APIClient(address: "file:///tmp/other").base == nil)
    #expect(APIClient(address: "https://example.invalid/?bad=query").base == nil)
}
@Test func retryDelay() {
    let now = Date(timeIntervalSince1970: 0)
    #expect(APIClient.retryDate("120", now: now).timeIntervalSince1970 == 120)
    #expect(APIClient.retryDate("Thu, 01 Jan 1970 00:01:00 GMT", now: now).timeIntervalSince1970 == 60)
}
private final class Memory: ConfigurationStore {
    var value = Configuration()
    func read() throws -> Configuration { value }
    func write(_ value: Configuration) throws { self.value = value }
}
private final class Service: TransportAPI {
    var error: Error?
    var calls = 0
    var delay = false
    func load(_ board: Board) async throws -> Snapshot {
        calls += 1
        if delay { try await Task.sleep(for: .seconds(20)) }
        if let error { throw error }
        return try result()
    }
}
@Test @MainActor func activationSwitchingAndNetworkErrors() async throws {
    let memory = Memory()
    let service = Service()
    let a = demo(), b = demo("Домой")
    memory.value.save(a); memory.value.save(b)
    var now = Date()
    let model = Dashboard(store: memory, now: { now }, factory: { _ in service })
    await model.refresh()
    #expect(service.calls == 0)
    model.activate(true)
    await model.refresh()
    await model.refresh(manual: true)
    #expect(service.calls == 1)
    model.select(b.id)
    await model.refresh()
    #expect(service.calls == 2 && model.snapshots.count == 2)
    model.activate(false)
    now.addTimeInterval(61)
    await model.refresh()
    #expect(service.calls == 2)
    model.activate(true)
    service.error = URLError(.timedOut)
    await model.refresh()
    #expect(service.calls == 3 && model.notices[b.id] != nil && model.snapshots[b.id] != nil)
    model.select(a.id)
    #expect(model.notices[a.id] == nil)
}
@Test @MainActor func staleRequestCancellation() async throws {
    let memory = Memory()
    let service = Service()
    let a = demo()
    memory.value.save(a)
    let model = Dashboard(store: memory, factory: { _ in service })
    model.activate(true)
    service.delay = true
    let current = Task { await model.refresh() }
    while model.inFlight.isEmpty { await Task.yield() }
    await model.refresh()
    current.cancel()
    await current.value
    #expect(model.inFlight.isEmpty && model.snapshots.isEmpty)
    service.delay = false
    await model.refresh()
    #expect(model.snapshots.count == 1)
}
@Test @MainActor func throttle() async throws {
    let memory = Memory()
    let service = Service()
    memory.value.save(demo())
    var now = Date()
    let model = Dashboard(store: memory, now: { now }, factory: { _ in service })
    model.activate(true)
    service.error = APIError.limited(now.addingTimeInterval(200))
    await model.refresh()
    now.addTimeInterval(61)
    await model.refresh(manual: true)
    #expect(service.calls == 1)
    now.addTimeInterval(140)
    service.error = nil
    await model.refresh()
    #expect(service.calls == 2)
}

@Test @MainActor func sharedMenuAndWindowBudget() async throws {
    let store = Memory()
    let service = Service()
    let first = demo(), second = demo("Домой")
    store.value.save(first)
    store.value.save(second)
    store.value.defaultID = second.id
    store.value.preferences.interval = 120
    var clock = Date()
    let model = Dashboard(store: store, now: { clock }, factory: { _ in service })
    model.activate(true, surface: .menu)
    for _ in 0..<100 where model.snapshots[second.id] == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.snapshots[second.id] != nil)
    model.activate(true)
    model.activate(false, surface: .menu)
    #expect(model.active)
    clock.addTimeInterval(59)
    await model.refresh(manual: true)
    #expect(service.calls == 1)
    model.activate(true, surface: .menu)
    model.activate(false)
    clock.addTimeInterval(2)
    await model.refresh()
    #expect(service.calls == 1)
    await model.refresh(manual: true)
    #expect(service.calls == 2)
    model.select(first.id)
    await model.refresh()
    #expect(service.calls == 3 && model.board?.id == first.id)
    model.activate(false, surface: .menu)
    clock.addTimeInterval(121)
    await model.refresh()
    #expect(!model.active && service.calls == 3)
}

@Test @MainActor func menuRespectsDisabledAutomaticRefresh() async {
    let store = Memory()
    let service = Service()
    store.value.save(demo())
    store.value.preferences.automatic = false
    var clock = Date()
    let model = Dashboard(store: store, now: { clock }, factory: { _ in service })
    model.activate(true, surface: .menu)
    await model.refresh()
    model.activate(false, surface: .menu)
    clock.addTimeInterval(125)
    model.activate(true, surface: .menu)
    await model.refresh()
    #expect(service.calls == 1)
    await model.refresh(manual: true)
    #expect(service.calls == 2)
    model.activate(false, surface: .menu)
}

@Test func expiredAndMissingMenuRows() throws {
    let loaded = try result()
    #expect(loaded.upcoming(at: loaded.asOf.addingTimeInterval(100)).isEmpty)
    #expect(loaded.emptyMessage.contains("устарел"))
    for (status, phrase) in [("stale", "устарел"), ("empty", "Нет ближайших"), ("unavailable", "Нет данных")] {
        let blank = Snapshot(asOf: loaded.asOf, partial: false,
                             platforms: [PlatformReport(platformId: "p", status: status, issues: nil)], arrivals: [])
        #expect(blank.emptyMessage.contains(phrase))
    }
}


@Test func personalCatalogImportAndSingleDay() throws {
    let a = LocalCatalog.Import.Stop(id: UUID().uuidString, name: "А", lat: 55.0, lon: 37.0)
    let b = LocalCatalog.Import.Stop(id: UUID().uuidString, name: "Б", lat: 55.1, lon: 37.1)
    let route = LocalCatalog.Import(id: UUID().uuidString, path_id: UUID().uuidString,
                                    number: "36к", destination: "Б", stops: [a, b])
    let data = try JSONEncoder().encode([route])
    let db = try LocalCatalog(nodes: [:], routes: []).merging(data)
    let line = try #require(db.lookup("№ 36K").items.first)
    #expect(db.lookup("36").items.isEmpty && db.lookup("36К").items.count == 1)
    let points = try db.points(line.id, variant: line.id).items
    let key = try #require(points[0].platformId)
    #expect(points.last?.platformId == nil && db.serving(key).count == 1)
    var panel = Boarding(platformId: key, stopId: key, stopName: a.name, label: b.name,
                         lines: [line.id: line.number], variants: [line.id: b.name])
    let now = try #require(ISO8601DateFormatter().date(from: "2024-01-02T21:15:00+03:00"))
    let blank = db.board(Board(name: "Б", platforms: [panel]), at: now)
    #expect(blank.arrivals.isEmpty && blank.platforms.first?.status == "catalog_only")
    #expect(PersonalPlan.parse("24:01", day: now) == nil)
    let times = try #require(PersonalPlan.parse("21:18, 21:30 21:30", day: now))
    #expect(times.count == 2)
    panel.localPlan = PersonalPlan(route: line.id, times: times, entered: now)
    let board = Board(name: "Б", platforms: [panel])
    let snap = db.board(board, at: now)
    #expect(snap.arrivals.count == 1 && snap.arrivals.first?.sourceLabel == "Моё расписание")
    #expect(snap.arrivals.first?.leaveAt == now.addingTimeInterval(600))
    #expect(db.board(board, at: now.addingTimeInterval(86400)).arrivals.isEmpty)
    #expect(throws: APIError.self) {
        try LocalCatalog(nodes: [:], routes: []).merging(JSONEncoder().encode([route, route]))
    }
}

@Test func separateCatalogNamespaces() {
    var mixed = demo()
    mixed.put(Boarding(platformId: "osm-n42", stopId: "osm-n42", stopName: "А", label: "Б"))
    #expect(!mixed.isValid)
    let items = [Waypoint(position: 1, stopId: "a", platformId: "a", name: "А"),
                 Waypoint(position: 2, stopId: "b", platformId: "b", name: "Б", canExit: false),
                 Waypoint(position: 3, stopId: "c", platformId: nil, name: "В", canExit: true)]
    #expect(Waypoint.downstream(of: "a", on: items).map(\.name) == ["В"])
}
