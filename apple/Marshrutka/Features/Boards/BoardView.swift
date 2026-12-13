import SwiftUI

struct BoardView: View {
    @Bindable var model: Dashboard
    let edit: (Board) -> Void
    @Environment(\.scenePhase) private var phase
    let manage: () -> Void
    let settings: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var palette: Palette { Palette(scheme: scheme) }

    var body: some View {
        Group {
            if let board = model.board {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    content(board, now: context.date)
                }
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { Task { await model.refresh(manual: true) } } label: {
                            Label("Обновить", systemImage: "arrow.clockwise")
                        }.keyboardShortcut("r").disabled(model.inFlight.contains(board.id))
                        Menu {
                            Button("Изменить табло") { edit(board) }
                            Button("Новое табло") { edit(Board()) }
                            Button("Управление табло") { manage() }
                        } label: { Label("Действия", systemImage: "ellipsis.circle") }
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("Первое табло", systemImage: "bus.fill")
                } description: {
                    if model.api.local {
                        Text("Откройте «Поиск» → «Маршрут» или создайте табло. Встроенный каталог Москвы и области не требует сервера. Для времени посадки внесите своё расписание или настройте API до выбора маршрута.")
                    } else { Text("Выберите остановки и маршруты. Время выхода учитывает дорогу до каждой остановки.") }
                } actions: {
                    Button("Создать табло") { edit(Board()) }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("createBoard")
                    Button("Настроить сервер", action: settings)
                }
            }
        }
        .onChange(of: phase, initial: true) { _, value in model.activate(value == .active) }
        .onDisappear { model.activate(false) }
        .background(palette.canvas.ignoresSafeArea())
        .navigationTitle(model.board?.name ?? "Marshrutka")
    }

    private func content(_ board: Board, now: Date) -> some View {
        let updating = model.inFlight.contains(board.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                #if os(iOS)
                Menu {
                    ForEach(model.config.boards) { b in Button(b.name) { model.select(b.id) } }
                } label: { Label("Мои табло", systemImage: "chevron.up.chevron.down") }
                #endif
                HStack {
                    if let snapshot = model.snapshots[board.id] {
                        Text("Обновлено в \(ClockText.time(snapshot.asOf)) МСК").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if updating { ProgressView().controlSize(.small).accessibilityLabel("Обновление") }
                }.font(.callout)
                if let failure = model.notices[board.id] {
                    MessageRow(text: failure, icon: "wifi.exclamationmark")
                    Button("Проверить сервер", action: settings)
                }
                if let snapshot = model.snapshots[board.id] {
                    results(snapshot, for: board, now: now)
                } else if !updating && model.notices[board.id] == nil {
                    MessageRow(text: "Ожидание обновления")
                }
                if !updating, model.nextAllowed(for: board.id) > now {
                    Text("Повторный запрос с \(ClockText.time(model.nextAllowed(for: board.id))) МСК")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(20).frame(maxWidth: 850, alignment: .leading)
            .frame(maxWidth: .infinity)
        }.refreshable { await model.refresh(manual: true) }
    }
    @ViewBuilder private func results(_ snapshot: Snapshot, for board: Board, now: Date) -> some View {
        let rows = snapshot.upcoming(at: now)
        if snapshot.partial && !board.local { MessageRow(text: "Ответ получен не по всем площадкам или источникам.", icon: "exclamationmark.triangle") }
        if let first = rows.first {
            Text("Ближайшая посадка").font(.headline)
            ticket(first, now, true)
            if rows.count > 1 {
                Text("Следующие рейсы").font(.headline)
                if board.grouped {
                    ForEach(board.platforms) { side in
                        let group = rows.dropFirst().filter { $0.platformId == side.id }
                        if !group.isEmpty {
                            Text(side.stopName + " · " + side.label).font(.subheadline)
                            entries(group, now)
                        }
                    }
                } else { entries(Array(rows.dropFirst()), now) }
            }
        } else if snapshot.arrivals.contains(where: { $0.status == "available" }) {
            MessageRow(text: snapshot.emptyMessage, icon: "clock.badge.exclamationmark")
        } else if snapshot.platforms.isEmpty {
            MessageRow(text: snapshot.emptyMessage)
        }
        ForEach(snapshot.platforms, id: \.platformId) { report in
            if report.status != "available" {
                let name = board.platforms.first { $0.id == report.platformId }?.stopName ?? "Площадка"
                MessageRow(text: name + ": " + status(report.status))
            }
        }
        if snapshot.platforms.flatMap({ $0.issues ?? [] }).contains("moscow_disabled") {
            MessageRow(text: "Прогнозы Москвы отключены на сервере. Доступны только действующие локальные данные.", icon: "network.slash")
        }
        ForEach(Array(snapshot.arrivals.enumerated()), id: \.offset) { _, row in
            if row.status != "available" {
                MessageRow(text: "\(row.number ?? "") · \(row.stopName): \(status(row.status))")
            }
        }
    }

    private func status(_ value: String) -> String {
        switch value {
        case "catalog_only": return "только маршрут. Добавьте своё расписание в настройках площадки"
        case "plan_finished": return "нет подходящих рейсов в вашем расписании"
        case "empty": return "нет ближайших подходящих рейсов"
        case "no_coverage": return "покрытие не подтверждено"
        case "unknown_platform": return "площадка не найдена на этом сервере"
        case "stale": return "прогноз устарел"
        case "unknown_origin": return "источник не подтверждён"
        case "cancelled": return "рейс отменён"
        default: return "нет данных"
        }
    }
    private func entries(_ rows: [Arrival], _ now: Date) -> some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in ticket(row, now, false) }
    }
    private func ticket(_ row: Arrival, _ now: Date, _ primary: Bool) -> some View {
        ArrivalCard(row: row, now: now, primary: primary, mode: model.config.preferences.clock, palette: palette)
    }
}

