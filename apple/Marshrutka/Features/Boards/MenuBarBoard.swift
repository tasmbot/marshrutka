#if os(macOS)
import AppKit
import SwiftUI

/// The status item stays available when the last window closes. The popover,
/// not application focus (which may belong to another app), owns menu activity.
@MainActor
final class MenuBarController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private weak var model: Dashboard?
    private var openMain: (() -> Void)?

    #if PUBLIC_ZIP
    func applicationWillTerminate(_ notification: Notification) { LocalServer.shared.stop() }
    #endif

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func install(model: Dashboard, openMain: @escaping () -> Void) {
        self.openMain = openMain
        guard item == nil else { return }
        self.model = model
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = status
        guard let button = status.button else { return }
        button.image = NSImage(systemSymbolName: "bus.fill", accessibilityDescription: "Marshrutka")
        button.toolTip = "Marshrutka · Ближайшие рейсы"
        button.target = self
        button.action = #selector(toggle)
        popover.behavior = .transient
        popover.delegate = self
        let host = NSHostingController(rootView: MenuBarBoard(model: model) { [weak self] in
            self?.showBoard()
        })
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
    }


    @objc private func toggle() {
        guard let button = item?.button else { return }
        if popover.isShown { popover.performClose(nil) }
        else { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }

    func popoverDidShow(_ notification: Notification) { model?.activate(true, surface: .menu) }
    func popoverDidClose(_ notification: Notification) { model?.activate(false, surface: .menu) }

    private func showBoard() {
        popover.performClose(nil)
        model?.openBoardRequest += 1
        NSApp.activate()
        openMain?()
    }
}

private struct MenuBarBoard: View {
    let model: Dashboard
    let openMain: () -> Void
    @Environment(\.colorScheme) private var systemScheme

    private var scheme: ColorScheme {
        switch model.config.preferences.theme {
        case "dark": .dark
        case "light": .light
        default: systemScheme
        }
    }
    private var palette: Palette { Palette(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let board = model.board {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    panel(board, now: context.date)
                }
            } else {
                Label("Marshrutka", systemImage: "bus.fill").font(.headline)
                MessageRow(text: model.failureToRead ? "Не удалось прочитать табло." :
                            "Создайте первое табло в основном окне, чтобы видеть ближайшие рейсы.")
            }
            Divider()
            HStack {
                Button(action: openMain) {
                    Label("Открыть Marshrutka", systemImage: "arrow.up.forward.app")
                }.buttonStyle(.plain)
                Spacer()
                Button("Завершить") { NSApp.terminate(nil) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(14).frame(width: 350)
        .fixedSize(horizontal: false, vertical: true)
        .background(palette.canvas)
        .environment(\.colorScheme, scheme)
    }

    private func panel(_ board: Board, now: Date) -> some View {
        let snapshot = model.snapshots[board.id]
        let busy = model.inFlight.contains(board.id)
        let failure = model.notices[board.id]
        let remaining = max(0, Int(ceil(model.nextAllowed(for: board.id).timeIntervalSince(now))))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                if model.config.boards.count > 1 {
                    Menu {
                        ForEach(model.config.boards) { choice in
                            Button { model.select(choice.id) } label: {
                                if choice.id == board.id { Label(choice.name, systemImage: "checkmark") }
                                else { Text(choice.name) }
                            }
                        }
                    } label: { Text(board.name).lineLimit(1) }
                    .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                } else { Text(board.name).lineLimit(1) }
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small).accessibilityLabel("Обновление") }
                else {
                    Button { Task { await model.refresh(manual: true) } } label: {
                        HStack(spacing: 4) {
                            if remaining > 0 { Text("\(remaining) с").font(.caption.monospacedDigit()) }
                            Image(systemName: "arrow.clockwise")
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(remaining > 0)
                    .help(remaining > 0 ? "Повтор через \(remaining) с" : "Обновить")
                    .accessibilityLabel(remaining > 0 ? "Обновить через \(remaining) секунд" : "Обновить")
                }
            }.font(.headline)
            if let failure { MessageRow(text: failure, icon: "wifi.exclamationmark") }
            if let snapshot {
                let rows = snapshot.upcoming(at: now)
                if rows.isEmpty {
                    MessageRow(text: snapshot.emptyMessage, icon: "clock.badge.exclamationmark")
                } else {
                    ForEach(Array(rows.prefix(3).enumerated()), id: \.offset) { _, arrival in
                        ticket(arrival, now: now)
                    }
                }
                HStack {
                    Text("Обновлено в \(ClockText.time(snapshot.asOf)) МСК")
                    Spacer()
                    if snapshot.partial { Label("Часть данных", systemImage: "exclamationmark.triangle") }
                }.font(.caption).foregroundStyle(.secondary)
            } else if failure == nil {
                MessageRow(text: busy ? "Загружаем рейсы…" : "Ожидание обновления")
            }
        }
    }

    @ViewBuilder private func ticket(_ row: Arrival, now: Date) -> some View {
        if let eta = row.effectiveArrivalAt, let leave = row.leaveAt {
            let mode = model.config.preferences.clock
            let minutes = ClockText.minutes(until: eta, now: now)
            let direction = row.direction.isEmpty ? row.destination ?? "" : row.direction
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(row.number ?? "—").font(.headline.monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .foregroundStyle(palette.onAccent).background(palette.accent, in: Capsule())
                    Text(direction).font(.callout.weight(.medium)).lineLimit(1).help(direction)
                    Spacer(minLength: 0)
                    Text(mode == "absolute" ? ClockText.time(eta) : "\(minutes) мин")
                        .font(.title3.bold().monospacedDigit()).fixedSize()
                }
                HStack {
                    Text(row.stopName).lineLimit(1).help(row.stopName)
                    Spacer(minLength: 2)
                    if mode == "both" { Text("в \(ClockText.time(eta))").monospacedDigit() }
                }.font(.callout)
                HStack(spacing: 4) {
                    Label(leave.timeIntervalSince(now) < 60 ? "Выходить сейчас" :
                            "Выйти в \(ClockText.time(leave))", systemImage: "figure.walk")
                        .foregroundStyle(palette.accent).fontWeight(.semibold)
                    Spacer(minLength: 2)
                    Text(row.sourceLabel).foregroundStyle(.secondary)
                }.font(.caption)
            }
            .padding(10).background(palette.card, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
        }
    }
}
#endif
