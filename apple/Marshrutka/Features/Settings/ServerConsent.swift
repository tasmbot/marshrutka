#if os(macOS) && PUBLIC_ZIP
import SwiftUI

struct ServerConsent: View {
    @Bindable var model: Dashboard
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Marshrutka", systemImage: "bus.fill").font(.headline).foregroundStyle(.secondary)
            Text("Запускать локальный сервер?").font(.title.bold())
            Text("Сервер ускоряет поиск по остановкам и рассчитывает время выхода по вашему расписанию. Он запускается вместе с приложением, только на этом Mac: 127.0.0.1 и свободный порт. Доступ защищён временным ключом.")
            Text("Сервер остаётся включённым при закрытии окна. Завершите приложение через ⌘Q или отключите сервер в настройках. Ничего не добавляется в автозагрузку Mac.")
            Text("Можно работать и без сервера. Оба режима работают без интернета. Каталог Москвы и области не содержит времени прибытия. Для прогнозов отдельно подключите свой API в настройках.")
            Link("© Участники OpenStreetMap · ODbL 1.0", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
            HStack {
                Button("Без сервера") { choose(false) }
                Spacer()
                Button("Разрешить при запуске") { choose(true) }.buttonStyle(.borderedProminent)
            }.padding(.top, 4)
        }.fixedSize(horizontal: false, vertical: true).padding(28).frame(width: 520)
            .interactiveDismissDisabled()
    }
    private func choose(_ enabled: Bool) {
        if model.change({ $0.preferences.runLocalServer = enabled }) {
            LocalServer.shared.apply(model.config.preferences)
        }
    }
}

struct ServerStatus: View {
    @Bindable var model: Dashboard
    private var service: LocalServer { .shared }
    var body: some View {
        Section("Встроенный сервер") {
            Toggle("Запускать вместе с приложением", isOn: Binding(
                get: { model.config.preferences.runLocalServer == true },
                set: { enabled in
                    if model.change({ $0.preferences.runLocalServer = enabled }) {
                        service.apply(model.config.preferences)
                    }
                }
            )).disabled(!model.api.local)
            Text("Только 127.0.0.1 на свободном порту до выхода через ⌘Q. Без внешних источников. В режиме своего API встроенный сервер выключен.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Состояние", value: service.status)
            if model.api.local && model.config.preferences.runLocalServer == true &&
                service.ticket == nil && !service.starting {
                Button("Повторить запуск") { service.start() }
            }
        }
    }
}
#endif
