import AppKit
import SwiftUI
import Darwin

struct CardSelection8: Identifiable {
    var url: URL
    var id: String { url.path }
}
struct TaskGPU8 {
    var pid: pid_t
    var token: UInt64
    var ns: UInt64
    static func sample(_ row: TaskStat) -> Self? {
        guard row.token != 0, let pid = pid_t(exactly: row.id) else { return nil }
        var port: mach_port_t = 0
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var data = task_power_info_v2()
        var n = mach_msg_type_number_t(MemoryLayout.size(ofValue: data) / 4)
        let result = withUnsafeMutablePointer(to: &data) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                task_info(port, task_flavor_t(TASK_POWER_INFO_V2), $0, &n)
            }
        }
        guard result == KERN_SUCCESS, data.gpu_energy.task_gpu_utilisation > 0 else { return nil }
        return Self(pid: pid, token: row.token, ns: data.gpu_energy.task_gpu_utilisation)
    }
    static func rate(_ old: [Self], _ fresh: [Self], _ span: Double) -> Double? {
        guard (0.25...90).contains(span) else { return nil }
        let delta = fresh.compactMap { row -> Double? in
            guard let before = old.first(where: { $0.pid == row.pid && $0.token == row.token }), row.ns >= before.ns
            else { return nil }
            return Double(row.ns - before.ns)
        }
        return delta.isEmpty ? nil : delta.reduce(0, +) / (span * 10_000_000)
    }
}
struct CardHistory8: View {
    @ObservedObject var memory: MemoryController
    @ObservedObject var catalog: LoginCatalog
    let agents: [AutoEntry]
    let id: String
    let name: String
    let bundle: String
    var body: some View {
        let start = LaunchApp.combined(catalog.entries, agents: agents).first { $0.id == id }
        let events = memory.reports.filter { row in
            if !bundle.isEmpty, let found = row.bundle { return found == bundle }
            return row.name == name
        }
        RowInfo(
            "Автозапуск", start?.reason ?? "По данным macOS",
            start?.disposition ?? (catalog.busy ? "Проверка…" : catalog.unavailable ? "Нет доступа" : "Не найден"),
            "power")
        HStack {
            RowInfo(
                "Отчёты о сбоях", memory.reading ? "Читаю…" : memory.scanState,
                memory.scanState.isEmpty ? dash : String(events.count), "waveform.path.ecg")
            Button("Проверить") { memory.read(memory.folder) }.disabled(memory.reading)
        }
        ForEach(events.prefix(5)) { e in
            Button(stamp(e.date, "dd.MM HH:mm") + " • " + e.code) {
                NSWorkspace.shared.activateFileViewerSelecting([e.file])
            }
            .buttonStyle(.link)
        }
    }
}
struct AppCard8: View {
    @ObservedObject var h: Hub
    @ObservedObject var list: ProgramList
    let url: URL
    @Environment(\.dismiss) var dismiss
    @State private var review = false
    @State private var gpu: Double?
    @State private var prior = [TaskGPU8]()
    @State private var time = Date.distantPast
    @State private var disk: ProgramItem?
    var app: InstalledProgram? { list.entries.first { $0.id == url.path } }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var rows: [TaskStat] { h.live.tasks.filter { $0.ownerURL?.path == url.path } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                NativeBadge(url: url, size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.title2.bold()).lineLimit(1)
                    Hint(
                        (app?.version ?? Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                            as? String ?? dash) + "  •  "
                            + (rows.isEmpty ? "Нет активных процессов" : "Процессов • \(rows.count)"))
                }
                Spacer()
                Button("Готово") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    measures
                    Paper("За сегодня", "clock") {
                        totals
                    }
                    Paper("Приложение и данные", "internaldrive") {
                        RowInfo(
                            "На диске", url.path,
                            (app?.total ?? disk?.size).map(bytes) ?? (list.checking ? "Подсчёт…" : dash), "app")
                        if let app {
                            let caches = app.data.filter {
                                $0.url.deletingLastPathComponent().lastPathComponent == "Caches"
                            }
                            RowInfo(
                                "Кэш", "В папке Library/Caches по идентификатору",
                                caches.isEmpty ? "Не найден" : bytes(caches.reduce(0) { $0 + $1.size }), "archivebox")
                        }
                        CardHistory8(
                            memory: h.mind, catalog: h.logins, agents: h.auto, id: url.path, name: name,
                            bundle: app?.bundle ?? InstalledProgram.identifier(url) ?? "")
                        if let app { UpdateLine8(app: app, manager: h.updates8, compact: true) }
                    }
                    if !list.message.isEmpty { Hint(list.message) }
                }.padding(.horizontal, 2)
            }
            HStack {
                Button("В Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                if let row = rows.first(where: { QuitAppControl(process: $0, h: h).eligible() != nil }) {
                    Text("Завершить")
                    QuitAppControl(process: row, h: h)
                }
                Spacer()
                if let app, !app.protected {
                    Act("Удаление…", "trash", danger: true) { review = true }.disabled(list.checking || list.moving)
                }
            }
        }.padding(20).frame(width: 660, height: 610)
            .sheet(isPresented: $review) { if let app { ProgramReview(app: app, list: list) } }
            .onChange(of: app?.id) { old, new in if old != nil && new == nil { dismiss() } }
            .task {
                guard !testing else { return }
                if list.checked == nil { list.refresh() }
                h.logins.refresh(); h.update()
                if app == nil {
                    let location = url;
                    disk = await Task.detached(priority: .utility) { ProgramItem.read(location) }.value
                }
            }
            .task(id: h.live.sampled) {
                guard !testing else { return }
                let processes = rows, now = Date()
                let counters = await Task.detached(priority: .utility) { processes.compactMap(TaskGPU8.sample) }.value
                guard !Task.isCancelled else { return }
                gpu = TaskGPU8.rate(prior, counters, now.timeIntervalSince(time)); prior = counters; time = now
            }
    }
    var measures: some View {
        let tasks = rows
        let power = h.power.instant.first { $0.id == url.path }
        let overall = h.live.gpu.map { "Весь Mac • " + num($0) + " %" } ?? "Нет счётчика"
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Metric(
                    "CPU", tasks.isEmpty ? dash : num(tasks.reduce(0) { $0 + $1.cpu }) + " %", "100 % на ядро", "cpu")
                Metric(
                    "Память", tasks.isEmpty ? dash : bytes(tasks.reduce(0) { $0 + $1.memory }), "Сумма RSS",
                    "memorychip")
                Metric("GPU", gpu.map { num($0) + " %" } ?? dash, overall, "display")
            }
            RowInfo(
                "Мощность", "Оценка по процессам за последний интервал",
                power.map { num($0.mW(h.power.span)) + " мВт" } ?? dash, "bolt")
        }
    }
    @ViewBuilder var totals: some View {
        let book = h.tracker.book
        let groups = book.summary(since: Calendar.current.startOfDay(for: Date())).values
        let localized =
            NSRunningApplication.runningApplications(withBundleIdentifier: app?.bundle ?? "").first {
                $0.bundleURL?.path == url.path
            }?.localizedName ?? name
        let item = groups[name] ?? groups[localized]
        let currentSeconds = groups[localized]?.seconds ?? item?.seconds
        RowInfo(
            "От аккумулятора", "Расход при отключённой зарядке", item.map { num($0.energy, 2) + " мВт·ч" } ?? dash,
            "battery.75percent")
        RowInfo(
            "Активное окно", "Время на переднем плане",
            book.timeEnabled ? currentSeconds.map { UsageKind.duration($0) } ?? dash : "Учёт выключен", "timer")
        RowInfo(
            "Трафик", "Входящий и исходящий",
            book.trafficEnabled ? item.map { bytes(Int64($0.traffic)) } ?? dash : "Учёт выключен", "network")
        Hint(
            "История группируется по названию. Учёт времени и трафика включается в разделах «Нагрузка» и «Интернет». Прочерк означает, что измерений нет."
        )
    }
}

struct AppBadge8: View {
    let h: Hub
    let url: URL?
    var size: CGFloat
    var fallback = "app.dashed"
    var body: some View {
        if let url, url.isFileURL, url.pathExtension.lowercased() == "app" {
            Button {
                h.appCard = CardSelection8(url: url)
            } label: {
                NativeBadge(url: url, size: size, fallback: fallback)
            }
            .buttonStyle(.plain).help("Открыть карточку программы")
            .accessibilityLabel("Карточка • " + url.deletingPathExtension().lastPathComponent)
        } else {
            NativeBadge(url: url, size: size, fallback: fallback)
        }
    }
}
