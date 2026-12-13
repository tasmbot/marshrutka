import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var model: Dashboard
    @State private var address = ""
    @State private var info = ""
    @State private var providers: [Provider] = []
    @State private var checking = false
    @State private var importing = false
    @State private var importInfo = ""
    #if PUBLIC_ZIP
    @State private var allowExternal = false
    #endif

    private func option<T>(_ key: WritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding(get: { model.config.preferences[keyPath: key] },
                set: { value in model.change { $0.preferences[keyPath: key] = value } })
    }

    var body: some View {
        Form {
            #if STANDALONE
            Section("Источник маршрутов") {
                Text(model.api.local ? "На устройстве · Москва и область" : "Собственный сервер API v1").font(.headline)
                Text("OpenStreetMap хранит остановки и направления, не время прибытия. Можно добавить личный маршрут из разрешённого JSON. Он остаётся на Mac. Повторный импорт заменит одноимённый ID пути.")
                Link("© Участники OpenStreetMap · ODbL 1.0", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                Button("Импорт маршрутов из JSON…") { importing = true }
                if !importInfo.isEmpty { Text(importInfo).font(.caption) }
                if !model.api.local {
                    Button("Вернуться к автономному каталогу") {
                        model.change { $0.preferences.server = "" }
                        address = ""; providers = []; info = ""
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size <= 5_000_000 else { throw APIError.malformed }
                    let n = try LocalCatalog.install(Data(contentsOf: url))
                    importInfo = "Направлений в файле: \(n). Откройте автономный поиск по номеру."
                } catch { importInfo = "Не удалось прочитать направления. Проверьте формат и координаты." }
            }
            #endif
            #if PUBLIC_ZIP
            ServerStatus(model: model)
            #endif
            Section("Свой сервер API v1") {
                #if STANDALONE
                Text("Необязательно. Live и плановые рейсы доступны только для табло, созданных на подключённом API. Ему будут передаваться поисковые запросы и параметры посадки. Нужен доверенный HTTPS или localhost.")
                #endif
                TextField("Адрес API", text: $address).entryStyle()
                #if PUBLIC_ZIP
                if !address.isEmpty && address == model.config.preferences.server {
                    Label("Подключение разрешено", systemImage: "checkmark.circle")
                } else {
                    Toggle("Разрешаю обращения к этому API", isOn: $allowExternal).disabled(address.isEmpty)
                }
                Text("Проверка запросит только состояние сервера и источников. После сохранения этот API получит запросы поиска, выбранные координаты, параметры посадки и обновления ранее созданных сетевых табло. Для отключения вернитесь к автономному каталогу.")
                    .font(.caption).foregroundStyle(.secondary)
                #endif
                Button("Проверить подключение") { Task { await check() } }.disabled(checking || address.isEmpty || !permitted)
                if checking { ProgressView() }
                if !info.isEmpty { Text(info) }
                Button("Сохранить адрес") {
                    if APIClient(address: address).base != nil { model.change { $0.preferences.server = address } }
                    else { info = "Нужен адрес сервера с http:// или https:// без пути." }
                }.disabled(address == model.config.preferences.server || checking || !permitted)
                #if PUBLIC_ZIP
                Text("Используйте доверенный адрес HTTPS или уже настроенный API на этом Mac. Адрес встроенного сервера вводить сюда не нужно.")
                    .font(.caption).foregroundStyle(.secondary)
                #else
                Text("На Mac и в симуляторе: http://127.0.0.1:8000. На iPhone укажите защищённый адрес собственного сервера. При смене сервера идентификаторы площадок могут измениться.")
                    .font(.caption).foregroundStyle(.secondary)
                #endif
            }
            if !providers.isEmpty {
                Section("Источники") {
                    ForEach(providers) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            LabeledContent(item.providerId, value: state(item.state))
                            Text("Запросов: \(item.requests ?? 0) · Ошибок: \(item.errors ?? 0) · \(item.lastResponseMs ?? 0) мс")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("Табло") {
                Toggle("Обновлять в активном приложении", isOn: option(\.automatic))
                Picker("Период", selection: option(\.interval)) {
                    ForEach([60, 120, 180, 300], id: \.self) { Text("\($0 / 60) мин").tag($0) }
                }.disabled(!model.config.preferences.automatic)
                Picker("Время посадки", selection: option(\.clock)) {
                    Text("Минуты").tag("minutes")
                    Text("Часы и минуты").tag("absolute")
                    Text("Оба значения").tag("both")
                }
                Picker("Оформление", selection: option(\.theme)) {
                    Text("Системное").tag("system")
                    Text("Светлое").tag("light")
                    Text("Тёмное").tag("dark")
                }
            }
            Section("О приложении") {
                LabeledContent("Marshrutka", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.0")
                LabeledContent("API", value: "v1 · Europe/Moscow")
                LabeledContent("Сохранено табло", value: "\(model.config.boards.count)")
            }
        }.formStyle(.grouped).navigationTitle("Настройки")
            .onAppear { address = model.config.preferences.server }
            .onChange(of: address) { _, _ in
                providers = []; info = ""
                #if PUBLIC_ZIP
                allowExternal = false
                #endif
            }
    }

    private var permitted: Bool {
        #if PUBLIC_ZIP
        return !address.isEmpty && (address == model.config.preferences.server || allowExternal)
        #else
        return true
        #endif
    }
    private func state(_ key: String) -> String {
        ["disabled": "Отключён", "configured": "Настроен", "idle": "Ожидание", "ok": "Доступен",
         "degraded": "С перебоями", "open": "Пауза", "recovering": "Восстановление", "denied": "Нет доступа"][key] ?? key
    }
    private func check() async {
        let api = APIClient(address: address)
        checking = true; providers = []; info = ""
        defer { checking = false }
        do {
            let health = try await api.health()
            let ready = try await api.ready()
            let items = try await api.providers()
            guard api.address == address else { return }
            info = "Процесс: \(health.status) · База: \(ready.status)"
            providers = items
        } catch { if api.address == address { info = Dashboard.describe(error) } }
    }
}
