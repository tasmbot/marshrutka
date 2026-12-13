import SwiftUI

private struct PathChoice: Identifiable {
    let line: Line
    let variant: Variant
    let following: [Waypoint]
    var id: String { variant.id }
    var title: String { "\(line.number) → \(variant.destination)" }
}

struct SideEditor: View {
    let api: APIClient
    @State var value: Boarding
    let choose: (Boarding) -> Void
    @State private var lines: [Line] = []
    @State private var options: [PathChoice] = []
    @State private var message = ""
    @State private var detailError = ""
    @State private var busy = true
    @State private var checking = false
    @State private var serviceDay = Date()
    @State private var times = ""
    private var modeIsLocal: Bool { value.id.hasPrefix("osm-n") }
    private var manualTimes: [Date]? { PersonalPlan.parse(times, day: serviceDay) }

    var body: some View {
        Form {
            Section("Сторона посадки") {
                Text(value.stopName).font(.headline)
                Text(value.label)
                if modeIsLocal {
                    MessageRow(text: "Каталог содержит путь, но не Live. Выберите одно направление, чтобы указать время посадки на конкретную дату.")
                }
                Stepper("Пешком: \(value.walkMinutes) мин", value: $value.walkMinutes, in: 0...180)
                    .accessibilityIdentifier("walkingTime")
            }
            Section("Маршруты") {
                if busy { ProgressView() }
                if !message.isEmpty { MessageRow(text: message) }
                mark("Все маршруты", value.lines.isEmpty) {
                    value.lines.removeAll(); value.clearDirection(); times = ""
                }
                ForEach(lines) { line in
                    mark(line.number + " · " + line.name, value.lines[line.id] != nil) {
                        if value.lines.removeValue(forKey: line.id) == nil { value.lines[line.id] = line.number }
                        value.clearDirection(); times = ""
                    }.disabled(value.lines.count >= 32 && value.lines[line.id] == nil)
                }
            }
            if !value.lines.isEmpty {
                Section("Направление и вариант") {
                    mark("Все варианты с этой площадки", value.variants.isEmpty) { value.clearDirection(); times = "" }
                    if checking { ProgressView("Уточняем путь…") }
                    if !detailError.isEmpty { MessageRow(text: detailError) }
                    ForEach(options) { item in
                        VStack(alignment: .leading) {
                            mark(item.title, value.variants[item.id] != nil) {
                                if value.variants.removeValue(forKey: item.id) == nil { value.variants[item.id] = item.variant.destination }
                                value.clearDestination(); value.localPlan = nil; times = ""
                            }.disabled(value.variants.count >= 32 && value.variants[item.id] == nil)
                            Text("Далее: " + item.following.prefix(3).map(\.name).joined(separator: " → "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if value.variants.count > 0 {
                        MessageRow(text: "В выдачу войдут только отмеченные варианты. Для всех направлений снимите отметки.")
                    }
                }
                if value.variants.count == 1, let selected = options.first(where: { value.variants[$0.id] != nil }) {
                    Section("До какой остановки") {
                        mark("Без ограничения", value.destinationName == nil) { value.clearDestination() }
                        ForEach(selected.following) { point in
                            mark(point.name, value.destinationName == point.name && value.destinationStopId == point.stopId) {
                                value.select(point)
                            }
                        }
                    }
                } else {
                    Section("Назначение для всех выбранных маршрутов") {
                        TextField("Например, название метро", text: Binding(get: { value.towards ?? "" }, set: {
                            value.clearDestination()
                            let text = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !text.isEmpty { value.towards = $0; value.destinationName = text }
                        }))
                        MessageRow(text: "Для выбора из списка отметьте один вариант движения.")
                    }
                }
            }
            if modeIsLocal && value.variants.count == 1 {
                Section("Моё расписание · МСК") {
                    DatePicker("Дата посадки", selection: $serviceDay, displayedComponents: .date)
                        .environment(\.timeZone, TimeZone(identifier: "Europe/Moscow")!)
                    TextField("ЧЧ:ММ через пробел", text: $times, axis: .vertical)
                        .lineLimit(1...4).entryStyle()
                    if !times.isEmpty && manualTimes == nil { MessageRow(text: "Укажите время в формате ЧЧ:ММ.") }
                    Text("Только на выбранную дату. Это ваши данные, не прогноз. Оставьте поле пустым, чтобы сохранить только маршрут.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Button("Сохранить площадку") {
                    value.localPlan = nil
                    if modeIsLocal, value.variants.count == 1, let route = value.variants.keys.first,
                       let dates = manualTimes {
                        value.localPlan = PersonalPlan(route: route, times: dates, entered: .now)
                    }
                    choose(value)
                }
                    .disabled((value.towards?.count ?? 0) > 100 || (modeIsLocal && value.variants.count == 1 && !times.isEmpty && manualTimes == nil))
                    .accessibilityIdentifier("savePlatform")
            }
        }
        .formStyle(.grouped).navigationTitle("Площадка")
        .task {
            if let plan = value.localPlan, let first = plan.times.first {
                serviceDay = first; times = plan.times.map(ClockText.time).joined(separator: " ")
            }
            do {
                lines = try await api.lines(value.stopId, platform: value.platformId).items
                if lines.isEmpty { message = "Список неполный. Можно сохранить все маршруты." }
            } catch { if !Task.isCancelled { message = Dashboard.describe(error) } }
            busy = false
        }
        .task(id: lines.filter({ value.lines[$0.id] != nil }).map(\.id)) { await resolve() }
    }

    private func mark(_ title: String, _ selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                Text(title).multilineTextAlignment(.leading)
                Spacer()
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func resolve() async {
        options = []; detailError = ""; checking = true
        defer { if !Task.isCancelled { checking = false } }
        do {
            try await Task.sleep(for: .milliseconds(300))
            for line in lines where value.lines[line.id] != nil {
                let variants = try await api.variants(line.id).items
                for variant in variants {
                    try Task.checkCancellation()
                    let path = try await api.points(line.id, variant: variant.id).items
                    try Task.checkCancellation()
                    let after = Waypoint.downstream(of: value.id, on: path)
                    if !after.isEmpty { options.append(PathChoice(line: line, variant: variant, following: after)) }
                }
            }
            if !value.lines.isEmpty && options.isEmpty {
                detailError = "Для этой стороны путь не подтверждён. Можно оставить все варианты."
            }
        } catch { if !Task.isCancelled { detailError = Dashboard.describe(error) } }
    }
}
