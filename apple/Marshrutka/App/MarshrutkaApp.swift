import SwiftUI

@main
struct MarshrutkaApp: App {
    @State private var dashboard: Dashboard
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MenuBarController.self) private var menu
    @Environment(\.openWindow) private var openWindow
    #endif

    init() {
        _dashboard = State(initialValue: Dashboard())
    }

    var body: some Scene {
        #if os(macOS)
        Window("Marshrutka", id: "main") {
            room.frame(minWidth: 760, minHeight: 540)
        }
        .defaultSize(width: 1050, height: 730)
        #else
        WindowGroup { room }
        #endif
    }

    @ViewBuilder private var room: some View {
        RootView(model: dashboard)
            .preferredColorScheme(scheme)
            #if os(macOS)
            .onAppear {
                #if PUBLIC_ZIP
                LocalServer.shared.apply(dashboard.config.preferences)
                #endif
                menu.install(model: dashboard) { [openWindow] in openWindow(id: "main") }
            }
            #endif
    }

    private var scheme: ColorScheme? {
        switch dashboard.config.preferences.theme {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }
}

private enum Panel: Hashable { case board, search, settings }

struct RootView: View {
    @Bindable var model: Dashboard
    @State private var tab: Panel = .board
    @State private var editing: Board?
    @State private var managing = false
    @State private var confirming: Board?

    var body: some View {
        navigation
            #if PUBLIC_ZIP
            .sheet(isPresented: Binding(get: {
                model.config.preferences.runLocalServer == nil && !model.failureToRead && model.storageMessage == nil
            }, set: { _ in })) { ServerConsent(model: model) }
            .onChange(of: model.config.preferences.server) { _, _ in
                LocalServer.shared.apply(model.config.preferences)
            }
            #endif
            .onChange(of: model.openBoardRequest) { _, _ in tab = .board }
            .sheet(item: $editing) { draft in
                BoardEditor(model: model, draft: draft) { tab = .board }
            }
            .sheet(isPresented: $managing) {
                ManageBoards(model: model)
            }
            .alert("Хранилище табло", isPresented: Binding(get: { model.storageMessage != nil },
                                                            set: { if !$0 { model.storageMessage = nil } })) {
                Button("Закрыть", role: .cancel) {}
            } message: { Text(model.storageMessage ?? "") }
            .confirmationDialog("Удалить табло?", isPresented: Binding(get: { confirming != nil },
                                                                       set: { if !$0 { confirming = nil } }),
                                presenting: confirming) { item in
                Button("Удалить «\(item.name)»", role: .destructive) { model.change { $0.remove(item.id) } }
                Button("Отмена", role: .cancel) {}
            }
    }

    @ViewBuilder private var navigation: some View {
        #if os(macOS)
        NavigationSplitView {
            List(selection: sidebarSelection) {
                Text("marshrutka.").font(.title2.bold()).padding(.vertical, 12)
                Section("Мои табло") {
                    ForEach(model.config.boards) { item in
                        Label(item.name, systemImage: item.id == model.config.defaultID ? "star.fill" : "bus")
                            .tag(item.id.uuidString)
                            .contextMenu {
                                Button("Изменить") { editing = item }
                                Button("Сделать основным") { model.change { $0.defaultID = item.id } }
                                Button("Удалить", role: .destructive) { confirming = item }
                            }
                    }
                    Button { editing = Board() } label: { Label("Новое табло", systemImage: "plus") }
                        .keyboardShortcut("n")
                    Button("Управление табло") { managing = true }.disabled(model.config.boards.isEmpty)
                }
                Section {
                    Label("Поиск", systemImage: "magnifyingglass").tag("search")
                    Label("Настройки", systemImage: "gearshape").tag("settings")
                }
            }
            .navigationSplitViewColumnWidth(min: 185, ideal: 225, max: 310)
        } detail: {
            switch tab {
            case .board: boardScreen
            case .search: searchScreen
            case .settings: preferences
            }
        }
        #else
        TabView(selection: $tab) {
            NavigationStack { boardScreen }
                .tabItem { Label("Табло", systemImage: "bus.fill") }.tag(Panel.board)
            searchScreen.tabItem { Label("Поиск", systemImage: "magnifyingglass") }.tag(Panel.search)
            preferences.tabItem { Label("Настройки", systemImage: "gearshape") }.tag(Panel.settings)
        }
        #endif
    }

    private var sidebarSelection: Binding<String?> {
        Binding(get: {
            switch tab {
            case .board: return model.selected?.uuidString
            case .search: return "search"
            case .settings: return "settings"
            }
        }, set: { key in
            guard let key else { return }
            if let id = UUID(uuidString: key) { model.select(id); tab = .board }
            else { tab = key == "search" ? .search : .settings }
        })
    }

    private var boardScreen: some View {
        BoardView(model: model, edit: { editing = $0 }, manage: { managing = true }, settings: { tab = .settings })
    }
    private var searchScreen: some View {
        NavigationStack {
            SearchView(api: model.api) { side in
                var draft = model.board ?? Board()
                if !draft.platforms.isEmpty && draft.local != side.id.hasPrefix("osm-n") { draft = Board() }
                if draft.platforms.count >= 8 && !draft.platforms.contains(where: { $0.id == side.id }) { draft = Board() }
                draft.put(side)
                editing = draft
            }
        }.id(model.config.preferences.server)
    }
    private var preferences: some View { NavigationStack { SettingsView(model: model) } }
}