private struct ArrivalCard: View {
    let row: Arrival
    let now: Date
    let primary: Bool
    let mode: String
    let palette: Palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let eta = row.effectiveArrivalAt, let leave = row.leaveAt {
            VStack(alignment: .leading, spacing: primary ? 13 : 8) {
                ViewThatFits(in: .horizontal) {
                    HStack { route; Spacer(); source }
                    VStack(alignment: .leading) { route; source }
                }
                ViewThatFits(in: .horizontal) {
                    HStack { when(eta); Spacer(); exitLabel(leave) }
                    VStack(alignment: .leading, spacing: 9) { when(eta); exitLabel(leave) }
                }
                Label(row.stopName, systemImage: "mappin.and.ellipse").font(.headline)
                if !row.nextStop.isEmpty {
                    Text("Далее: \(row.nextStop)").font(.subheadline).foregroundStyle(.secondary)
                }
                if let stamp = row.sourceUpdatedAt {
                    Text("Источник обновлён в \(ClockText.time(stamp)) МСК").font(.caption).foregroundStyle(.secondary)
                } else if row.providerId == "personal" {
                    Text("Время указано вручную · МСК").font(.caption).foregroundStyle(.secondary)
                } else if row.sourceType == "cached_schedule" {
                    Text("План получен в \(ClockText.time(row.fetchedAt)) МСК").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(primary ? 22 : 16)
            .background(palette.card, in: RoundedRectangle(cornerRadius: primary ? 24 : 18))
            .accessibilityElement(children: .combine)
        }
    }

    private var route: some View {
        HStack {
            Text(row.number ?? "—").font(.headline.bold().monospacedDigit())
                .padding(.horizontal, 10).padding(.vertical, 6)
                .foregroundStyle(palette.onAccent).background(palette.accent, in: Capsule())
            Text(row.direction.isEmpty ? (row.destination ?? "") : row.direction)
                .font(.headline).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var source: some View {
        Text(row.sourceLabel).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
    }
    private func when(_ eta: Date) -> some View {
        let mins = ClockText.minutes(until: eta, now: now)
        return VStack(alignment: .leading) {
            Text(mode == "absolute" ? ClockText.time(eta) : "\(mins) мин")
                .font(primary ? .largeTitle.bold().monospacedDigit() : .title2.bold().monospacedDigit())
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: mins)
            if mode == "both" { Text("Посадка в \(ClockText.time(eta))").foregroundStyle(.secondary) }
        }
    }
    private func exitLabel(_ leave: Date) -> some View {
        let mins = ClockText.minutes(until: leave, now: now)
        let value = leave.timeIntervalSince(now) < 60 ? "Выходить сейчас" :
            (mode == "absolute" ? "Выйти в \(ClockText.time(leave))" : "Выйти через \(mins) мин")
        return Label(value, systemImage: "figure.walk").font(.headline).foregroundStyle(palette.accent)
    }
}
