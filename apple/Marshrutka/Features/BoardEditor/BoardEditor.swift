import SwiftUI

struct BoardEditor: View {
    @Bindable var model: Dashboard
    @State var draft: Board
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var searching = false
    @State private var changing: Boarding?
    @State private var duplicate: Boarding?
    @State private var saveFailure = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Название") {
                    TextField("Название табло", text: $draft.name)
                        .accessibilityIdentifier("boardName")
                    if draft.name.count > 100 { Text("Не более 100 символов").foregroundStyle(.red) }
                }
                Section("Остановочные площадки") {
                    ForEach(draft.platforms) { item in
                        HStack {
                            Button { changing = item } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.stopName).font(.headline)
                                    Text(item.label + " · \(item.walkMinutes) мин пешком").font(.callout)
                                    Text(item.summary + (item.destinationName.map { " → " + $0 } ?? ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain)
                            Button(role: .destructive) { draft.platforms.removeAll { $0.id == item.id } } label: {
                                Image(systemName: "minus.circle")
                            }.buttonStyle(.borderless).accessibilityLabel("Убрать \(item.stopName)")
                        }
                    }
                    .onMove { draft.platforms.move(fromOffsets: $0, toOffset: $1) }
                    Button { searching = true } label: {
                        Label("Добавить остановку", systemImage: "plus")
                    }.disabled(draft.platforms.count >= 8 || (!draft.platforms.isEmpty && draft.local != model.api.local)).accessibilityIdentifier("addStop")
                }
                Section("Отображение") {
                    Stepper("Прибытий: \(draft.limit)", value: $draft.limit, in: 1...100)
                    Toggle("Группировать по остановкам", isOn: $draft.grouped)
                }
                if saveFailure { MessageRow(text: "Не удалось записать табло. Проверьте доступ к хранилищу.") }
            }
            .formStyle(.grouped)
            .navigationTitle(model.config.boards.contains { $0.id == draft.id } ? "Изменить табло" : "Новое табло")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if model.change({ $0.save(draft) }) {
                            model.select(draft.id); saved(); dismiss()
                        } else { saveFailure = true }
                    }.disabled(!draft.isValid).accessibilityIdentifier("saveBoard")
                }
            }
        }
        .sheetSize()
        .sheet(isPresented: $searching) {
            NavigationStack {
                SearchView(api: model.api) { item in
                    searching = false
                    if draft.platforms.contains(where: { $0.id == item.id }) { duplicate = item }
                    else { draft.put(item) }
                }.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { searching = false } } }
            }.sheetSize()
        }
        .sheet(item: $changing) { side in
            NavigationStack {
                SideEditor(api: draft.local ? APIClient(address: "") : model.api, value: side) { item in draft.put(item); changing = nil }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { changing = nil } } }
            }.sheetSize()
        }
        .confirmationDialog("Площадка уже добавлена. Заменить её настройки?",
                            isPresented: Binding(get: { duplicate != nil }, set: { if !$0 { duplicate = nil } }),
                            titleVisibility: .visible, presenting: duplicate) { side in
            Button("Заменить") { draft.put(side) }
            Button("Отмена", role: .cancel) {}
        }
    }
}

struct ManageBoards: View {
    @Bindable var model: Dashboard
    @Environment(\.dismiss) private var dismiss
    @State private var removing: Board?
    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(model.config.boards.enumerated()), id: \.element.id) { index, item in
                    HStack {
                        Text(item.name).frame(maxWidth: .infinity, alignment: .leading)
                        Button { model.change { $0.defaultID = item.id } } label: {
                            Image(systemName: model.config.defaultID == item.id ? "star.fill" : "star")
                        }.accessibilityLabel("Основное табло: \(item.name)")
                        Button { model.change { $0.boards.swapAt(index, index - 1) } } label: {
                            Image(systemName: "arrow.up")
                        }.disabled(index == 0).accessibilityLabel("Вверх")
                        Button { model.change { $0.boards.swapAt(index, index + 1) } } label: {
                            Image(systemName: "arrow.down")
                        }.disabled(index + 1 >= model.config.boards.count).accessibilityLabel("Вниз")
                        Button(role: .destructive) { removing = item } label: {
                            Image(systemName: "trash")
                        }.accessibilityLabel("Удалить \(item.name)")
                    }.buttonStyle(.borderless)
                }
                MessageRow(text: "Звёздочкой отмечено табло, которое открывается при запуске.")
            }
            .navigationTitle("Мои табло")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
        .sheetSize()
        .confirmationDialog("Удалить табло?", isPresented: Binding(get: { removing != nil },
            set: { if !$0 { removing = nil } }), presenting: removing) { board in
            Button("Удалить «\(board.name)»", role: .destructive) { model.change { $0.remove(board.id) } }
            Button("Отмена", role: .cancel) {}
        }
    }
}
