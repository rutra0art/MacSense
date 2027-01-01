import AppKit
import SwiftUI
import QuickLook

struct CleanupPanel: View {
    @ObservedObject var store: CleanupStore
    let refresh: () -> Void
    @State private var review = [Candidate]()
    @State private var preview: URL?
    @State private var find = ""
    @State private var shown = 80
    @State private var restoring = false
    private var busy: Bool { store.scanning || store.moving }
    var body: some View {
        Paper(store.kind == .smart ? "Умная очистка" : "Проверка файлов", store.kind == .smart ? "sparkles" : "folder")
        {
            Picker("Проверка", selection: $store.kind) {
                ForEach(ScanKind.allCases) { mode in
                    let count = store.audit?.sections[mode]?.count
                    Text(mode.rawValue + (count.map { " · " + $0.formatted() } ?? "")).tag(mode)
                }
            }.labelsHidden().pickerStyle(.segmented).disabled(busy)
                .onChange(of: store.kind) {
                    find = ""; shown = 80; review = []; preview = nil
                }
            if store.kind == .smart {
                SmartPanel(store: store, review: $review, preview: $preview, refresh: refresh)
            } else {
                switch store.kind {
                case .smart: EmptyView()
                case .large:
                    Hint(
                        "Ищем крупные файлы, старые архивы и установщики на внутренних дисках. Для проверки отдельной папки нажмите «Папка…»."
                    )
                case .twins:
                    Hint(
                        "Сравним локальные файлы одинакового размера, в том числе в разных папках. Читаем содержимое и сверяем побайтово. Самый старый экземпляр остаётся на месте."
                    )
                case .leftovers:
                    Hint(
                        "Ищем записи в личной и общей библиотеках и сверяем с установленными программами. Совпадения могут относиться к нужным расширениям, поэтому доступен только просмотр в Finder."
                    )
                }
                HStack(spacing: 12) {
                    if store.kind == .large {
                        Picker("От", selection: $store.minimum) {
                            ForEach([100, 250, 500, 1000, 2000], id: \.self) { Text("\($0) МБ").tag($0) }
                        }.frame(width: 135).disabled(busy).onChange(of: store.minimum) { store.reset() }
                        Picker("Архивы старше", selection: $store.days) {
                            ForEach([30, 60, 90, 180, 365], id: \.self) { Text("\($0) дн.").tag($0) }
                        }.frame(width: 205).disabled(busy).onChange(of: store.days) { store.reset() }
                    } else if store.kind == .twins {
                        Picker("Размер", selection: $store.twinsMB) {
                            Text("Все непустые").tag(0)
                            ForEach([1, 10, 50, 100, 500], id: \.self) { Text("От \($0) МБ").tag($0) }
                        }.frame(width: 222).disabled(busy).onChange(of: store.twinsMB) { store.reset() }
                    }
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    if store.scanning {
                        Act("Остановить", "stop") { store.cancel() }
                    } else if !store.moving {
                        Button(store.kind == .leftovers ? "Личная библиотека" : "Папка…") {
                            find = ""; shown = 80; store.startFolder()
                        }.accessibilityIdentifier("storage.focused")
                        Act(store.audit == nil ? "Проверить всё" : "Обновить всё", "magnifyingglass", true) {
                            find = ""; shown = 80; store.start()
                        }.accessibilityIdentifier("storage.scan")
                    }
                }
                if !store.scanning {
                    Hint(
                        "«Проверить всё» заполняет четыре вкладки за один обход. Для поиска точных копий читается содержимое файлов одинакового размера. Только для выбранной вкладки используйте кнопку слева."
                    )
                }
                if store.scanning && store.root == nil {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(store.activity.step).font(.headline)
                        Text(
                            "\(store.activity.count.formatted()) объектов   •   \(bytes(store.activity.bytes))   •   недоступно и пропущено \(store.activity.skipped.formatted())"
                        )
                        .monospacedDigit().foregroundStyle(.secondary)
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(
                        Color.accentMS.opacity(0.06), in: .rect(cornerRadius: 12))
                }
                if let audit = store.audit {
                    Text("Весь Mac  •  \(audit.drives) том.  •  \(stamp(audit.checkedOn))").font(
                        .callout.weight(.medium))
                    if store.kind != .leftovers {
                        Hint(
                            "Проверены доступные личные файлы. Системные каталоги, пакеты, ссылки и незагруженные файлы исключены. Облачные и общие файлы доступны для просмотра."
                        )
                    }
                    if audit.denied > 0 {
                        DisclosureGroup("Ограничения доступа и пропуски") {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(
                                    "Отказов \(audit.denied) • исключено \(audit.skipped) • ссылок \(audit.ignoredLinks) • облачных объектов \(audit.ignoredCloud)"
                                ).foregroundStyle(.secondary)
                                ForEach(audit.deniedExamples, id: \.self) { path in
                                    Text(path).font(.caption).lineLimit(1).truncationMode(.middle)
                                }
                                Button("Настройки доступа к диску…") {
                                    openSettings("com.apple.preference.security?Privacy_AllFiles")
                                }
                            }.padding(.top, 5).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                if let folder = store.root {
                    Text(folder.path).font(.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                if !store.status.isEmpty { Hint(store.status) }
                if !store.returned.isEmpty {
                    Button("Вернуть из Корзины • " + String(store.returned.count)) { restoring = true }
                        .disabled(busy).alert("Вернуть последнюю партию?", isPresented: $restoring) {
                            Button("Отмена", role: .cancel) {}
                            Button("Вернуть") { store.putBack(refresh) }
                        } message: {
                            Text(
                                "Вернём доступные файлы на свободные прежние места. Для возврата кэша закройте браузеры."
                            )
                        }
                }
                if !store.report.rows.isEmpty {
                    if store.kind != .leftovers {
                        let chosen = store.batch
                        HStack {
                            Text("Выбрано \(chosen.count) • \(bytes(chosen.reduce(0){$0+$1.size}))").font(.headline)
                            Spacer()
                            Button("Снять выбор") { store.selected = [] }.disabled(chosen.isEmpty || busy)
                            Act("Просмотреть выбор", "checklist", true) { review = chosen }.disabled(
                                chosen.isEmpty || busy
                            )
                            .accessibilityIdentifier("storage.review")
                        }
                        Hint(
                            "Корзина занимает место на диске до её очистки. Убедитесь, что у вас есть копии важных файлов."
                        )
                    }
                    TextField("Фильтр по имени или пути", text: $find).textFieldStyle(.roundedBorder)
                        .onChange(of: find) { shown = 80 }
                    let rows =
                        find.isEmpty
                        ? store.report.rows : store.report.rows.filter { $0.id.localizedCaseInsensitiveContains(find) }
                    if !find.isEmpty {
                        Hint(
                            "В фильтре \(rows.count) из \(store.report.rows.count). Установленные галочки сохраняются.")
                    }
                    LazyVStack(alignment: .leading, spacing: 11) {
                        ForEach(rows.prefix(shown)) { row in
                            ListLine()
                            FileRow(row: row, chosen: $store.selected, preview: $preview)
                        }
                        if rows.count > shown { Button("Показать ещё") { shown += 100 } }
                    }.disabled(busy)
                }
            }
        }
        .quickLookPreview($preview)
        .sheet(isPresented: Binding(get: { !review.isEmpty }, set: { if !$0 { review = [] } })) {
            ReviewTrash(rows: review) { rows in
                review = []
                if store.kind == .smart {
                    store.sendSmart(rows, done: refresh)
                } else {
                    store.move(rows, done: refresh)
                }
            }
        }
    }
}
struct FileRow: View {
    let row: Candidate
    @Binding var chosen: Set<String>
    @Binding var preview: URL?
    var body: some View {
        HStack(spacing: 10) {
            if row.canMove {
                Toggle(
                    "Выбрать " + row.url.lastPathComponent,
                    isOn: Binding(
                        get: { chosen.contains(row.id) },
                        set: { on in
                            if on { chosen.insert(row.id) } else { chosen.remove(row.id) }
                        })
                ).labelsHidden().toggleStyle(.checkbox)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(row.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(row.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(row.url.path)
                if row.reviewOnly { Text("Только просмотр").font(.caption).foregroundStyle(.secondary) }
                if let keep = row.keep {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([keep])
                    } label: {
                        Label("Останется • " + keep.path, systemImage: "checkmark.circle").lineLimit(1).truncationMode(
                            .middle)
                    }.buttonStyle(.plain).foregroundStyle(Color.accentMS).font(.caption).help(keep.path)
                } else {
                    Text(row.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if row.stamp == nil, let size = row.onDisk { Text(bytes(size)).monospacedDigit() }
            if let s = row.stamp {
                VStack(alignment: .trailing) {
                    Text(bytes(row.size)).monospacedDigit()
                    Text(stamp(s.modified, "dd.MM.yyyy")).font(.caption).foregroundStyle(.secondary)
                }.fixedSize()
                Button {
                    preview = row.url
                } label: {
                    Image(systemName: "eye")
                }.help("Быстрый просмотр").accessibilityLabel("Просмотреть")
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([row.url])
            } label: {
                Image(systemName: "folder")
            }
            .help("Показать в Finder").accessibilityLabel("Показать в Finder")
        }
    }
}
struct ReviewTrash: View {
    let rows: [Candidate]
    let confirm: ([Candidate]) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var offset = 0
    private let limit = 100
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label("Переместить в Корзину?", systemImage: "trash").font(.title2.bold())
            Text("Файлов выбрано \(rows.count) • \(bytes(rows.reduce(0){$0+$1.size}))")
            if rows.contains(where: { $0.group == .browser }) {
                let manual = rows.filter { $0.group?.automatic != true }.count
                Hint(
                    (manual == 0 ? "" : "В начале списка — выбранные вручную файлы (\(manual)). ")
                        + "Кэш браузеров будет собран в одну папку в Корзине. Закройте браузеры до завершения переноса."
                )
            }
            if rows.count > limit {
                HStack {
                    Text("Файлы \(offset+1)–\(min(rows.count,offset+limit)) из \(rows.count)").monospacedDigit()
                    Spacer()
                    Button("Назад") { offset = max(0, offset - limit) }.disabled(offset == 0)
                    Button("Дальше") { offset += limit }.disabled(offset + limit >= rows.count)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(rows.dropFirst(offset).prefix(limit)) { item in
                        if let group = item.group {
                            Text(group.rawValue + " • " + bytes(item.size)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(item.url.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if let keep = item.keep { Hint("Останется • " + keep.path) }
                        ListLine()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 230).id(offset)
            Hint(
                "Перед перемещением MacSense повторно проверит выбранные файлы. Изменённые и недоступные файлы будут пропущены. В синхронизируемых папках изменения могут затронуть другие устройства. Корзина не очищается."
            )
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("В Корзину", role: .destructive) { confirm(rows) }.accessibilityIdentifier("storage.confirm")
            }
        }.padding(24).frame(width: 570)
    }
}
