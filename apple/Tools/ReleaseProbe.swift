import Foundation

// Compile only for acceptance testing; this file is never part of the application.
@main
struct ReleaseProbe {
    @MainActor static func main() async throws {
        let bundle = URL(fileURLWithPath: CommandLine.arguments[1])
        setbuf(stdout, nil)
        let store = DiskStore(file: bundle.deletingLastPathComponent().appending(path: "profile/boards.json"))
        var profile = try store.read()
        guard profile.preferences.server.isEmpty, profile.preferences.runLocalServer == nil,
              profile.boards.isEmpty else { throw APIError.malformed }
        let backend = LocalServer(helper: bundle.appending(path: "Contents/Helpers/MarshrutkaAPI"))
        backend.apply(profile.preferences)
        guard backend.ticket == nil && !backend.starting else { throw APIError.invalidResponse }
        profile.preferences.runLocalServer = false
        backend.apply(profile.preferences)
        guard backend.ticket == nil && !backend.starting else { throw APIError.invalidResponse }
        print("First run and decline: no process")
        profile.preferences.runLocalServer = true
        try store.write(profile)
        backend.apply(try store.read().preferences)
        defer { backend.stop() }
        for _ in 0..<200 where backend.starting { try await Task.sleep(for: .milliseconds(100)) }
        guard let api = backend.ticket, api.port != 8000 else {
            print("Startup failed:", backend.status)
            throw APIError.invalidResponse
        }
        backend.apply(profile.preferences)
        guard api.port == backend.ticket?.port else { throw APIError.address }
        let health: Health = try await api.get("health")
        let ready: Health = try await api.get("ready")
        let sources: [Provider] = try await api.get("api/v1/providers")
        guard health.status == "ok", ready.status == "ready", sources.count == 2 else { throw APIError.malformed }
        print("Consent, single child", backend.status, health.status, ready.status, sources.map(\.providerId))
        let (_, unauth) = try await URLSession.shared.data(from: URL(string: api.address + "/ready")!)
        guard (unauth as? HTTPURLResponse)?.statusCode == 403 else { throw APIError.invalidResponse }
        // Choose a catalog entry dynamically, independent of anyone's personal route.
        let osm = try JSONDecoder().decode(LocalCatalog.self, from: Data(contentsOf: bundle.appending(path: "Contents/Resources/Moscow.json")))
        guard let route = osm.routes.first(where: { r in
            r.number.allSatisfy(\.isNumber) && !r.number.isEmpty && r.points.first?.board == true
        }), let first = route.points.first, let node = osm.nodes[first.id] else { throw APIError.malformed }
        let lines: Listing<Line> = try await api.get("api/v1/routes/search", term: "№ " + route.number)
        let stops: Listing<Place> = try await api.get("api/v1/stops/search", term: node.name)
        guard !stops.items.isEmpty, let line = lines.items.first(where: { $0.id == route.id }),
              let stop = try osm.points(line.id, variant: line.id).items.first,
              let key = stop.platformId else { throw APIError.malformed }
        var side = Boarding(platformId: key, stopId: key, stopName: stop.name, label: line.name,
                            lines: [line.id: line.number], variants: [line.id: line.name])
        let noTimes: Snapshot = try await api.get("api/v1/boards/arrivals", board: Board(name: "Test", platforms: [side]))
        guard noTimes.arrivals.isEmpty, noTimes.platforms.first?.status == "catalog_only" else { throw APIError.malformed }
        let now = Date()
        side.localPlan = PersonalPlan(route: line.id, times: [-900, 60, 1200, 1200, 2400].map { now.addingTimeInterval($0) }, entered: now)
        let board = Board(name: "Fixture", platforms: [side])
        profile.save(board)
        try store.write(profile)
        let saved = try store.read().boards[0]
        let real: Snapshot = try await api.get("api/v1/boards/arrivals", board: saved)
        guard real.upcoming(at: .now).count == 2,
              real.arrivals.allSatisfy({ $0.providerId == "personal" && $0.origin == "plan" && $0.number == line.number }) else { throw APIError.malformed }
        print("403 no token; OSM route and stop; no imaginary trips; personal fixture: two future boardable departures")
        profile.preferences.server = "https://example.invalid"
        backend.apply(profile.preferences)
        guard backend.ticket == nil else { throw APIError.address }
        try await Task.sleep(for: .seconds(2))
        if (try? await URLSession.shared.data(from: URL(string: api.address + "/ready")!)) != nil { throw APIError.invalidResponse }
        print("Switched away: child socket closed, OK")
    }
}