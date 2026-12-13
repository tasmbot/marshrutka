import SwiftUI

struct SearchView: View {
    let api: APIClient
    let choose: (Boarding) -> Void
    @State private var mode = 0
    @State private var query = ""
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var radius = 500
    @State private var submission = UUID()
    @State private var explicit = false
    @State private var places: [Place] = []
    @State private var lines: [Line] = []
    @State private var busy = false
    @State private var message = ""
    @State private var token = UUID()

    var body: some View {
        List {
            Picker("Способ поиска", selection: $mode) {
                Text("Остановка").tag(0)
                Text("Маршрут").tag(1)
                Text("Рядом").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            if mode == 2 {
                TextField("Широта", text: $latitude).entryStyle()
                TextField("Долгота", text: $longitude).entryStyle()
                Stepper("Радиус: \(radius) м", value: $radius, in: 100...2000, step: 100)
                Button("Искать около точки") { submit() }
                Text("Координаты передаются серверу только по нажатию.").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack {
                    TextField(mode == 0 ? "Название остановки" : "Номер маршрута", text: $query)
                        .entryStyle().onSubmit { submit() }.accessibilityIdentifier("searchText")
                    if mode == 1 { Button("Найти") { submit() }.disabled(trimmed.isEmpty) }
                }
            }
            if api.local {
                Link("© Участники OpenStreetMap · ODbL 1.0", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                Text("Москва и область · Остановки и пути, без прогноза. Уточните сторону по конечной и соседним остановкам.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if busy { ProgressView("Поиск…") }
            if !message.isEmpty { MessageRow(text: message) }
            ForEach(places) { place in
                NavigationLink {
                    PlaceView(api: api, id: place.id, choose: choose)
                } label: {
                    VStack(alignment: .leading) {
                        Text(place.name).font(.headline)
                        Text(place.distanceM.map { "\($0) м" } ?? (place.reviewed ? "Проверенная остановка" : "Локальный каталог"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(lines) { line in
                NavigationLink {
                    RouteView(api: api, line: line, choose: choose)
                } label: {
                    VStack(alignment: .leading) {
                        Text(line.number + " · " + line.name).font(.headline)
                        Text(api.local ? (line.id.hasPrefix("file-") ? "Личный файл · Только маршрут" : "OpenStreetMap · Только маршрут") : line.carrier).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !places.isEmpty || !lines.isEmpty { MessageRow(text: "Каталог неполный. Проверьте направление посадки.") }
        }
        .navigationTitle("Поиск")
        .onChange(of: mode) { _, _ in explicit = false; query = ""; submission = UUID() }
        .onChange(of: query) { _, _ in explicit = false; submission = UUID() }
        .task(id: submission) { await lookup() }
    }
    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func submit() { explicit = true; submission = UUID() }
    private func lookup() async {
        let taskID = UUID()
        token = taskID
        places = []; lines = []; message = ""; busy = false
        if mode > 0 && !explicit { return }
        guard mode == 2 || !trimmed.isEmpty else { return }
        busy = true
        defer { if token == taskID { busy = false } }
        do {
            if mode == 0 && !explicit { try await Task.sleep(for: .milliseconds(350)) }
            try Task.checkCancellation()
            if mode == 1 {
                let found = try await api.routes(trimmed)
                guard !Task.isCancelled, taskID == token else { return }
                lines = found.items
                if lines.isEmpty {
                    message = api.local ? "Номер не найден в этой выгрузке. Проверьте остановку или импортируйте разрешённый JSON в настройках." : "В доступном каталоге нет совпадений. Попробуйте название остановки."
                }
            } else {
                let result: Listing<Place>
                if mode == 2 {
                    guard let lat = Double(latitude.replacingOccurrences(of: ",", with: ".")),
                          let lon = Double(longitude.replacingOccurrences(of: ",", with: ".")),
                          (-90...90).contains(lat), (-180...180).contains(lon) else {
                        message = "Проверьте широту и долготу."; return
                    }
                    result = try await api.nearby(lat: lat, lon: lon, radius: radius)
                } else { result = try await api.search(trimmed) }
                guard !Task.isCancelled, taskID == token else { return }
                places = result.items
                if places.isEmpty { message = "В каталоге совпадений нет. Попробуйте поиск по номеру маршрута." }
            }
        } catch { if !Task.isCancelled && taskID == token { message = Dashboard.describe(error) } }
    }
}

private struct PlaceView: View {
    let api: APIClient
    let id: String
    let choose: (Boarding) -> Void
    @State private var name = ""
    @State private var sides: [Platform] = []
    @State private var message = ""
    var body: some View {
        List {
            Section("Выберите сторону движения") {
                if sides.isEmpty && message.isEmpty { ProgressView() }
                if !message.isEmpty { MessageRow(text: message) }
                ForEach(sides) { side in
                    NavigationLink {
                        SideEditor(api: api, value: Boarding(platformId: side.id, stopId: id, stopName: name, label: side.label), choose: choose)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(side.label.isEmpty ? "Площадка \(side.id)" : side.label).font(.headline)
                            Text(String(format: "%.5f, %.5f", side.lat, side.lon)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle(name.isEmpty ? "Площадки" : name)
        .task {
            do {
                name = try await api.stop(id).name
                sides = try await api.sides(id).items
                if sides.isEmpty { message = "Нет сведений о площадках в этом каталоге." }
            } catch { if !Task.isCancelled { message = Dashboard.describe(error) } }
        }
    }
}

private struct RouteView: View {
    let api: APIClient
    let line: Line
    let choose: (Boarding) -> Void
    @State private var variants: [Variant] = []
    @State private var error = ""

    var body: some View {
        List {
            Section("Направление движения") {
                if !error.isEmpty { MessageRow(text: error) }
                else if variants.isEmpty { ProgressView() }
                ForEach(variants) { variant in
                    NavigationLink {
                        SequenceView(api: api, line: line, variant: variant, choose: choose)
                    } label: {
                        Label(variant.destination, systemImage: "arrow.right")
                    }
                }
            }
        }.navigationTitle(line.number)
            .task {
                do {
                    variants = try await api.variants(line.id).items
                    if variants.isEmpty { error = "Направления пока не найдены." }
                } catch { if !Task.isCancelled { self.error = Dashboard.describe(error) } }
            }
    }
}

private struct SequenceView: View {
    let api: APIClient
    let line: Line
    let variant: Variant
    let choose: (Boarding) -> Void
    @State private var stops: [Waypoint] = []
    @State private var error = ""

    var body: some View {
        List {
            if variant.sequence == "landmarks" { MessageRow(text: "Показаны только известные ориентиры.") }
            if !error.isEmpty { MessageRow(text: error) }
            else if stops.isEmpty { ProgressView() }
            ForEach(stops) { point in
                if let stop = point.stopId, let platform = point.platformId, point.position != stops.last?.position {
                    NavigationLink {
                        SideEditor(api: api, value: Boarding(platformId: platform, stopId: stop,
                            stopName: point.name, label: "К остановке «\(variant.destination)»",
                            lines: [line.id: line.number], variants: [variant.id: variant.destination]), choose: choose)
                    } label: { Text("\(point.position). \(point.name)") }
                } else {
                    Text("\(point.position). \(point.name) · \(point.position == stops.last?.position ? "конечная" : "без посадки")")
                        .foregroundStyle(.secondary)
                }
            }
        }.navigationTitle(line.number + " → " + variant.destination)
            .task {
                do {
                    stops = try await api.points(line.id, variant: variant.id).items
                    if stops.isEmpty { error = "Последовательность недоступна." }
                } catch { if !Task.isCancelled { self.error = Dashboard.describe(error) } }
            }
    }
}
