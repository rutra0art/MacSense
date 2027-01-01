import AppKit
import SwiftUI
import FoundationModels

enum Feature: String, CaseIterable, Identifiable, Codable {
    case recorder, growth, sleep, workspace, updates, efficiency, chat, disks, traffic, folders, clipboard, windows,
        convert, rename, shots, focus
    var id: String { rawValue }
    var name: String {
        switch self {
        case .recorder: return "Последние 10 минут"
        case .growth: return "Рост памяти"
        case .sleep: return "Ночной отчёт"
        case .workspace: return "Сценарии мониторов"
        case .updates: return "После обновления"
        case .efficiency: return "Экономия заряда"
        case .chat: return "Спросить MacSense"
        case .disks: return "Диски и USB"
        case .traffic: return "Сеть и Wi-Fi"
        case .folders: return "Рост папок"
        case .clipboard: return "Буфер обмена"
        case .windows: return "Управление окнами"
        case .convert: return "Конвертер"
        case .rename: return "Переименование"
        case .shots: return "Снимки экрана"
        case .focus: return "Фокус и перерывы"
        }
    }
    var icon: String {
        switch self {
        case .recorder: return "waveform.path.ecg"
        case .growth: return "memorychip"
        case .sleep: return "moon.stars"
        case .workspace: return "display.2"
        case .updates: return "arrow.triangle.2.circlepath"
        case .efficiency: return "leaf"
        case .chat: return "bubble.left.and.bubble.right"
        case .disks: return "externaldrive"
        case .traffic: return "wifi"
        case .folders: return "folder"
        case .clipboard: return "doc.on.clipboard"
        case .windows: return "rectangle.split.2x1"
        case .convert: return "doc.richtext"
        case .rename: return "character.cursor.ibeam"
        case .shots: return "camera.viewfinder"
        case .focus: return "timer"
        }
    }
    var pilot: Bool { [.recorder, .growth, .sleep, .workspace, .updates, .efficiency, .chat].contains(self) }
    var keywords: String {
        switch self {
        case .recorder: return "черный ящик зависло зависание лаги подвисает завис история"
        case .growth: return "утечка растет оперативка перезапустить"
        case .sleep: return "ночь разряд ночью пробуждения"
        case .workspace: return "монитор подключение профиль приложения"
        case .updates: return "сравнение обновление версии"
        case .efficiency: return "экономия энергии заряд батарея"
        case .chat: return "чат помощник вопрос ответ локальный"
        case .disks: return "носитель извлечь флешка история usb диски"
        case .traffic: return "скорость интернет качество wifi сигнал"
        case .folders: return "папка исчезло куда уходит место файлы"
        case .clipboard: return "копии скопировал вставить буфер"
        case .windows: return "окна плитка клавиши"
        case .convert: return "конвертация pdf png jpg jpeg документы фото rtf текст"
        case .rename: return "пакетное назвать имена"
        case .shots: return "скриншоты скриншот снимок"
        case .focus: return "таймер помодоро концентрация перерыв"
        }
    }
}
enum Tile: String, CaseIterable, Identifiable, Codable {
    case stats, pilot, charts, timeline, advice, shortcuts
    var id: String { rawValue }
    var title: String {
        switch self {
        case .stats: return "Основные показатели"
        case .pilot: return "Подсказки Автопилота"
        case .charts: return "График и подключения"
        case .timeline: return "Последние события"
        case .advice: return "Диагностика"
        case .shortcuts: return "Быстрые действия"
        }
    }
}
enum Hue: String, CaseIterable, Identifiable, Codable {
    case ocean, forest, iris
    var id: String { rawValue }
    var title: String { self == .ocean ? "Океан" : self == .forest ? "Малахит" : "Ирис" }
    var solid: Color {
        switch self {
        case .ocean: return Color(red: 0.18, green: 0.30, blue: 0.77)
        case .forest: return Color(red: 0.01, green: 0.42, blue: 0.34)
        case .iris: return Color(red: 0.39, green: 0.23, blue: 0.73)
        }
    }
    var tints: [Color] {
        switch self {
        case .ocean:
            return [Color(red: 0.078, green: 0.15, blue: 0.36), solid, Color(red: 0.15, green: 0.43, blue: 0.79)]
        case .forest:
            return [Color(red: 0.02, green: 0.20, blue: 0.22), solid, Color(red: 0.10, green: 0.52, blue: 0.44)]
        case .iris:
            return [Color(red: 0.17, green: 0.10, blue: 0.34), solid, Color(red: 0.56, green: 0.33, blue: 0.80)]
        }
    }
}
struct SettingsV3: Codable, Equatable {
    var welcomed = false
    var disabled: Set<Feature> = []
    var order = Tile.allCases
    var hidden: Set<Tile> = [.shortcuts]
    var tint = Hue.ocean
    var menuCPU = false
    var menuRAM = false
    var menuBattery = false
    func has(_ feature: Feature) -> Bool { !disabled.contains(feature) }
    mutating func move(_ source: Tile, to target: Tile) {
        guard let i = order.firstIndex(of: source), let j = order.firstIndex(of: target), i != j else { return }
        order.remove(at: i)
        order.insert(source, at: j)
    }
}
struct AppReading: Codable {
    let bundle: String
    let name: String
    let pid: Int32
    let version: String
    let memory: Int64
    let cpu: Double
    let launch: Date?
}
struct Growth: Identifiable {
    var id: String { current.bundle }
    let current: AppReading
    let initial: Int64
    let seconds: Double
    var delta: Int64 { current.memory - initial }
    static func find(_ points: [Sample]) -> [Self] {
        guard let last = points.last, let apps = last.apps else { return [] }
        var results = [Self]()
        for app in apps {
            var sequence = [(Date, Int64)]()
            for item in points.reversed() {
                if last.date.timeIntervalSince(item.date) > 7200
                    || (sequence.last?.0.timeIntervalSince(item.date) ?? 0) > 480
                {
                    break
                }
                guard
                    let reading = item.apps?.first(where: {
                        $0.bundle == app.bundle && $0.pid == app.pid && $0.launch == app.launch
                            && $0.version == app.version
                    })
                else { break }
                sequence.append((item.date, reading.memory))
                if item.discontinuity == true { break }
            }
            guard sequence.count >= 4, let first = sequence.last, last.date.timeIntervalSince(first.0) >= 890,
                app.memory - first.1 >= 256 * 1024 * 1024, Double(app.memory) > Double(first.1) * 1.25
            else { continue }
            let rises = zip(sequence, sequence.dropFirst()).filter { $0.0.1 > $0.1.1 }.count
            guard rises * 3 >= (sequence.count - 1) * 2 else { continue }
            results.append(Self(current: app, initial: first.1, seconds: last.date.timeIntervalSince(first.0)))
        }
        return results.sorted { $0.delta > $1.delta }
    }
}
struct VersionChange: Identifiable {
    var id: String { bundle }
    var bundle: String
    let name: String
    let from: String
    let to: String
    let date: Date
    let old: [AppReading]
    let new: [AppReading]
    static func find(_ points: [Sample]) -> [Self] {
        var series = [String: [(Date, AppReading)]]()
        for p in points {
            for a in p.apps ?? [] where !a.version.isEmpty { series[a.bundle, default: []].append((p.date, a)) }
        }
        var result = [Self]()
        for (key, rows) in series {
            guard let last = rows.last, let index = rows.lastIndex(where: { $0.1.version != last.1.version }) else {
                continue
            }
            let prev = rows[index].1.version
            let history = rows[...index].reversed().prefix(while: { $0.1.version == prev }).prefix(36).map(\.1)
            let recent = rows[(index + 1)...].prefix(36).map(\.1)
            result.append(
                Self(
                    bundle: key, name: last.1.name, from: prev, to: last.1.version, date: rows[index + 1].0,
                    old: history, new: recent))
        }
        return result.sorted { $0.date > $1.date }
    }
}
struct NightLog: Identifiable {
    var id: Date { start.date }
    let start: SleepEvent
    let end: SleepEvent
    let background: [SleepEvent]
    var elapsed: TimeInterval { end.date.timeIntervalSince(start.date) }
    var loss: Int? {
        guard let a = start.charge, let b = end.charge, (0...100).contains(a), (0...100).contains(b) else { return nil }
        return a - b
    }
    static func overnight(_ events: [SleepEvent], now: Date = Date(), calendar: Calendar = .current) -> [Self] {
        let day = calendar.startOfDay(for: now)
        let offset = calendar.component(.hour, from: now) >= 22 ? 0 : -1
        guard let evening = calendar.date(byAdding: .day, value: offset, to: day),
            let morning = calendar.date(byAdding: .day, value: 1, to: evening),
            let start = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: evening),
            let end = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: morning)
        else { return [] }
        return sessions(events).filter { period in
            period.end.date <= now && min(end, period.end.date).timeIntervalSince(max(start, period.start.date)) >= 300
        }
    }
    static func sessions(_ events: [SleepEvent]) -> [Self] {
        var result = [Self]()
        var start: SleepEvent?
        var dark = [SleepEvent]()
        for event in events.sorted(by: { $0.date < $1.date }) {
            if event.kind == "Sleep", start == nil {
                start = event; dark = []
            } else if event.kind == "DarkWake", start != nil {
                dark.append(event)
            } else if event.kind == "Wake", let first = start {
                if event.date.timeIntervalSince(first.date) >= 300 {
                    result.append(Self(start: first, end: event, background: dark))
                }
                start = nil
            }
        }
        return result.sorted { $0.elapsed > $1.elapsed }
    }
}
struct PilotFrame: Identifiable {
    let sample: Sample
    let leaders: [TaskStat]
    var id: Date { sample.date }
}
struct ScreenMatch {
    static func best(_ desks: [Desk], _ screens: [SavedScreen]) -> Desk? {
        guard screens.count > 1 else { return nil }
        return desks.first { profile in
            profile.screens.count == screens.count
                && profile.screens.allSatisfy { saved in
                    screens.contains {
                        $0.number == saved.number && $0.name == saved.name && $0.w == saved.w && $0.h == saved.h
                    }
                }
        }
    }
}
struct PilotMessage: Identifiable {
    let id = UUID()
    let person: Bool
    let body: String
    var page: Page?
}

