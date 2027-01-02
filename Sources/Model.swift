import AVFoundation
import AppKit
import Network
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

enum Page: String, CaseIterable, Identifiable {
    case overview = "Обзор"
    case load = "Нагрузка"
    case energy = "Батарея и сон"
    case devices = "Устройства"
    case network = "Интернет"
    case meet = "Перед звонком"
    case desk = "Рабочее место"
    case files = "Хранилище"
    case startup = "Автозапуск"
    case privacy = "Приватность"
    case pilot = "Автопилот"
    case workshop = "Утилиты"
    case history = "История и отчёты"
    case center = "Мой Mac"
    case screen = "Дисплей"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .screen: return "display"
        case .center: return "square.stack.3d.up.fill"
        case .pilot: return "sparkles"
        case .workshop: return "square.grid.3x3"
        case .overview: return "square.grid.2x2"
        case .load: return "waveform.path.ecg"
        case .energy: return "battery.75percent"
        case .devices: return "cable.connector"
        case .network: return "network"
        case .meet: return "video"
        case .desk: return "desktopcomputer"
        case .files: return "internaldrive"
        case .startup: return "power"
        case .privacy: return "hand.raised"
        case .history: return "clock.arrow.circlepath"
        }
    }
    var subtitle: String {
        switch self {
        case .screen: return "Яркость, масштаб и характеристики экрана"
        case .center: return "Личная сводка, инструменты и сценарии"
        case .pilot: return "Изменения, диагностика и сценарии"
        case .workshop: return "Инструменты для работы на Mac"
        case .overview: return "Состояние Mac прямо сейчас"
        case .load: return "Процессор, память и тепловая нагрузка"
        case .energy: return "Заряд, питание и расход энергии по приложениям"
        case .devices: return "Подключения и проверка после сна"
        case .network: return "Сигнал, скорость и фоновые загрузки"
        case .meet: return "Локальная проверка камеры и звука"
        case .desk: return "Профили экранов, звука и окон"
        case .files: return "Проверка всего Mac и умная очистка"
        case .startup: return "Фоновые службы и элементы входа"
        case .privacy: return "Разрешения и локальные данные"
        case .history: return "Изменения и сводка за семь дней"
        }
    }
}
struct Sample: Codable, Identifiable {
    var date: Date
    var cpu: Double?
    var ram: Double?
    var free: Double?
    var battery: Int?
    var ac: Bool?
    var hot: Int
    var busiest: String?
    var usbCount: Int?
    var discontinuity: Bool?
    var apps: [AppReading]?
    var temperatures: Thermals?
    var gpu: Double?
    var watts: Double?
    var charging: Bool?
    var id: Date { date }
    init(_ s: Live) {
        date = s.sampled ?? Date()
        cpu = s.cpu
        ram = s.mem
        free = s.disk?.0
        battery = s.battery?.percent
        ac = s.battery?.ac
        hot = s.thermal
        busiest = s.tasks.first?.name
        usbCount = s.usb?.count
        temperatures = s.temperatures
        gpu = s.gpu
        watts = s.battery?.watts
        charging = s.battery?.charging
    }
}
struct Note: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var icon: String
    var text: String
}
struct Attempt: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var group: String
    var status: Int
    static let names = ["Работает", "Видно, нет сигнала", "Нет в списке", "Не проверено"]
    static func summary(_ events: [Self], _ group: String) -> String {
        let a = events.filter { $0.group == group }
        let valid = a.filter { $0.status != 3 }
        let yes = valid.filter { $0.status == 0 }.count
        let ratio =
            valid.isEmpty
            ? "Пока нет проверок" : "\(yes) из \(valid.count) успешно · \(num(100*Double(yes)/Double(valid.count),0)) %"
        return ratio + " · пропусков \(a.count-valid.count)"
    }
}
struct Diary: Codable {
    var diskHistory8: [FolderSample8]?
    var hardwareDays: [HardwareDay8]?
    var tracking: TrackBook?
    var processLists: [ProcessList]?
    var plus: PlusSettings?
    var records: [Moment]?
    var settings: SettingsV3?
    var samples = [Sample]()
    var notes = [Note]()
    var attempts = [Attempt]()
    var desks = [Desk]()
    var agents: [String]?
    var lastUSB: [String]?
    var oldApps: [String: String]?
    var lastWeekly: Date?
    var alert = false
    var collect = true
    mutating func trim(_ now: Date = Date()) {
        diskHistory8 = diskHistory8?.filter { $0.date >= now.addingTimeInterval(-35 * day) }
        hardwareDays = hardwareDays?.filter { $0.date >= now.addingTimeInterval(-35 * day) }
        if let records {
            self.records = Array(records.filter { $0.date >= now.addingTimeInterval(-28 * day) }.suffix(80))
        }
        samples = Array(samples.filter { $0.date >= now.addingTimeInterval(-28 * day) }.suffix(8200))
        let cutoff = now.addingTimeInterval(-7 * day)
        for i in samples.indices where samples[i].date < cutoff && samples[i].apps != nil { samples[i].apps = nil }
        notes = Array(notes.filter { $0.date >= now.addingTimeInterval(-28 * day) }.suffix(600))
        attempts = Array(attempts.suffix(500))
    }
    static func median(_ nums: [Double]) -> Double? {
        let a = nums.sorted()
        guard !a.isEmpty else { return nil }
        return (a[(a.count - 1) / 2] + a[a.count / 2]) / 2
    }
    var forecast: Double? {
        guard let last = samples.last, let free = last.free, free > 0 else { return nil }
        let usable = samples.filter { $0.free != nil && last.date.timeIntervalSince($0.date) < 14 * day }
        guard usable.count >= 12, let first = usable.first, last.date.timeIntervalSince(first.date) >= 2 * day else {
            return nil
        }
        let grouped = Dictionary(grouping: usable) { Calendar.current.startOfDay(for: $0.date) }
        let byDay = grouped.keys.sorted().compactMap { key -> (Double, Double)? in
            guard let v = Self.median((grouped[key] ?? []).compactMap { $0.free }) else { return nil }
            return (key.timeIntervalSince1970 / day, v)
        }
        guard byDay.count >= 3 else { return nil }
        var slopes = [Double]()
        for (i, p) in byDay.enumerated() {
            for q in byDay.dropFirst(i + 1) { slopes.append((p.1 - q.1) / (q.0 - p.0)) }
        }
        guard let rate = Self.median(slopes), rate > 0.1,
            Double(slopes.filter { $0 > 0 }.count) / Double(slopes.count) > 0.66
        else { return nil }
        return free / rate
    }
    var cpuBase: Double? {
        let a = samples.suffix(2016).compactMap { $0.cpu }
        return a.count >= 24 ? Self.median(a) : nil
    }
    func discharge(_ from: Date, _ until: Date) -> (Double, String?)? {
        let power = BatteryPeriod(samples.filter { $0.date >= from && $0.date < until })
        guard let rate = power.rate else { return nil }
        return (rate, power.ranked.first?.name)
    }
}
struct Finding: Identifiable {
    var title: String
    var advice: String
    var page: Page
    var warn: Bool
    var id: String { title }
}

