import Foundation

// DTO keys use JSONDecoder.convertFromSnakeCase. IDs are opaque and local to the API.
struct Listing<Item: Decodable>: Decodable {
    let items: [Item]
    let coverage: String?
    let issues: [String]?
}
struct Place: Decodable, Identifiable, Hashable {
    let stopId, name: String
    let reviewed: Bool
    let distanceM: Int?
    var id: String { stopId }
}
struct Platform: Decodable, Identifiable, Hashable {
    let platformId, stopId, label: String
    let lat, lon: Double
    var id: String { platformId }
}
struct Line: Decodable, Identifiable, Hashable {
    let routeId, number, name, transportType, carrier: String
    var id: String { routeId }
}
struct Variant: Decodable, Identifiable, Hashable {
    let variantId, directionId, destination, sequence: String
    var id: String { variantId }
}
struct Waypoint: Decodable, Identifiable, Hashable {
    let position: Int
    let stopId, platformId: String?
    let name: String
    var canExit: Bool? = nil
    var id: Int { position }

    static func downstream(of platform: String, on points: [Self]) -> [Self] {
        guard let i = points.firstIndex(where: { $0.platformId == platform }) else { return [] }
        return points.dropFirst(i + 1).filter { $0.canExit != false }
    }
}
struct Provider: Decodable, Identifiable {
    let providerId, state: String
    let capabilities: [String]
    let requests, errors, lastResponseMs: Int?
    var id: String { providerId }
}
struct Health: Decodable { let status: String }
struct PlatformReport: Decodable {
    let platformId, status: String
    let issues: [String]?
}
struct Snapshot: Decodable {
    let asOf: Date
    let partial: Bool
    let platforms: [PlatformReport]
    let arrivals: [Arrival]
    // Only used when there are no eligible rows at the current clock time.
    var emptyMessage: String {
        if platforms.contains(where: { $0.status == "catalog_only" }) { return "Только маршрут. Время посадки можно внести в настройках площадки." }
        if platforms.contains(where: { $0.status == "plan_finished" }) { return "В вашем расписании нет подходящих рейсов." }
        if arrivals.contains(where: { $0.status == "available" || $0.status == "stale" })
            || platforms.contains(where: { $0.status == "stale" }) {
            return "Прогноз устарел или время выхода уже прошло."
        }
        if !platforms.isEmpty && platforms.allSatisfy({ $0.status == "empty" }) {
            return "Нет ближайших подходящих рейсов."
        }
        return "Нет данных для выбранного табло."
    }

    func upcoming(at now: Date) -> [Arrival] {
        // Preserve the server's ordering. Never extend the life of a snapshot.
        arrivals.filter { $0.visible(at: now) }
    }
}
struct Arrival: Decodable {
    let providerId, stopId, routeId: String
    let tripId, number, destination, pathId: String?
    let fetchedAt: Date
    let sourceUpdatedAt, validUntil, scheduledArrivalAt, estimatedArrivalAt, effectiveArrivalAt: Date?
    let sourceType: String
    let isStale: Bool
    let cancelled: Bool?
    let stopName, platformId: String
    let variantId, directionId: String?
    let direction, nextStop, transportType: String
    let leaveAt: Date?
    let origin, status: String

    var sourceLabel: String {
        if cancelled == true || status == "cancelled" { return "Отменён" }
        if providerId == "personal" { return "Моё расписание" }
        if origin == "unknown_origin" { return "Источник не подтверждён" }
        switch sourceType {
        case "realtime" where origin == "telemetry" && !isStale: return "По движению"
        case "schedule": return "≈ По расписанию"
        case "cached_schedule": return "≈ Сохранённое расписание"
        default: return "Нет данных"
        }
    }

    func visible(at now: Date) -> Bool {
        guard status == "available", cancelled != true,
              let until = validUntil, until > now, let eta = effectiveArrivalAt, eta > now,
              let leave = leaveAt, leave >= now else { return false }
        switch sourceType {
        case "realtime": return origin == "telemetry" && !isStale
        case "schedule", "cached_schedule": return origin == "plan"
        default: return false
        }
    }
}

enum ClockText {
    static func minutes(until date: Date, now: Date) -> Int {
        max(0, Int(ceil(date.timeIntervalSince(now) / 60)))
    }
    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.timeZone = TimeZone(identifier: "Europe/Moscow")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
