import Foundation

/// ODbL catalog built from OSM route relations. IDs are intentionally not API IDs.
struct LocalCatalog: Decodable {
    struct Node: Decodable { let name: String; let lat, lon: Double }
    struct Point: Decodable { let id: String; let board, exit: Bool }
    struct Route: Decodable {
        let id, number, mode, operatorName, from, to: String
        let points: [Point]
        var line: Line {
            Line(routeId: id, number: number, name: from + " → " + to,
                 transportType: mode, carrier: operatorName)
        }
    }
    let nodes: [String: Node]
    let routes: [Route]

    private static let base: Result<Self, Error> = Result {
        guard let url = Bundle.main.url(forResource: "Moscow", withExtension: "json") else {
            throw APIError.malformed
        }
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard !value.routes.isEmpty, !value.nodes.isEmpty else { throw APIError.malformed }
        return value
    }

    static let importURL = URL.applicationSupportDirectory.appending(path: DiskStore.directory + "/routes.json")

    static var bundled: Result<Self, Error> {
        Result {
            let osm = try base.get()
            guard FileManager.default.fileExists(atPath: importURL.path) else { return osm }
            return try osm.merging(try Data(contentsOf: importURL))
        }
    }

    struct Import: Codable {
        struct Stop: Codable, Equatable { let id, name: String; let lat, lon: Double }
        let id, path_id, number, destination: String
        let stops: [Stop]
    }

    func merging(_ data: Data) throws -> Self {
        guard data.count <= 5_000_000 else { throw APIError.malformed }
        let entries = try JSONDecoder().decode([Import].self, from: data)
        guard (1...500).contains(entries.count) else { throw APIError.malformed }
        var copy = self.nodes
        var extended = routes
        var seen = Set<String>()
        for item in entries {
            guard UUID(uuidString: item.id) != nil, UUID(uuidString: item.path_id) != nil,
                  seen.insert(item.path_id.lowercased()).inserted,
                  (1...24).contains(item.number.count), (1...160).contains(item.destination.count),
                  (2...500).contains(item.stops.count), let first = item.stops.first else { throw APIError.malformed }
            var points = [Point]()
            for (index, stop) in item.stops.enumerated() {
                guard UUID(uuidString: stop.id) != nil, (1...160).contains(stop.name.count),
                      (54...57.5).contains(stop.lat), (35...40.5).contains(stop.lon) else { throw APIError.malformed }
                let key = "osm-n-file-" + stop.id.lowercased()
                if let existing = copy[key], existing.name != stop.name || existing.lat != stop.lat || existing.lon != stop.lon {
                    throw APIError.malformed
                }
                copy[key] = Node(name: stop.name, lat: stop.lat, lon: stop.lon)
                points.append(Point(id: key, board: index + 1 < item.stops.count && !points.contains { $0.id == key }, exit: true))
            }
            extended.append(Route(id: "file-" + item.id.lowercased() + "-" + item.path_id.lowercased(),
                number: item.number, mode: "unknown", operatorName: "Личный файл", from: first.name,
                to: item.destination, points: points))
        }
        return Self(nodes: copy, routes: extended)
    }

    // Only the stops and the path are kept. No raw time, traces, tokens or source response.
    @discardableResult
    static func install(_ data: Data, to url: URL = importURL) throws -> Int {
        guard data.count <= 5_000_000 else { throw APIError.malformed }
        let existing = FileManager.default.fileExists(atPath: url.path)
            ? try JSONDecoder().decode([Import].self, from: Data(contentsOf: url)) : []
        let incoming = try JSONDecoder().decode([Import].self, from: data)
        guard !incoming.isEmpty else { throw APIError.malformed }
        let paths = Set(incoming.map { $0.path_id.lowercased() })
        let combined = existing.filter { !paths.contains($0.path_id.lowercased()) } + incoming
        let encoded = try JSONEncoder().encode(combined)
        _ = try Self(nodes: [:], routes: []).merging(encoded)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded.write(to: url, options: .atomic)
        return incoming.count
    }

    static func canonical(_ term: String) -> String {
        let key = term.lowercased().replacingOccurrences(of: "ё", with: "е")
            .filter { !$0.isWhitespace && $0 != "№" }
        if key.last == "k", key.dropLast().last?.isNumber == true { return key.dropLast() + "к" }
        return key
    }

    func lookup(_ term: String) -> Listing<Line> {
        let key = Self.canonical(term)
        let matches = routes.lazy.filter { route in
            guard !key.isEmpty else { return false }
            if Self.canonical(route.number) == key { return true }
            if key.contains(where: \.isNumber) { return false }
            return Self.canonical(route.from + " " + route.to).contains(key)
        }
        return listing(matches.prefix(100).map(\.line))
    }

    func place(_ id: String) throws -> Place {
        guard let node = nodes[id] else { throw APIError.status(404) }
        return Place(stopId: id, name: node.name, reviewed: false, distanceM: nil)
    }