@MainActor final class Hub: ObservableObject {
    @Published var prefs = SettingsV3()
    @Published var pilotTab = Feature.recorder
    @Published var toolTab = Feature.focus
    @Published var floating = false
    let pilot = PilotHistory()
    @Published var location = Section4.memory
    @Published var plus = PlusSettings()
    let mind = MemoryController()
    let studio = Studio()
    let finder = WorkFiles()
    let rules = ScenarioCenter()
    let inspection = Inspection()
    let bars = PanelGroup()
    let toolkit = UtilityKit()
    let filesLab = FileLab()
    let watch = FolderJournal()
    @Published var extra: Extra?
    @Published var page: Page = .overview { didSet { if extra != nil { extra = nil } } }
    @Published var live = Live()
    let power = AppPowerMeter()
    @Published var optimizationDate: Date?
    let vault = SafeBox()
    let bench = DocumentBench()
    let awake = NoSleep()
    @Published var appCard: CardSelection8?
    let keys8 = Keys8()
    let tidy8 = Tidy8()
    let updates8 = UpdateManager8()
    let releases8 = ReleaseMonitor8()
    let gaming = GameSession()
    let hardware8 = Hardware8()
    let controls8 = Controls8()
    let media8 = Media8()
    let programs = ProgramList()
    let tracker = UsageTracker()
    let latency = PingMonitor()
    let connection = ConnectionCoach()
    @Published var log = Diary() {
        didSet {
            if log.samples.count != oldValue.samples.count || log.samples.last?.date != oldValue.samples.last?.date {
                analysis = Insights(log)
            }
        }
    }
    private(set) var analysis = Insights(Diary())
    @Published var overlay: Overlay?
    @Published var selectedEvent: UUID?
    @Published var recovery: Recovery?
    @Published var undoRecovery: Recovery?
    @Published var recoveryMessage = ""
    var sleepDesk: Desk?
    var unresolvedWake: WakeInventory?
    var wakeTask: Task<Void, Never>?
    var skipInterval = true
    private var pendingCheck = false
    var widgetOpen = false
    var noticeReset: Task<Void, Never>?
    func toast(_ value: String) {
        noticeReset?.cancel()
        notice = value
        noticeReset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
            if self?.notice == value { self?.notice = "" }
        }
    }
    var interval: TimeInterval = 0
    var cleanup = CleanupStore()
    let screens = DisplayDesk()
    func select(_ hit: SearchHit) {
        if let more = hit.more { overlay = nil; openExtra(more); return }
        if let command = hit.command { overlay = nil; execute(command); return }
        if let section = hit.section { overlay = nil; visit(section); return }
        if let symptom = hit.symptom {
            overlay = .guide(symptom)
        } else {
            overlay = nil
            if let feature = hit.feature { jump(feature); return }
            if let kind = hit.scan, !cleanup.scanning && !cleanup.moving && cleanup.kind != kind {
                cleanup.kind = kind
            }
            selectedEvent = hit.event
            page = hit.page
        }
    }
    @Published var graph = [Sample]()
    @Published var fileMessage = ""
    @Published var loading = false
    @Published var lastCheck: Date?
    @Published var capacity: String?
    @Published var usbLoss: [String] = []
    @Published var usbReference: [Peripheral]?
    @Published var afterSleep: String?
    @Published var bluetoothRows: [Peripheral]?
    @Published var bluetoothBusy = false
    @Published var sleep: [SleepEvent]?
    @Published var overnight = [NightLog]()
    @Published var readingSleep = false
    @Published var sleepProblem = false
    @Published var blockers = [String]()
    let logins = LoginCatalog()
    @Published var auto = [AutoEntry]()
    @Published var input = SoundRoute.current(true)
    @Published var outputRoute = SoundRoute.current(false)
    @Published var display = SavedScreen.screens()
    @Published var net = "Проверяем"
    @Published var netOK: Bool?
    @Published var limited = false
    @Published var results = [PingResult]()
    @Published var netDate: Date?
    @Published var checking = false
    @Published var aiText = ""
    @Published var aiBusy = false
    @Published var notice = ""
    @Published var noticesOK = false
    @Published var permissionTick = 0
    @Published var savedAlert = ""
    let media = MediaTest()
    let machine = sysName("machdep.cpu.brand_string")
    let ram = Double(ProcessInfo.processInfo.physicalMemory) / gib
    let network = NWPathMonitor()
    var ticks: Ticks?
    var timer: Timer?
    var beforeSleep: [String]?
    var screenBefore: [String]?
    var observers = [NSObjectProtocol]()
    var lastExtra = Date.distantPast
    var lastNight = Date.distantPast
    var awakeUntil = Date.distantPast
    var previousThermal: Int?
    var lastCPUEvent: Date?
    var sustainedCPU: Double? {
        let window = graph.suffix(4)
        guard window.count == 4, let start = window.first, let end = window.last,
            end.date.timeIntervalSince(start.date) < 280
        else { return nil }
        let values = window.compactMap(\.cpu)
        guard values.count == 4 else { return nil }
        let avg = values.reduce(0, +) / 4
        if avg > 85 || analysis.typicalCPU.map({ avg > max(50, $0 + 30) }) == true { return avg }
        return nil
    }
    func recordIncident(at date: Date) {
        guard let load = sustainedCPU else { triggered.remove("cpu"); return }
        guard log.collect, triggered.insert("cpu").inserted,
            date.timeIntervalSince(lastCPUEvent ?? .distantPast) >= 900
        else { return }
        lastCPUEvent = date
        mind.capture(self, kind: "Устойчивая нагрузка", date: date)
        note("cpu", "Устойчивая нагрузка • " + num(load, 0) + " % в среднем за четыре замера")
        save()
    }
    var triggered = Set<String>()
    func stop() {
        timer?.invalidate()
        network.cancel()
        connection.cancel()
        latency.stop()
        keys8.stop(); tidy8.stop(); updates8.stop(); releases8.stop()
        hardware8.stop(); controls8.stop(); media8.stop()
        programs.cancel()
        awake.stop()
        vault.lock()
        cleanup.cancel()
        screens.shutdown()
        toolkit.stop()
        watch.stop()
        pilot.clearChat()
        stopPlus()
        wakeTask?.cancel()
        noticeReset?.cancel()
        for token in observers {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        observers.removeAll()
        media.stop()
    }
    private var hasStarted = false
    var checkingWake = false
    private var storageLocked = false
    private let saveQueue = DispatchQueue(label: "local.macsense.storage", qos: .utility)
    let storage: URL
    init() {
        let root =
            testing
            ? URL(fileURLWithPath: ProcessInfo.processInfo.environment["MS_QA"] ?? NSTemporaryDirectory())
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        storage = root.appendingPathComponent("MacSense", isDirectory: true).appendingPathComponent("journal.json")
        if FileManager.default.fileExists(atPath: storage.path) {
            do {
                log = try JSONDecoder().decode(Diary.self, from: Data(contentsOf: storage))
                log.trim()
                tracker.book = log.tracking ?? TrackBook()
                tracker.book.trim(Date())
                log.tracking = nil
                plus = log.plus ?? PlusSettings()
                if !plus.has(location) { location = Section4.allCases.first(where: { plus.has($0) }) ?? .memory }
                prefs = log.settings ?? SettingsV3()
                if !testing, log.plus == nil, log.settings != nil { page = .center }
                if !enabledPilot.contains(pilotTab) { pilotTab = enabledPilot.first ?? .recorder }
                if !enabledTools.contains(toolTab) { toolTab = enabledTools.first ?? .focus }
                pilot.updateStats(log, prefs)
                analysis = Insights(log)
            } catch {
                storageLocked = true
                fileMessage =
                    "Журнал повреждён или недоступен. Исходный файл сохранён. Новые записи временно только в памяти."
            }
        }
    }
    func save() {
        guard !storageLocked else { return }
        var copy = log
        copy.tracking = tracker.book
        copy.settings = prefs
        copy.plus = plus
        let snap = copy
        let url = storage
        saveQueue.async {
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(snap).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch {
                DispatchQueue.main.async {
                    self.fileMessage = "Не удалось сохранить журнал. Проверьте доступ и место на диске."
                }
            }
        }
    }
    func flush() { saveQueue.sync {}; watch.flush() }
    func note(_ icon: String, _ text: String) {
        guard log.collect else { return }
        log.notes.append(Note(icon: icon, text: text))
        if log.notes.count > 600 { log.notes.removeFirst() }
    }
    func reset() {
        let pref = log.alert
        let collect = log.collect
        log = Diary()
        log.collect = collect
        log.alert = pref
        storageLocked = false
        fileMessage = ""
        graph = []
        watch.clear()
        pilot.clear()
        power.clear()
        tracker.reset(); optimizationDate = nil; latency.stop(); latency.points = []; connection.speed = nil;
        connection.prior = nil
        media8.stop(); tidy8.stop(); keys8.stop(); controls8.stop()
        resetPlus()
        toolkit.clearClips()
        triggered.removeAll()
        lastCPUEvent = nil
        selectedEvent = nil
        beforeSleep = nil
        screenBefore = nil
        recovery = nil
        undoRecovery = nil
        recoveryMessage = ""
        sleepDesk = nil
        unresolvedWake = nil
        wakeTask?.cancel()
        checkingWake = false
        skipInterval = true
        afterSleep = nil
        usbLoss = []
        aiText = ""
        save()
    }
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        if !testing { releases8.start(); gaming.attach(self) }
        tidy8.snapshots = log.diskHistory8 ?? []
        cleanup.afterAudit8 = { [weak self] sample in
            guard let self else { return }
            self.tidy8.accept(sample)
            if self.log.collect {
                self.log.diskHistory8 = self.tidy8.snapshots
                self.save()
            }
        }
        connection.completed = { [weak self] value in
            guard let self, self.log.collect else { return }
            self.tracker.book.speeds.append(SpeedPoint(reading: value))
            self.tracker.book.trim(Date())
            self.save()
        }
        network.pathUpdateHandler = { [weak self] p in
            let type =
                p.usesInterfaceType(.wifi)
                ? "Wi-Fi"
                : p.usesInterfaceType(.wiredEthernet)
                    ? "Ethernet" : p.usesInterfaceType(.cellular) ? "Сотовая сеть" : "Сеть"
            let ok = p.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                let name = ok ? type : "Нет маршрута"
                if self.netOK != nil && name != self.net {
                    self.note("network", "Сеть · \(self.net) → \(name)")
                    self.results = []
                    self.netDate = nil
                    self.save()
                }
                self.net = name
                self.netOK = ok
                self.limited = p.isExpensive || p.isConstrained
            }
        }
        network.start(queue: .global(qos: .utility))
        watch.owner = self
        if !testing {
            watch.load(storage.deletingLastPathComponent().appendingPathComponent("folders-v3.json"))
            toolkit.attach(self)
            startPlus()
            screens.attach()
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(900))
                        self?.routes(); if let self { self.bars.reposition(self); self.screens.respondToDisplays() }
                    }
                })
        }
        observe(NSWorkspace.willSleepNotification) { $0.prepareSleep() }
        observe(NSWorkspace.didWakeNotification) { $0.didWake() }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.permissionTick += 1
                    self?.routes()
                    self?.syncNotices()
                }
            })
        schedule()
        syncNotices()
        check()
    }
    @Published private(set) var mainVisible = false
    private var lastProcesses = Date.distantPast
    private var lastAccessories = Date.distantPast
    private var readingMetrics = false
    static func cadence(visible: Bool, page: Page, extra: Extra?, quick: Bool, livePanel: Bool) -> TimeInterval {
        if livePanel || quick { return 5 }
        guard visible else { return 60 }
        switch page {
        case .load, .energy, .pilot: return 5
        case .devices where extra == .hardware: return 5
        case .overview, .network, .devices, .center: return 10
        default: return 30
        }
    }
    func schedule() {
        guard hasStarted else { return }
        let visible = NSApp.windows.contains {
            $0.identifier?.rawValue == "MacSense.Main" && $0.isVisible && !$0.isMiniaturized
                && $0.occlusionState.contains(.visible)
        }
        if mainVisible != visible { mainVisible = visible }
        if gaming.active && !visible && !widgetOpen && !floating {
            timer?.invalidate(); timer = nil; interval = 0
            return
        }
        let seconds: TimeInterval =
            gaming.active
            ? 30
            : Self.cadence(
                visible: visible, page: page, extra: extra, quick: pilot.quick && log.collect,
                livePanel: widgetOpen || floating
                    || (visible && (appCard != nil || (page == .workshop && extra == nil && toolTab == .traffic))))
        guard interval != seconds else { return }
        timer?.invalidate()
        interval = seconds
        let tick = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.gaming.active && !self.mainVisible && !self.widgetOpen && !self.floating { return }
                self.update(automatic: true)
                if self.mainVisible && (self.page == .energy || self.page == .pilot)
                    && Date().timeIntervalSince(self.lastBlockers) > 1800
                {
                    self.refreshBlockers()
                }
            }
        }
        tick.fireDate = Date().addingTimeInterval(seconds)
        tick.tolerance = seconds * 0.15
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
        if !testing && seconds < 60 && Date().timeIntervalSince(live.sampled ?? Date()) > min(10, seconds) { update() }
    }
    func observe(_ type: Notification.Name, _ action: @escaping @MainActor @Sendable (Hub) -> Void) {
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(forName: type, object: nil, queue: .main) {
                [weak self] _ in
                Task { @MainActor in if let self { action(self) } }
            })
    }
    func routes() {
        input = SoundRoute.current(true)
        outputRoute = SoundRoute.current(false)
        display = SavedScreen.screens()
        detectDesk()
    }
    func check() {
        if readingMetrics || loading {
            pendingCheck = true
            return
        }
        aiText = ""
        if !testing && !checkingWake { toast("Обновляем показатели…") }
        update(true)
        readSleep()
    }
    private var readingBlockers = false
    private var lastBlockers = Date.distantPast
    func refreshBlockers() {
        guard !testing, !readingSleep, !readingBlockers, Date().timeIntervalSince(lastBlockers) > 60 else { return }
        if sleepProblem || !Calendar.current.isDateInToday(lastNight) { readSleep(); return }
        readingBlockers = true; lastBlockers = Date()
        Task {
            let recent = await Task.detached(priority: .utility) { SleepEvent.blockers() }.value
            readingBlockers = false
            if !readingSleep && blockers != recent { blockers = recent }
        }
    }
    func readSleep() {
        guard !readingSleep else { return }
        readingSleep = true
        lastNight = Date(); lastBlockers = lastNight
        sleepProblem = false
        Task {
            let pair = await Task.detached(priority: .utility) { (SleepEvent.recent(), SleepEvent.blockers()) }.value
            let now = Date()
            overnight = NightLog.overnight(pair.0 ?? [], now: now)
            sleep = pair.0?.filter { $0.date >= now.addingTimeInterval(-day) }
            blockers = pair.1
            sleepProblem = sleep == nil
            readingSleep = false
        }
    }
    func update(_ full: Bool = false, automatic: Bool = false) {
        guard !readingMetrics, !loading else { return }
        readingMetrics = true
        if !automatic { loading = true }
        let now = Date()
        let historyDue = log.collect && now.timeIntervalSince(log.samples.last?.date ?? .distantPast) >= 299
        let quiet = gaming.active && automatic && page != .load && page != .energy && appCard == nil
        let sampling = prefs.has(.recorder) && log.collect && !gaming.active
        let want = full || (!quiet && (historyDue || now.timeIntervalSince(lastExtra) > 58))
        let traffic = !gaming.active && log.collect && tracker.due(now) && !testing
        let detailed =
            mainVisible && (appCard != nil || page == .load || page == .energy || page == .pilot || extra == .optimize)
        let readProcesses =
            !automatic
            || (!quiet
                && (want || traffic || detailed || (sampling && pilot.quick)
                    || ((sampling || live.battery?.ac == false) && now.timeIntervalSince(lastProcesses) >= 28)))
        let accessories =
            !automatic || want || unresolvedWake != nil || (mainVisible && page == .devices)
            || now.timeIntervalSince(lastAccessories) >= 28 || !plus.ruleList.isEmpty
        let prev = ticks
        let old = live
        Task {
            let result = await Task.detached(priority: .utility) {
                let sample = Live.grab(prev, want, previous: old, processes: readProcesses, accessories: accessories)
                let flows = traffic ? TrafficMark.measure(sample.0.tasks) : nil
                return (sample.0, sample.1, flows)
            }.value
            live = result.0
            if accessories { lastAccessories = now }
            if readProcesses || want {
                lastProcesses = now
                power.add(
                    live.tasks, date: live.sampled ?? now, battery: live.battery?.ac == false, history: log.collect)
            }
            if !gaming.active, log.collect, let date = live.sampled {
                tracker.collect(date, battery: live.battery?.ac == false, meter: power, marks: result.2)
            }
            ticks = result.1
            if want {
                lastExtra = Date()
                routes()
            }
            let names = live.usb?.map(\.name)
            if !checkingWake, let names, let inventory = unresolvedWake {
                let remaining = inventory.missing(usb: names, screens: display.map(\.name))
                if remaining != usbLoss {
                    usbLoss = remaining
                    if remaining.isEmpty {
                        unresolvedWake = nil
                        afterSleep = "Подключения восстановлены."
                        if let before = sleepDesk {
                            assessCurrent(
                                captureDesk("После подключения", windows: !before.windows.isEmpty && captureWindows))
                        }
                        note("cable.connector", "Устройства снова доступны после сна")
                        save()
                    } else {
                        afterSleep = "После сна отсутствуют: " + remaining.joined(separator: ", ")
                    }
                }
            }
            if checkingWake && full {
                let inventory = WakeInventory(usb: beforeSleep, screens: screenBefore ?? [])
                usbLoss = inventory.missing(usb: names, screens: display.map(\.name))
                unresolvedWake = usbLoss.isEmpty ? nil : inventory
                if beforeSleep == nil || names == nil {
                    afterSleep = "Недостаточно данных USB для сравнения."
                } else {
                    afterSleep =
                        usbLoss.isEmpty
                        ? "Все прежние экраны и USB-устройства снова видны."
                        : "После сна отсутствуют: " + usbLoss.joined(separator: ", ")
                }
                assessWake()
                note("sunrise", afterSleep ?? "Пробуждение")
                if !usbLoss.isEmpty {
                    notify("Проверьте подключения", "После сна не видно устройств: \(usbLoss.count).")
                }
                checkingWake = false
                beforeSleep = nil
                screenBefore = nil
                save()
            } else if let names, let prev = old.usb?.map(\.name), now > awakeUntil, names != prev {
                for n in missingDevices(prev, names) { note("cable.connector", "Отключено · " + n) }
                for n in missingDevices(names, prev) { note("cable.connector", "Подключено · " + n) }
                save()
            }
            if let t = previousThermal, t != live.thermal {
                note("thermometer.medium", "Тепловая нагрузка · " + live.thermalText)
            }
            if let was = old.battery?.ac, let bat = live.battery, was != bat.ac {
                skipInterval = true; note("bolt", bat.state)
            }
            previousThermal = live.thermal
            if let saved = log.lastUSB, old.sampled == nil, let names, names != saved {
                note("cable.connector", "Состав USB изменился со времени прошлого сеанса.")
            }
            if log.collect, let names, log.lastUSB != names { log.lastUSB = names }
            var point = Sample(live)
            if skipInterval { point.discontinuity = true }
            if sampling && readProcesses { pilot.ingest(point, live.tasks) }
            if !gaming.active && prefs.has(.traffic) {
                toolkit.sampleNetwork(
                    refreshRadio: mainVisible && page == .workshop && extra == nil && toolTab == .traffic)
            }
            if !testing { MacSenseApp.instance?.refreshStatus() }
            if graph.count >= 80 { graph = Array(graph.suffix(79)) + [point] } else { graph.append(point) }
            recordIncident(at: now)
            if !testing && !gaming.active { samplePlus(old) }
            if !gaming.active && log.collect
                && point.date.timeIntervalSince(log.samples.last?.date ?? .distantPast) >= 299
            {
                skipInterval = false
                if prefs.has(.growth) || prefs.has(.updates) { point.apps = appReadings(live.tasks) }
                log.samples.append(point)
                HardwareDay8.record(point, in: &log)
                log.trim()
                analyzePilot()
                if log.lastWeekly == nil { log.lastWeekly = now }
                if let weekly = log.lastWeekly, now.timeIntervalSince(weekly) >= 7 * day {
                    note("doc.text", "Готова сводка за последние семь дней.")
                    notify("Сводка за неделю", "Посмотрите изменения в разделе «История и отчёты».")
                    log.lastWeekly = now
                }
                save()
            }
            if !gaming.active, !full, log.collect, historyDue, tracker.healthDue {
                capacity = await Task.detached(priority: .utility) { Battery.capacity() }.value
                tracker.updateHealth(capacity, cycles: live.battery?.cycles, collect: log.collect); save()
            }
            if full {
                let out = await Task.detached(priority: .utility) { (AutoEntry.read(), Battery.capacity()) }.value
                capacity = out.1
                tracker.updateHealth(capacity, cycles: live.battery?.cycles, collect: log.collect)
                auto = out.0
                let current = auto.map(\.name)
                if let prev = log.agents {
                    for n in missingDevices(current, prev).prefix(10) { note("power", "Новая фоновая запись · " + n) }
                    for n in missingDevices(prev, current).prefix(10) { note("power", "Исчезла запись · " + n) }
                }
                if log.collect { log.agents = current }
                let versions = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.reduce(
                    into: [String: String]()
                ) { d, a in
                    if let id = a.bundleIdentifier, let url = a.bundleURL, let b = Bundle(url: url),
                        let v = b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                    {
                        d[id] = v
                    }
                }
                if log.collect {
                    var all = log.oldApps ?? [:]
                    for (id, v) in versions {
                        if let old = all[id], old != v { note("app", "Версия \(id) · \(old) → \(v)") }
                        all[id] = v
                    }
                    log.oldApps = all
                }
                save()
                lastCheck = Date()
                if notice == "Обновляем показатели…" { toast("Проверка завершена. Показатели обновлены.") }
            }
            if live.thermal >= 2 {
                if triggered.insert("heat").inserted { notify("Тепловая нагрузка", "Проверьте процессы и вентиляцию.") }
            } else {
                triggered.remove("heat")
            }
            if let free = live.disk?.0, free < 10 {
                if triggered.insert("disk").inserted {
                    notify("Свободно менее 10 ГБ", "Откройте раздел «Хранилище».")
                    note("internaldrive", "На диске осталось менее 10 ГБ")
                    save()
                }
            } else {
                triggered.remove("disk")
            }
            readingMetrics = false
            if !automatic { loading = false }
            if pendingCheck { pendingCheck = false; check() }
        }
    }
    func syncNotices() {
        guard !testing else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] s in
            let granted = s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
            Task { @MainActor in self?.noticesOK = granted }
        }
    }
    func toggleNotices(_ on: Bool) {
        if !on {
            log.alert = false
            save()
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            Task { @MainActor in
                self.log.alert = ok
                self.noticesOK = ok
                self.save()
                self.notice = ok ? "" : "Разрешите уведомления в системных настройках."
            }
        }
    }
    func notify(_ title: String, _ explanation: String) {
        guard !testing && log.alert && noticesOK && plus.mode != .show else { return }
        let n = UNMutableNotificationContent()
        n.title = title
        n.body = explanation
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil))
    }
    func scanBT() {
        bluetoothBusy = true
        Task {
            bluetoothRows = await Task.detached(priority: .utility) { bluetooth() }.value
            bluetoothBusy = false
            if bluetoothRows == nil { notice = "Не удалось прочитать список Bluetooth." }
        }
    }
    func testNet() {
        guard !checking else { return }
        checking = true
        results = []
        netDate = nil
        Task {
            async let a = PingResult.check("www.apple.com")
            async let b = PingResult.check("www.cloudflare.com")
            results = await [a, b]
            netDate = Date()
            checking = false
            note("network", "Проверка HTTPS · ответили \(results.filter{$0.ms != nil}.count) из 2")
            save()
        }
    }
    func explain() {
        guard !aiBusy else { return }
        aiBusy = true
        let cpu = live.cpu.map { num($0, 0) } ?? "unknown"
        let free = live.disk.map { num($0.0, 0) } ?? "unknown"
        let facts =
            "CPU utilization \(cpu) percent, free disk \(free) GB, thermal state \(live.thermal) (0 normal, 3 critical), devices missing after sleep \(usbLoss.count), charge \(live.battery.map{String($0.percent)} ?? "unknown") percent."
        Task {
            do { aiText = try await Assistant.interpret(facts) } catch {
                aiText = "Модель не смогла выполнить запрос. Локальные рекомендации по показателям доступны ниже."
            }
            aiBusy = false
        }
    }
    var warnings: [Finding] {
        var list = [Finding]()
        func add(_ t: String, _ desc: String, _ p: Page) {
            list.append(Finding(title: t, advice: desc, page: p, warn: true))
        }
        if !usbLoss.isEmpty {
            add(
                "Не все устройства вернулись после сна", "Проверьте питание и сравните подключение через док с прямым.",
                .devices)
        }
        if live.thermal >= 2 {
            add(
                "Высокая тепловая нагрузка",
                "Откройте список процессов. Проверьте, снизится ли нагрузка после завершения тяжёлой задачи.", .load)
        }
        if let f = live.disk?.0, f < 15 {
            add("Осталось меньше 15 ГБ", "Проверьте крупные файлы и старые архивы в папке загрузок.", .files)
        } else if let d = analysis.forecast, d < 14 {
            add(
                "Запас места сокращается",
                "При сохранении темпа осталось около \(max(1,Int(d))) дн. Проверьте папки с растущими файлами.", .files)
        }
        if netOK == false { add("Нет сетевого маршрута", "Откройте настройки сети и проверьте подключение.", .network) }
        if netOK == true, let time = netDate, Date().timeIntervalSince(time) < 600, results.count == 2,
            results.allSatisfy({ $0.ms == nil })
        {
            add(
                "Оба сайта недоступны", "Маршрут есть. Сравните с другим устройством и проверьте настройки VPN.",
                .network)
        }
        if let b = live.battery, !b.ac, b.percent < 15 {
            add("Заряд ниже 15 %", "Подключите адаптер и сохраните текущую работу.", .energy)
        }
        if let avg = sustainedCPU {
            if avg > 85 {
                add(
                    "Устойчивая нагрузка на процессор", "Посмотрите, какие процессы активны в последние четыре замера.",
                    .load)
            } else if let base = analysis.typicalCPU, avg > max(50, base + 30) {
                add(
                    "Нагрузка выше обычной",
                    "Последние замеры выше медианы на \(num(avg-base,0)) п. п. Проверьте фоновые задачи.", .load)
            }
        }
        if log.collect, let c = analysis.periods[3], let delta = c.powerChange, delta >= 20, c.recent.power.lost >= 3,
            c.previous.power.lost >= 3, Date().timeIntervalSince(c.end) < 1800
        {
            add(
                "Разряд ускорился на \(num(delta,0)) %",
                "Сравните последние три дня с предыдущими тремя. Яркость и задачи тоже влияют на расход.", .energy)
        }
        return list
    }
    var advice: [Finding] {
        var a = warnings
        if let top = live.tasks.first {
            a.append(
                .init(
                    title: "Больше всего CPU использует " + top.name,
                    advice:
                        "\(num(top.cpu)) % одного ядра. Сравните показания после завершения текущей задачи. Лидерство по CPU само по себе не означает сбой.",
                    page: .load, warn: false))
        }
        if let b = live.battery {
            let desc =
                b.charging
                ? "Mac заряжается. Часть мощности адаптера уходит на работу компьютера."
                : b.ac
                    ? "Подключён адаптер. При достаточном заряде или включённом лимите система может сделать паузу в зарядке."
                    : "Mac работает от аккумулятора. В разделе батареи можно сравнить темп разряда с предыдущими днями."
            a.append(.init(title: "Питание · " + b.state, advice: desc, page: .energy, warn: false))
        }
        if let n = sleep?.filter({ $0.kind == "DarkWake" }).count {
            a.append(
                .init(
                    title: "Фоновых пробуждений за сутки · \(n)",
                    advice:
                        "macOS может выполнять обслуживание при выключенном экране. В журнале сна указаны причины, которые записала система.",
                    page: .energy, warn: false))
        }
        return a
    }
    var week: [Sample] { log.samples.filter { $0.date > Date().addingTimeInterval(-7 * day) } }
    var weeklyLines: [String] {
        let points = week
        guard let f = points.first, let l = points.last else { return ["За последние семь дней ещё нет наблюдений."] }
        var rows = ["\(stamp(f.date)) – \(stamp(l.date)) · замеров \(points.count)"]
        if let m = Diary.median(points.compactMap { $0.cpu }) {
            rows.append("Медианная загрузка процессора · \(num(m)) %")
        }
        if let r = points.compactMap({ $0.ram }).max() { rows.append("Максимум занятой памяти · \(num(r)) ГБ") }
        if points.count > 1, let x = f.free, let y = l.free {
            rows.append("Изменение свободного места · " + (y > x ? "+" : "") + num(y - x) + " ГБ")
        }
        rows.append("Замеров с высокой тепловой нагрузкой · \(points.filter{$0.hot>=2}.count)")
        if let e = log.discharge(Date().addingTimeInterval(-7 * day), Date()) {
            rows.append("Расход без адаптера · \(num(e.0)) п. п./ч")
        }
        return rows
    }
    func export(_ wakeOnly: Bool = false) {
        let s = NSSavePanel()
        s.allowedContentTypes = [.plainText]
        s.nameFieldStringValue = wakeOnly ? "MacSense-USB.txt" : "MacSense-Report.txt"
        guard s.runModal() == .OK, let url = s.url else { return }
        do {
            try report(wakeOnly).write(to: url, atomically: true, encoding: .utf8)
            savedAlert = "Отчёт сохранён."
        } catch { savedAlert = "Не удалось сохранить отчёт. Выберите другую папку." }
    }
    func report(_ wakeOnly: Bool = false) -> String {
        var lines = ["MacSense · " + stamp(Date(), "dd.MM.yyyy HH:mm"), ""]
        if !wakeOnly {
            lines += ["Сводка за последние 7 дней"] + weeklyLines + ["", "Текущее состояние"]
            let cpu = live.cpu.map { num($0) + " %" } ?? dash
            let mem = live.mem.map { num($0) + " ГБ" } ?? dash
            lines += [
                "Процессор · \(cpu)", "Память · \(mem)", "Тепловая нагрузка · \(live.thermalText)", "Сеть · \(net)",
                "USB · \(live.usb.map{String($0.count)} ?? dash)",
            ]
            if let b = live.battery { lines.append("Заряд · \(b.percent) % · \(b.state)") }
            if let f = live.disk { lines.append("Свободно · \(num(f.0)) ГБ") }
            if let sl = sleep { lines.append("Фоновых выходов за сутки · \(sl.filter{$0.kind=="DarkWake"}.count)") }
            lines +=
                ["", "Наблюдения"]
                + (warnings.isEmpty ? ["Нет активных предупреждений."] : warnings.map { $0.title + " — " + $0.advice })
        }
        lines += [
            "", "Проверка после сна", "A · через док. B · напрямую.", "A · " + Attempt.summary(log.attempts, "A"),
            "B · " + Attempt.summary(log.attempts, "B"),
        ]
        lines += log.attempts.map { "\(stamp($0.date)) · \($0.group) · \(Attempt.names[$0.status])" }
        lines += ["", "Статистика отражает наблюдения и не устанавливает причину неисправности."]
        return lines.joined(separator: "\n")
    }
}
