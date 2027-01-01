import SwiftUI
import AppKit

struct NativeBadge: View {
    let url: URL?
    var size: CGFloat = 27
    var fallback = "app.dashed"
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: fallback).foregroundStyle(Color.accentMS).frame(
                    maxWidth: .infinity, maxHeight: .infinity
                ).background(Color.accentMS.opacity(0.08), in: .rect(cornerRadius: 7))
            }
        }.frame(width: size, height: size).accessibilityHidden(true).task(id: url) {
            image = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
    }
}
enum ProcessScope: String, CaseIterable, Identifiable {
    case all = "Все", busy = "Занимают CPU", apps = "Приложения", recent = "Запущены за 15 мин"
    var id: Self { self }
    func includes(_ task: TaskStat, now: Date) -> Bool {
        switch self {
        case .all: true
        case .busy: task.cpu > 0 || task.state.hasPrefix("R")
        case .apps: task.ownerURL != nil
        case .recent: task.started.map { (0...900).contains(now.timeIntervalSince($0)) } ?? false
        }
    }
}
struct ProcessBrowser: View {
    @ObservedObject var h: Hub
    @State private var order = ProcessOrder.cpu
    @State private var descending = true
    @State private var scope = ProcessScope.all
    @State private var search = ""
    @State private var selected: UUID?
    @State private var pending: String?
    @State private var creating = false
    @State private var deleting = false
    @State private var name = ""
    @State private var limit = 40
    @State private var frozen: [TaskStat]?
    @State private var frozenAt: Date?
    @State private var asBytes = false
    private var lists: [ProcessList] { h.log.processLists ?? [] }
    private var current: ProcessList? { lists.first { $0.id == selected } }
    private var rows: [TaskStat] {
        let date = frozenAt ?? h.live.sampled ?? Date()
        let members = allForEditing ? nil : current?.members
        let query = search.trimmingCharacters(in: .whitespaces)
        let data = (frozen ?? h.live.tasks).filter { p in
            (members?.contains(p.name) ?? true) && scope.includes(p, now: date)
                && (query.isEmpty || p.name.localizedCaseInsensitiveContains(query) || String(p.id).contains(query))
        }
        return order.ordered(data, descending: descending)
    }
    private func edit(_ process: String) {
        guard let id = selected, var updated = h.log.processLists,
            let index = updated.firstIndex(where: { $0.id == id })
        else { pending = process; name = ""; creating = true; return }
        if updated[index].members.contains(process) {
            updated[index].members.remove(process)
        } else {
            updated[index].members.insert(process)
        }
        h.log.processLists = updated; h.save()
    }
    private var clean: String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(50)) }
    private func create() {
        guard !clean.isEmpty else { return }
        var collection = ProcessList(name: clean)
        if let pending { collection.members.insert(pending) }
        h.log.processLists = lists + [collection]; h.save()
        selected = collection.id; pending = nil; search = ""; scope = .all
    }
    @State private var allForEditing = false
    var body: some View {
        Paper("Активные процессы", "list.bullet") {
            HStack(spacing: 9) {
                TextField("Имя или PID", text: $search).textFieldStyle(.roundedBorder)
                Picker("Показать", selection: $scope) {
                    ForEach(ProcessScope.allCases) { s in Text(s.rawValue).tag(s) }
                }.labelsHidden().frame(width: 163)
                Picker("Сортировка", selection: $order) {
                    ForEach(ProcessOrder.allCases) { s in Text(s.rawValue).tag(s) }
                }.frame(width: 187)
                Button {
                    descending.toggle()
                } label: {
                    Image(systemName: descending ? "arrow.down" : "arrow.up")
                }
                .help(
                    descending
                        ? "По убыванию. Нажмите для сортировки по возрастанию"
                        : "По возрастанию. Нажмите для сортировки по убыванию"
                )
                .accessibilityLabel(descending ? "По убыванию" : "По возрастанию")
                Button(frozen == nil ? "Пауза" : "Продолжить") {
                    frozen = frozen == nil ? h.live.tasks : nil;
                    frozenAt = frozen == nil ? nil : (h.live.sampled ?? Date())
                }
            }
            HStack(spacing: 9) {
                Picker("Список", selection: $selected) {
                    Text("Все процессы").tag(UUID?.none)
                    ForEach(lists) { entry in Text(entry.name).tag(Optional(entry.id)) }
                }.frame(maxWidth: 224)
                Button {
                    pending = nil; name = ""; creating = true
                } label: {
                    Label("Новый", systemImage: "plus")
                }
                if let current {
                    Button(allForEditing ? "К списку" : "Добавить процессы") { allForEditing.toggle() }
                    Menu {
                        ForEach(current.members.sorted(), id: \.self) { key in
                            Button("Убрать " + key) { edit(key) }
                        }
                        Divider()
                        Button("Удалить список", role: .destructive) { deleting = true }
                    } label: {
                        Image(systemName: "ellipsis")
                    }.frame(width: 48)
                }
                Spacer()
                Toggle("В байтах", isOn: $asBytes)
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }.help("Мониторинг системы")
            }
            if current != nil && allForEditing {
                Hint("Отметьте звёздочкой процессы для списка. Нажмите «К списку», чтобы увидеть выбранные.")
            }
            let data = rows
            HStack {
                Text("Найдено " + String(data.count)).foregroundStyle(.secondary)
                Spacer()
                Text(order.rawValue + " • " + (descending ? "по убыванию" : "по возрастанию")).foregroundStyle(
                    .secondary)
                if frozen != nil { Text("Снимок").foregroundStyle(.orange) }
            }.font(.caption)
            HStack {
                Color.clear.frame(width: 24, height: 1)
                heading("Процесс", .name)
                Spacer()
                heading("PID", .pid).frame(width: 57, alignment: .trailing)
                heading("Запуск", .time).frame(width: 99, alignment: .trailing)
                heading("CPU", .cpu).frame(width: 70, alignment: .trailing)
                heading("Память", .memory).frame(width: 125, alignment: .trailing)
                Color.clear.frame(width: 24, height: 1)
            }
            if data.isEmpty {
                Hint(
                    current != nil
                        ? "Сейчас нет совпадений. Добавьте процессы или измените фильтр."
                        : "Нет процессов по этим условиям.")
            }
            let marks = current?.members ?? []
            LazyVStack(alignment: .leading, spacing: 9) {
                ForEach(data.prefix(limit)) { p in
                    ListLine()
                    HStack {
                        Button {
                            edit(p.name)
                        } label: {
                            Image(systemName: marks.contains(p.name) ? "star.fill" : "star").foregroundStyle(
                                marks.contains(p.name) ? Color.orange : Color.secondary)
                        }.buttonStyle(.plain)
                            .frame(width: 24).help(
                                current == nil ? "Создать список с этим процессом" : "Изменить состав списка")
                        Button {
                            if let url = p.ownerURL { h.appCard = CardSelection8(url: url) }
                        } label: {
                            HStack {
                                NativeBadge(url: p.ownerURL, size: 22, fallback: "gearshape")
                                Text(p.name).lineLimit(1).truncationMode(.middle)
                            }
                        }.buttonStyle(.plain).disabled(p.ownerURL == nil).help(
                            p.ownerURL == nil ? p.name : "Карточка • " + p.name)
                        Spacer(minLength: 0)
                        Text(String(p.id)).frame(width: 57, alignment: .trailing)
                        Text(p.started.map { stamp($0, "dd.MM HH:mm") } ?? dash).frame(width: 99, alignment: .trailing)
                            .help(p.started.map { stamp($0, "dd.MM.yyyy HH:mm:ss") } ?? dash)
                        Text(num(p.cpu) + " %").frame(width: 70, alignment: .trailing)
                        Text(asBytes ? p.memory.formatted() : num(Double(p.memory) / 1_048_576, 2) + " МиБ").lineLimit(
                            1
                        )
                        .minimumScaleFactor(0.72).frame(width: 125, alignment: .trailing).help(
                            p.memory.formatted() + " байт RSS")
                        if frozen == nil {
                            QuitAppControl(process: p, h: h).frame(width: 24)
                        } else {
                            Color.clear.frame(width: 24, height: 2)
                        }
                    }.font(.callout).monospacedDigit()
                }
                if data.count > limit { Button("Показать ещё • осталось \(data.count-limit)") { limit += 60 } }
            }
            Hint(
                "CPU указан на одно ядро и может превышать 100 %. Память RSS включает общие страницы. Список запоминает имена процессов и сохраняется на этом Mac."
            )
        }
        .onChange(of: selected) {
            allForEditing = false; limit = 40
        }
        .onChange(of: scope) { limit = 40 }
        .onChange(of: search) { limit = 40 }
        .alert("Новый список процессов", isPresented: $creating) {
            TextField("Название", text: $name)
            Button("Отмена", role: .cancel) { pending = nil }
            Button("Создать") {
                let empty = pending == nil; create(); if empty { scope = .all }
            }.disabled(clean.isEmpty || lists.contains { $0.name.caseInsensitiveCompare(clean) == .orderedSame })
        } message: {
            Text(
                pending.map { "Первый процесс — " + $0 }
                    ?? "После создания нажмите «Добавить процессы» и отметьте их звёздочкой.")
        }
        .alert("Удалить список?", isPresented: $deleting) {
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) {
                h.log.processLists = lists.filter { $0.id != selected }; selected = nil; h.save()
            }
        } message: {
            Text("Программы продолжат работать.")
        }
    }
    private func heading(_ text: String, _ key: ProcessOrder) -> some View {
        Button {
            if order == key { descending.toggle() } else { order = key; descending = key != .name }
        } label: {
            HStack(spacing: 3) {
                Text(text)
                if order == key { Image(systemName: descending ? "arrow.down" : "arrow.up") }
            }.font(.caption.weight(.semibold))
        }.buttonStyle(.plain).foregroundStyle(order == key ? Color.accentMS : Color.secondary)
    }
}
struct AppPowerPanel: View {
    @ObservedObject var h: Hub
    @State private var batteryOnly = false
    @State private var showAll = false
    var body: some View {
        Paper("Расход энергии по приложениям", "bolt.fill") {
            let meter = h.power
            HStack {
                Picker("Период", selection: $batteryOnly) {
                    Text("Сейчас").tag(false); Text("От батареи • 24 ч").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 310)
                Spacer()
                Button("Обновить") { h.update() }.disabled(h.loading)
            }
            let items = batteryOnly ? meter.daily : meter.instant
            if batteryOnly {
                Hint(
                    h.log.collect
                        ? "За последние сутки в этом сеансе измерено " + num(meter.duration / 60)
                            + " мин работы от батареи. Зарядка исключена."
                        : "Для накопления расхода от батареи включите историю в «Приватности».")
            } else {
                Hint(
                    (h.live.battery?.ac == true ? "Сейчас подключена зарядка. " : "")
                        + "Средняя мощность процессов за последние " + num(meter.span, 0) + " с.")
            }
            if items.isEmpty {
                Hint(
                    batteryOnly
                        ? "Пока нет данных о работе без зарядки. Оставьте MacSense запущенным."
                        : "Нужны два замера энергии приложений. Если счётчики недоступны, список останется пустым.")
            }
            let maximum = items.first?.nanojoules ?? 1
            let foregroundApps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            ForEach(items.prefix(showAll ? items.count : 8)) { entry in
                HStack(spacing: 12) {
                    Button {
                        h.appCard = CardSelection8(url: entry.url)
                    } label: {
                        NativeBadge(url: entry.url, size: 26)
                    }.buttonStyle(.plain).help("Открыть карточку программы")
                    Text(entry.name).frame(width: 168, alignment: .leading).lineLimit(1).truncationMode(.middle)
                    ProgressView(value: min(1, entry.nanojoules / maximum)).progressViewStyle(.linear)
                    Text(batteryOnly ? num(entry.mWh, 3) + " мВт·ч" : num(entry.mW(meter.span), 2) + " мВт")
                        .monospacedDigit().frame(minWidth: 134, alignment: .trailing)
                    if !batteryOnly {
                        Group {
                            if let running = foregroundApps.first(where: { $0.bundleURL?.path == entry.id }),
                                let task = h.live.tasks.first(where: {
                                    $0.id == Int(running.processIdentifier) && $0.ownerURL?.path == entry.id
                                })
                            {
                                QuitAppControl(process: task, h: h)
                            } else {
                                Color.clear.frame(height: 1)
                            }
                        }.frame(width: 22)
                    }
                }
            }
            if !batteryOnly && !items.isEmpty {
                Hint(
                    "Чтобы снизить расход, приостановите ненужную работу в программе или нажмите кнопку остановки рядом с ней для запроса выхода. Сохраните документы перед подтверждением."
                )
            }
            if items.count > 8 { Button(showAll ? "Свернуть" : "Все приложения (\(items.count))") { showAll.toggle() } }
            Hint(
                "Оценка по счётчикам энергии процессов macOS. Дочерние процессы по возможности объединены. Подсветка и часть системных затрат не относятся к отдельным приложениям."
            )
            Act("Ночной отчёт", "moon.stars") { h.jump(.sleep) }
        }.task { if !testing { h.update() } }
    }
}
