import SwiftUI
import AppKit

struct SmartPanel: View {
    @ObservedObject var store: CleanupStore
    @Binding var review: [Candidate]
    @Binding var preview: URL?
    var refresh: () -> Void
    @State private var restore = false
    @State private var details = false
    @State private var search = ""
    var body: some View {
        if store.scanning {
            HStack(spacing: 16) {
                ProgressView().controlSize(.regular)
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.activity.step).font(.headline)
                    Text(
                        "\(store.activity.count.formatted()) объектов   •   \(bytes(store.activity.bytes))   •   найдено \(store.activity.candidates.formatted())"
                    ).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Act("Остановить", "stop") { store.cancel() }
            }.padding(17).background(Color.accentMS.opacity(0.08), in: .rect(cornerRadius: 15))
            Hint("Можно продолжать работу в MacSense. Сканирование идёт в фоне, файлы не перемещаются.")
        } else {
            HStack(alignment: .center, spacing: 16) {
                Image(systemName: "internaldrive.fill").font(.system(size: 36)).foregroundStyle(Color.accentMS)
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.audit.map { "Последняя проверка • " + stamp($0.checkedOn) } ?? "Проверка всего Mac")
                        .font(.headline)
                    Text("Внутренние диски • доступные локальные данные").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Act(store.audit == nil ? "Проверить всё" : "Обновить всё", "magnifyingglass", true) {
                    search = ""; store.start()
                }.disabled(store.moving).accessibilityIdentifier("storage.smart.start")
            }.padding(16).background(Color.accentMS.opacity(0.07), in: .rect(cornerRadius: 14))
            if let audit = store.audit, !audit.sections.isEmpty {
                HStack(spacing: 8) {
                    ForEach([ScanKind.large, .twins, .leftovers]) { mode in
                        Button {
                            store.kind = mode
                        } label: {
                            HStack {
                                Text(mode.rawValue); Spacer();
                                Text((audit.sections[mode]?.count ?? 0).formatted()).bold();
                                Image(systemName: "chevron.right").font(.caption)
                            }
                            .padding(10).background(Color.accentMS.opacity(0.065), in: .rect(cornerRadius: 10))
                        }.buttonStyle(.plain).disabled(store.moving)
                    }
                }
            }
            if store.audit == nil {
                Hint(
                    "Одна проверка заполнит все четыре вкладки. Для точных копий MacSense сравнит содержимое локальных файлов одного размера. Пороги задаются на соседних вкладках. Удаление требует подтверждения."
                )
                Divider()
                ForEach(CleaningClass.allCases) { section in
                    RowInfo(
                        section.rawValue, section.explanation, section.automatic ? "Рекомендуем" : "Вручную",
                        section.icon)
                }
            }
            if !store.status.isEmpty { Text(store.status).font(.callout.weight(.medium)).textSelection(.enabled) }
            if store.moving {
                HStack {
                    ProgressView().controlSize(.small); Text(store.moveMessage)
                }
            }
            if !store.returned.isEmpty {
                Button("Вернуть из Корзины • \(store.returned.count)") { restore = true }.disabled(store.moving)
                    .alert("Вернуть файлы на прежние места?", isPresented: $restore) {
                        Button("Отмена", role: .cancel) {}
                        Button("Вернуть") { store.putBack(refresh) }
                    } message: {
                        Text(
                            "Вернём файлы последней очистки всего Mac, если они не изменились и прежние пути свободны.")
                    }
            }
            if let report = store.audit {
                let rows = report.entries.filter { store.selected.contains($0.id) }
                let groups = Dictionary(grouping: report.entries, by: { $0.group })
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Выбрано \(rows.count.formatted())").font(.callout).foregroundStyle(.secondary)
                        Text(bytes(rows.reduce(0) { $0 + $1.size })).font(.title2.bold()).monospacedDigit()
                    }
                    Spacer()
                    Button("Рекомендованные") { store.selected = report.suggested }.disabled(report.suggested.isEmpty)
                    Button("Снять выбор") { store.selected = [] }.disabled(rows.isEmpty)
                    Act("Просмотреть выбор", "checklist", true) {
                        review =
                            rows.filter { $0.group?.automatic != true } + rows.filter { $0.group?.automatic == true }
                    }.disabled(rows.isEmpty).accessibilityIdentifier("storage.smart.review")
                }.disabled(store.moving)
                if !report.entries.isEmpty {
                    Hint(
                        "Рекомендуем только старые фрагменты кэша и архивные логи. Закройте браузеры перед очисткой кэша. Объём приблизительный, место освободится после очистки Корзины в Finder."
                    )
                    TextField("Фильтр по имени или пути", text: $search).textFieldStyle(.roundedBorder)
                    if !search.isEmpty {
                        Hint("Фильтр не меняет уже отмеченные файлы. Итоговый список покажет весь выбор.")
                    }
                    ForEach(CleaningClass.allCases) { category in
                        if let list = groups[category] {
                            let shown =
                                search.isEmpty ? list : list.filter { $0.id.localizedCaseInsensitiveContains(search) }
                            if category == .browser {
                                let apps = Dictionary(grouping: shown, by: { $0.browserName })
                                ForEach(apps.keys.sorted(), id: \.self) { app in
                                    if let files = apps[app] {
                                        CleanGroupView(
                                            category: category, list: files, selected: $store.selected,
                                            preview: $preview, browser: app
                                        ).disabled(store.moving)
                                    }
                                }
                            } else if !shown.isEmpty {
                                CleanGroupView(
                                    category: category, list: shown, selected: $store.selected, preview: $preview
                                ).disabled(store.moving)
                            }
                        }
                    }
                } else {
                    Hint("Среди проверенных данных нет подходящих файлов для очистки.")
                }
                Divider()
                DisclosureGroup("Что проверено • \(bytes(report.total))", isExpanded: $details) {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(DiskArea.allCases) { area in
                            let sum = report.areas[area] ?? 0
                            HStack {
                                Text(area.rawValue).frame(width: 127, alignment: .leading)
                                ProgressView(value: Double(sum), total: max(1, Double(report.total))).progressViewStyle(
                                    .linear)
                                Text(bytes(sum)).monospacedDigit().frame(width: 94, alignment: .trailing)
                            }
                        }
                        Hint(
                            "Томов \(report.drives) • недоступно \(report.denied) • исключено \(report.skipped) • ссылок \(report.ignoredLinks) • облачных объектов \(report.ignoredCloud). Считаем выделенные блоки. Снимки, клоны APFS и ограничения доступа могут давать расхождение с данными macOS."
                        )
                        if !report.deniedExamples.isEmpty {
                            Text("Примеры пропусков").font(.headline)
                            ForEach(report.deniedExamples, id: \.self) { path in
                                Text(path).textSelection(.enabled).font(.caption).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }.padding(.top, 7)
                }
            }
            Hint(
                "Система и приложения учитываются только для оценки объёма. Приватные хранилища, папки других пользователей, внешние и сетевые диски, ссылки и незагруженные файлы исключены."
            )
            if store.audit?.denied ?? 0 > 0 {
                Button("Настройки доступа к диску…") { openSettings("com.apple.preference.security?Privacy_AllFiles") }
                Hint("Часть данных закрыта macOS. Доступ можно изменить вручную и повторить проверку.")
            }
        }
    }
}
struct CleanGroupView: View {
    let category: CleaningClass
    let list: [Candidate]
    @Binding var selected: Set<String>
    @Binding var preview: URL?
    var browser: String?
    @State private var more = 40
    @State private var expanded = false
    var body: some View {
        let chosen = list.filter { selected.contains($0.id) }.count
        let all = chosen == list.count
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Hint(category.explanation)
                    Spacer()
                    Button(all ? "Снять в группе" : "Выбрать в группе") {
                        if all { selected.subtract(list.map(\.id)) } else { selected.formUnion(list.map(\.id)) }
                    }
                }
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(list.prefix(more)) { row in
                        ListLine()
                        FileRow(row: row, chosen: $selected, preview: $preview)
                    }
                    if list.count > more { Button("Показать ещё") { more += 60 } }
                }
            }.padding(.top, 7)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: category.icon).foregroundStyle(Color.accentMS).frame(width: 22)
                Text(browser.map { "Кэш • " + $0 } ?? category.rawValue).font(.headline)
                Text("\(chosen) из \(list.count)").foregroundStyle(.secondary).font(.callout)
                Spacer()
                Text(bytes(list.reduce(0) { $0 + $1.size })).monospacedDigit().fontWeight(.medium)
            }.contentShape(Rectangle()).onTapGesture { expanded.toggle() }
        }.padding(12).background(.primary.opacity(0.035), in: .rect(cornerRadius: 12))
    }
}
