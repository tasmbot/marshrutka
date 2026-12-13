import Foundation

struct BoardRequest: Encodable {
    struct Panel: Encodable {
        let platformId: String
        let routeIds, variantIds: [String]
        let walkMinutes: Int
        let towards, destinationStopId: String?
    }
    let platforms: [Panel]
    let limit: Int
    init(_ board: Board) {
        platforms = board.platforms.map {
            Panel(platformId: $0.platformId, routeIds: $0.lines.keys.sorted(),
                  variantIds: $0.variants.keys.sorted(), walkMinutes: $0.walkMinutes,
                  towards: $0.towards, destinationStopId: $0.destinationStopId)
        }
        limit = board.limit
    }
}
enum APIError: Error, LocalizedError {
    case address, invalidResponse, malformed, status(Int), limited(Date)
    var errorDescription: String? {
        switch self {
        case .address: return "Проверьте адрес сервера и порт."
        case .invalidResponse: return "Сервер не вернул HTTP-ответ."
        case .malformed: return "Не удалось прочитать ответ API v1."
        case .status(let code): return "Ошибка сервера HTTP \(code)."
        case .limited(let until): return "Лимит запросов. Повтор после \(ClockText.time(until)) МСК."
        }
    }
}
protocol TransportAPI {
    func load(_ board: Board) async throws -> Snapshot
}
struct APIClient: TransportAPI {
    let address: String
    #if PUBLIC_ZIP
    var session: URLSession = DesktopHTTP.session
    #else
    var session: URLSession = .shared
    #endif

    var local: Bool { address.isEmpty }
    var base: URL? {
        guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(parts.scheme?.lowercased()), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/", (1...65535).contains(parts.port ?? 80) else { return nil }
        #if STANDALONE
        guard parts.scheme == "https" || ["127.0.0.1", "localhost", "[::1]"].contains(host) else { return nil }
        #endif
        return parts.url
    }
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { input in
            let value = try input.singleValueContainer().decode(String.self)
            let parser = ISO8601DateFormatter()
            parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = parser.date(from: value) { return date }
            parser.formatOptions = [.withInternetDateTime]
            if let date = parser.date(from: value) { return date }
            throw APIError.malformed
        }
        do { return try decoder.decode(type, from: data) }
        catch { throw APIError.malformed }
    }
    static func retryDate(_ value: String?, now: Date) -> Date {
        if let raw = value, let seconds = TimeInterval(raw), seconds.isFinite, seconds >= 0 {
            return now.addingTimeInterval(seconds)
        }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        return date.date(from: value ?? "") ?? now.addingTimeInterval(60)
    }

    private func send<T: Decodable>(_ path: String, query: [String: String] = [:], post: BoardRequest? = nil) async throws -> T {
        guard let base, var c = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false) else {
            throw APIError.address
        }
        if !query.isEmpty { c.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = c.url else { throw APIError.address }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 40)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let post {
            request.httpMethod = "POST"
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            request.httpBody = try encoder.encode(post)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 429 || (http.statusCode == 503 && http.value(forHTTPHeaderField: "Retry-After") != nil) {
            throw APIError.limited(Self.retryDate(http.value(forHTTPHeaderField: "Retry-After"), now: Date()))
        }
        guard (200...299).contains(http.statusCode) else { throw APIError.status(http.statusCode) }
        return try Self.decode(T.self, data)
    }

    func health() async throws -> Health { try await send("health") }
    func ready() async throws -> Health { try await send("ready") }
    func providers() async throws -> [Provider] { try await send("api/v1/providers") }
    func search(_ term: String, route: String? = nil) async throws -> Listing<Place> {
        #if PUBLIC_ZIP
        if local, route == nil, !FileManager.default.fileExists(atPath: LocalCatalog.importURL.path),
           let server = await LocalServer.shared.ticket,
           let result: Listing<Place> = try? await server.get("api/v1/stops/search", term: term) {
            return result
        }
        #endif
        if local { return try LocalCatalog.bundled.get().search(term, route: route) }
        var query = ["q": term]
        if let route { query["route_id"] = route }
        return try await send("api/v1/stops/search", query: query)
    }
    func nearby(lat: Double, lon: Double, radius: Int) async throws -> Listing<Place> {
        if local { return try LocalCatalog.bundled.get().nearby(lat: lat, lon: lon, radius: radius) }
        return try await send("api/v1/stops/nearby", query: ["lat": String(lat), "lon": String(lon), "radius": String(radius)])
    }
    func stop(_ id: String) async throws -> Place {
        if local { return try LocalCatalog.bundled.get().place(id) }
        return try await send("api/v1/stops/\(id)") }
    func sides(_ id: String) async throws -> Listing<Platform> {
        if local { return try LocalCatalog.bundled.get().sides(id) }
        return try await send("api/v1/stops/\(id)/platforms") }
    func lines(_ id: String, platform: String) async throws -> Listing<Line> {
        if local {
            return Listing(items: try LocalCatalog.bundled.get().serving(platform).map(\.line),
                           coverage: "partial", issues: ["catalog_only"])
        }
        return try await send("api/v1/stops/\(id)/routes", query: ["platform_id": platform])
    }
    func routes(_ term: String) async throws -> Listing<Line> {
        #if PUBLIC_ZIP
        if local, !FileManager.default.fileExists(atPath: LocalCatalog.importURL.path),
           let server = await LocalServer.shared.ticket,
           let result: Listing<Line> = try? await server.get("api/v1/routes/search", term: term) {
            return result
        }
        #endif
        if local { return try LocalCatalog.bundled.get().lookup(term) }
        return try await send("api/v1/routes/search", query: ["q": term]) }
    func variants(_ id: String) async throws -> Listing<Variant> {
        if local { return try LocalCatalog.bundled.get().variants(id) }
        return try await send("api/v1/routes/\(id)/variants") }
    func points(_ line: String, variant: String) async throws -> Listing<Waypoint> {
        if local { return try LocalCatalog.bundled.get().points(line, variant: variant) }
        return try await send("api/v1/routes/\(line)/stops", query: ["variant_id": variant])
    }
    func load(_ board: Board) async throws -> Snapshot {
        #if PUBLIC_ZIP
        if board.local, !board.platforms.contains(where: { $0.id.hasPrefix("osm-n-file-") }),
           let server = await LocalServer.shared.ticket,
           let snapshot: Snapshot = try? await server.get("api/v1/boards/arrivals", board: board) {
            return snapshot
        }
        #endif
        if board.local { return try LocalCatalog.bundled.get().board(board, at: .now) }
        guard !local else { throw APIError.address }
        return try await send("api/v1/boards/arrivals", post: BoardRequest(board))
    }
}