@MainActor final class PilotHistory: ObservableObject {
    @Published var frames = [PilotFrame]()
    @Published var frozen: [PilotFrame]?
    @Published var marked: Date?
    @Published var grows = [Growth]()
    @Published var updates = [VersionChange]()
    @Published var ignored = Set<String>()
    @Published var messages = [PilotMessage]()
    @Published var busy = false
    var chatTask: Task<Void, Never>?
    @Published var scenario: Desk?
    var previousDisplays: [UInt32]?
    var alerted = Set<String>()
    var quick = false
    var current: [PilotFrame] { frozen ?? frames }
    func ingest(_ point: Sample, _ tasks: [TaskStat]) {
        let start = point.date.addingTimeInterval(-600)
        frames = Array(
            (frames.filter { $0.id >= start && $0.id < point.date } + [
                PilotFrame(sample: point, leaders: Array(tasks.prefix(5)))
            ]).suffix(125))
    }
    func freeze() {
        guard !frames.isEmpty else { return }
        frozen = frames; marked = frames.last?.id
    }
    func clearBuffer() { frozen = nil; marked = nil; frames = []; quick = false }
    func clearChat() { chatTask?.cancel(); chatTask = nil; busy = false; messages = [] }
    func updateStats(_ diary: Diary, _ opts: SettingsV3) {
        grows = opts.has(.growth) ? Growth.find(diary.samples) : []
        updates = opts.has(.updates) ? VersionChange.find(diary.samples) : []
    }
    func clear() {
        clearBuffer(); clearChat(); ignored = []; grows = []; updates = []; scenario = nil; alerted = []
    }
}
@MainActor extension Hub {
    var enabledPilot: [Feature] { Feature.allCases.filter { $0.pilot && prefs.has($0) } }
    var enabledTools: [Feature] { Feature.allCases.filter { !$0.pilot && prefs.has($0) } }
    func jump(_ feature: Feature) {
        if !prefs.has(feature) { overlay = .configure; return }
        if feature.pilot { pilotTab = feature; page = .pilot } else { toolTab = feature; page = .workshop }
    }
    func appReadings(_ tasks: [TaskStat]) -> [AppReading] {
        let byPID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        var readings = [AppReading]()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier,
                let p = byPID[Int(app.processIdentifier)], seen.insert(id).inserted
            else { continue }
            let version =
                prefs.has(.updates)
                ? app.bundleURL.flatMap {
                    Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                } ?? "" : ""
            readings.append(
                AppReading(
                    bundle: id, name: app.localizedName ?? p.name, pid: app.processIdentifier, version: version,
                    memory: p.memory, cpu: p.cpu, launch: app.launchDate))
        }
        return Array(readings.sorted { $0.memory > $1.memory }.prefix(24))
    }
    func analyzePilot() {
        pilot.updateStats(log, prefs)
        for g in pilot.grows where !pilot.ignored.contains(g.id) && pilot.alerted.insert(g.id).inserted {
            note("memorychip", "Рост памяти • \(g.current.name) +\(bytes(g.delta))")
            notify("Расход памяти вырос", "Посмотрите измерения в Автопилоте.")
        }
        pilot.alerted.formIntersection(Set(pilot.grows.map(\.id)))
    }
    func detectDesk() {
        let ids = display.map(\.number).sorted()
        guard ids != pilot.previousDisplays else { return }
        let changed = pilot.previousDisplays != nil
        pilot.previousDisplays = ids
        guard prefs.has(.workspace), !testing else { return }
        pilot.scenario = ScreenMatch.best(log.desks, display)
        if changed, pilot.scenario != nil {
            notify("Подключён знакомый монитор", "В Автопилоте можно применить профиль рабочего места.")
        }
    }
    func restart(_ record: AppReading) {
        guard !testing, let app = NSRunningApplication(processIdentifier: record.pid),
            app.bundleIdentifier == record.bundle,
            app.launchDate == record.launch, app.activationPolicy == .regular, app.processIdentifier != getpid(),
            record.bundle != "com.apple.finder", let url = app.bundleURL, !url.path.hasPrefix("/System/Library/"),
            !app.isTerminated
        else { toast("Приложение уже сменилось. Обновите показатели."); return }
        guard app.terminate() else { toast("Запрос на выход отклонён."); return }
        if plus.capture { mind.begin(self, reason: "Перезапуск • " + record.name) }
        toast("Ждём завершения приложения. При запросе сохраните документы.")
        Task {
            for _ in 0..<80 {
                if app.isTerminated { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard app.isTerminated else { toast("Выход не завершён. Повторный запуск отменён."); return }
            do {
                if NSRunningApplication.runningApplications(withBundleIdentifier: record.bundle).isEmpty {
                    _ = try await NSWorkspace.shared.openApplication(
                        at: url, configuration: NSWorkspace.OpenConfiguration())
                }
                toast("Приложение запущено снова.")
                note("arrow.clockwise", "Перезапуск • " + record.name); save()
            } catch { toast("Не удалось открыть приложение повторно.") }
        }
    }
    func runProfile(_ desk: Desk) {
        let current = SavedScreen.screens()
        let single =
            desk.screens.count == 1 && current.count == 1 && current.first?.name == desk.screens.first?.name
            && current.first?.w == desk.screens.first?.w && current.first?.h == desk.screens.first?.h
        guard !testing, single || ScreenMatch.best([desk], current) != nil else {
            toast("Подключён другой набор дисплеев."); return
        }
        let urls = desk.apps.filter {
            $0 != Bundle.main.bundleIdentifier
                && NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        let state = desk.restoreScreens() + " " + desk.restoreAudio()
        Task {
            var opened = 0
            for url in urls {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                if (try? await NSWorkspace.shared.openApplication(at: url, configuration: config)) != nil {
                    opened += 1
                }
            }
            if opened > 0 { try? await Task.sleep(for: .seconds(1)) }
            let win = desk.windows.isEmpty ? "" : desk.restoreWindows()
            routes(); toast(state + " " + win + " Открыто программ \(opened).")
        }
    }
}