    func search(_ term: String, route: String?) -> Listing<Place> {
        let key = Self.canonical(term)
        let served = route.map { code in Set(routes.first { $0.id == code }?.points.map(\.id) ?? []) }
        let places = nodes.compactMap { id, node -> Place? in
            guard served?.contains(id) != false, Self.canonical(node.name).contains(key) else { return nil }
            return try? place(id)
        }.sorted { ($0.name.count, $0.name, $0.id) < ($1.name.count, $1.name, $1.id) }
        return listing(Array(places.prefix(100)))
    }

    func nearby(lat: Double, lon: Double, radius: Int) -> Listing<Place> {
        let items = nodes.compactMap { id, point -> Place? in
            let dy = (point.lat - lat) * 111_195
            let dx = (point.lon - lon) * 111_195 * cos((point.lat + lat) * .pi / 360)
            let distance = Int(hypot(dx, dy).rounded())
            guard distance <= radius else { return nil }
            return Place(stopId: id, name: point.name, reviewed: false, distanceM: distance)
        }.sorted { ($0.distanceM ?? 0) < ($1.distanceM ?? 0) }
        return listing(Array(items.prefix(100)))
    }

    func serving(_ id: String) -> [Route] {
        routes.filter { route in route.points.contains { $0.id == id && $0.board } }
    }

    func sides(_ id: String) throws -> Listing<Platform> {
        guard let point = nodes[id] else { throw APIError.status(404) }
        let labels = serving(id).prefix(3).map { $0.number + " → " + $0.to }
        if labels.isEmpty { return listing([]) }
        return listing([Platform(platformId: id, stopId: id, label: labels.joined(separator: " · "),
                                 lat: point.lat, lon: point.lon)])
    }

    func variants(_ line: String) throws -> Listing<Variant> {
        guard let route = routes.first(where: { $0.id == line }) else { throw APIError.status(404) }
        return listing([Variant(variantId: line, directionId: line, destination: route.to, sequence: "osm")])
    }

    func points(_ line: String, variant: String) throws -> Listing<Waypoint> {
        guard line == variant, let route = routes.first(where: { $0.id == line }) else {
            throw APIError.status(404)
        }
        return listing(route.points.enumerated().map { index, point in
            Waypoint(position: index + 1, stopId: point.id, platformId: point.board ? point.id : nil,
                     name: nodes[point.id]?.name ?? "Без названия", canExit: point.exit)
        })
    }

    private func listing<T: Decodable>(_ items: [T]) -> Listing<T> {
        Listing(items: items, coverage: "partial", issues: ["catalog_only"])
    }

    func board(_ board: Board, at now: Date) -> Snapshot {
        var reports = [PlatformReport]()
        var rows = [Arrival]()
        for side in board.platforms {
            let start = rows.count
            if let plan = side.localPlan, side.variants.count == 1, side.variants[plan.route] != nil,
               side.lines[plan.route] != nil,
               let route = serving(side.id).first(where: { $0.id == plan.route }),
               let index = route.points.firstIndex(where: { $0.id == side.id && $0.board }) {
                let next = nodes[route.points[index + 1].id]?.name ?? ""
                for at in plan.times {
                    let leave = at.addingTimeInterval(-Double(side.walkMinutes) * 60)
                    guard at > now, leave >= now else { continue }
                    rows.append(Arrival(providerId: "personal", stopId: side.stopId, routeId: route.id,
                        tripId: nil, number: route.number, destination: route.to, pathId: route.id,
                        fetchedAt: plan.entered, sourceUpdatedAt: nil, validUntil: at, scheduledArrivalAt: at,
                        estimatedArrivalAt: nil, effectiveArrivalAt: at, sourceType: "cached_schedule",
                        isStale: false, cancelled: false, stopName: side.stopName, platformId: side.id,
                        variantId: route.id, directionId: route.id, direction: route.to, nextStop: next,
                        transportType: route.mode, leaveAt: leave, origin: "plan", status: "available"))
                }
            }
            reports.append(PlatformReport(platformId: side.id,
                status: rows.count > start ? "available" : (side.localPlan == nil ? "catalog_only" : "plan_finished"),
                issues: ["osm_metadata"]))
        }
        rows.sort { ($0.effectiveArrivalAt ?? .distantFuture) < ($1.effectiveArrivalAt ?? .distantFuture) }
        return Snapshot(asOf: now, partial: reports.contains { $0.status != "available" },
                        platforms: reports, arrivals: Array(rows.prefix(board.limit)))
    }
}

struct PersonalPlan: Codable, Equatable {
    let route: String
    let times: [Date]
    let entered: Date

    static func parse(_ raw: String, day: Date) -> [Date]? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        let start = calendar.startOfDay(for: day)
        var values = Set<Date>()
        for item in raw.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }) {
            let parts = item.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
                  parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
                  let hour = Int(parts[0]), let minute = Int(parts[1]),
                  (0...23).contains(hour), (0...59).contains(minute), values.count < 500 else { return nil }
            values.insert(start.addingTimeInterval(Double(hour * 3600 + minute * 60)))
        }
        return values.isEmpty ? nil : values.sorted()
    }
}
