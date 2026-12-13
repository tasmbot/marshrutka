import Foundation

struct Boarding: Codable, Equatable, Identifiable {
    let platformId, stopId, stopName, label: String
    var walkMinutes = 5
    var lines: [String: String] = [:]
    var variants: [String: String] = [:]
    var localPlan: PersonalPlan?
    var destinationStopId: String?
    var towards: String?
    var destinationName: String?
    var id: String { platformId }
    var summary: String {
        lines.isEmpty ? "Все маршруты" : lines.values.sorted().joined(separator: ", ")
    }
    mutating func clearDestination() {
        destinationStopId = nil; destinationName = nil; towards = nil
    }
    mutating func clearDirection() {
        localPlan = nil
        variants.removeAll()
        clearDestination()
    }
    mutating func select(_ point: Waypoint) {
        destinationStopId = point.stopId
        towards = point.stopId == nil ? point.name : nil
        destinationName = point.name
    }
}
struct Board: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var platforms: [Boarding] = []
    var limit = 8
    var grouped = false
    var local: Bool { platforms.first?.id.hasPrefix("osm-n") == true }
    var isValid: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...100).contains(trimmed.count) && (1...100).contains(limit)
            && (1...8).contains(platforms.count)
            && Set(platforms.map(\.id)).count == platforms.count
            && platforms.allSatisfy {
                $0.id.hasPrefix("osm-n") == local && (0...180).contains($0.walkMinutes) && $0.lines.count <= 32 && $0.variants.count <= 32
            }
    }
    mutating func put(_ side: Boarding) {
        if let index = platforms.firstIndex(where: { $0.id == side.id }) { platforms[index] = side }
        else { platforms.append(side) }
    }
}
struct Preferences: Codable, Equatable {
    #if STANDALONE
    var server = ""
    #else
    var server = "http://127.0.0.1:8000"
    #endif
    #if PUBLIC_ZIP
    var runLocalServer: Bool?
    #endif
    var interval = 60
    var theme = "system"
    var clock = "both"
    var automatic = true
}
struct Configuration: Codable, Equatable {
    var schema = 1
    var preferences = Preferences()
    var boards: [Board] = []
    var defaultID: UUID?

    mutating func save(_ board: Board) {
        if let i = boards.firstIndex(where: { $0.id == board.id }) { boards[i] = board }
        else { boards.append(board) }
        if defaultID == nil { defaultID = board.id }
    }
    mutating func remove(_ id: UUID) {
        boards.removeAll { $0.id == id }
        if defaultID == id { defaultID = boards.first?.id }
    }
}
protocol ConfigurationStore {
    func read() throws -> Configuration
    func write(_ value: Configuration) throws
}
struct DiskStore: ConfigurationStore {
    let file: URL
    #if PUBLIC_ZIP
    static let directory = "MarshrutkaDesktop"
    #elseif STANDALONE
    static let directory = "MarshrutkaBeta"
    #else
    static let directory = "Marshrutka"
    #endif
    init(file: URL = URL.applicationSupportDirectory.appending(path: DiskStore.directory + "/boards.json")) {
        self.file = file
    }
    func read() throws -> Configuration {
        guard FileManager.default.fileExists(atPath: file.path) else { return Configuration() }
        let value = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: file))
        guard value.schema == 1, value.boards.allSatisfy(\.isValid),
              Set(value.boards.map(\.id)).count == value.boards.count else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }
    func write(_ value: Configuration) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
}
