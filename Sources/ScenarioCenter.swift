import SwiftUI
import AppKit
import CoreAudio
import ServiceManagement

enum WorkMode: String, CaseIterable, Identifiable, Codable {
    case work = "Работа", rest = "Отдых", show = "Презентация", travel = "Поездка"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .work: "briefcase";
        case .rest: "cup.and.saucer";
        case .show: "rectangle.on.rectangle";
        case .travel: "airplane"
        }
    }
    var info: String {
        switch self {
        case .work: "Показать фокус и начать рабочий таймер, если он свободен."
        case .rest: "Открыть таймер и начать перерыв, если таймер свободен."
        case .show: "Скрыть панели MacSense, отключить его уведомления и очистить историю буфера."
        case .travel: "Скрыть плавающий монитор, отключить частые фоновые замеры и показать экономию заряда."
        }
    }
}
enum When4: String, CaseIterable, Identifiable, Codable {
    case launch = "При запуске MacSense", wake = "После пробуждения", ac = "Подключено питание", battery =
        "Переход на батарею", monitor = "Подключён экран", usb = "Подключено USB", low = "Заряд упал до 20 %", audio =
        "Появился выбранный выход звука", download = "Изменилась папка загрузок", end = "Завершился таймер"
    var id: String { rawValue }
    static func events(old: Live, now: Live, previous: Set<UInt32>, displays: Set<UInt32>) -> [When4] {
        var result = [When4]()
        if !previous.isEmpty, !displays.subtracting(previous).isEmpty { result.append(.monitor) }
        if let before = old.battery, let current = now.battery {
            if current.ac != before.ac { result.append(current.ac ? .ac : .battery) }
            if before.percent > 20, current.percent <= 20, !current.ac { result.append(.low) }
        }
        if let before = old.usb, let current = now.usb, !missingDevices(current.map(\.name), before.map(\.name)).isEmpty
        {
            result.append(.usb)
        }
        return result
    }
}
enum Then4: String, CaseIterable, Identifiable, Codable {
    case timer = "Начать фокус", rest = "Начать перерыв", freeze = "Зафиксировать показатели", sound =
        "Выбрать звуковой выход", notify = "Напомнить", workspace = "Предложить профиль", organize =
        "Подготовить разбор загрузок"
    var id: String { rawValue }
}
struct Scenario: Codable, Identifiable {
    var id = UUID()
    let trigger: When4
    let action: Then4
    let uid: String?
    let label: String
    var enabled = true
    var title: String { trigger.rawValue + " → " + action.rawValue }
}
enum Routes4 {
    static func streams(_ id: AudioDeviceID, input: Bool) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }
    static func devices() -> [UInt32] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(SoundRoute.system, &addr, 0, nil, &size) == noErr, size >= 4 else {
            return []
        }
        var list = Array(repeating: UInt32(0), count: Int(size) / 4)
        guard AudioObjectGetPropertyData(SoundRoute.system, &addr, 0, nil, &size, &list) == noErr else { return [] }
        return list
    }
    static func outputs() -> [SoundRoute] { devices().filter { streams($0, input: false) }.compactMap(SoundRoute.info) }
}
@MainActor final class ScenarioCenter: ObservableObject {
    @Published var proposed: Desk?
    @Published var last = ""
    @Published var audio = [SoundRoute]()
    @Published var login = false
    var prior: Set<UInt32> = []
    private var known: Set<String>?
    private var debounced = [UUID: Date]()
    private var initial: Task<Void, Never>?
    private var priorOutput: String?
    func start(_ h: Hub, launch: Bool = true) {
        guard !testing else { return }
        login = SMAppService.mainApp.status == .enabled
        prior = Set(SavedScreen.screens().map(\.number))
        guard launch else { return }
        initial = Task { [weak self, weak h] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, let h else { return }
            if h.plus.has(.modes), let id = h.plus.atLogin, let desk = h.log.desks.first(where: { $0.id == id }) {
                self.suggest(desk, h)
            }
            self.fire(.launch, h)
        }
    }
    func stop() { initial?.cancel(); proposed = nil; known = nil; last = ""; priorOutput = nil; debounced = [:] }
    func toggleLogin() {
        guard !testing else { return }
        Task {
            do {
                if SMAppService.mainApp.status == .enabled {
                    try await SMAppService.mainApp.unregister()
                } else {
                    try SMAppService.mainApp.register()
                }
                last =
                    SMAppService.mainApp.status == .requiresApproval
                    ? "Подтвердите автозапуск в системных настройках." : "Настройка входа обновлена."
            } catch { last = "Не удалось изменить автозапуск. Проверьте раздел «Объекты входа» в настройках macOS." }
            login = SMAppService.mainApp.status == .enabled
        }
    }
    func pulse(_ h: Hub, _ old: Live) {
        if h.plus.has(.downloads) { h.finder.monitor(h) }
        guard h.plus.has(.rules) else { return }
        let displays = Set(h.display.map(\.number))
        let events = When4.events(old: old, now: h.live, previous: prior, displays: displays)
        prior = displays
        for event in events { fire(event, h) }
        if h.plus.ruleList.contains(where: { $0.enabled && $0.trigger == .audio }) {
            let next = Set(Routes4.outputs().map(\.uid))
            if let known { for uid in next.subtracting(known) { fire(.audio, h, uid: uid) } }
            known = next
        } else {
            known = nil
        }
    }
    func suggest(_ desk: Desk, _ h: Hub) {
        guard h.plus.has(.modes), h.prefs.has(.workspace) else { return }
        proposed = desk; h.toast("Готов профиль «\(desk.name)». Проверьте его в «Мой Mac».")
        if h.overlay == nil { h.visit(.modes) }
    }
    func fire(_ trigger: When4, _ h: Hub, uid: String? = nil) {
        guard !testing, h.plus.has(.rules) else { return }
        for rule in h.plus.ruleList where rule.enabled && rule.trigger == trigger {
            if trigger == .audio && uid != rule.uid { continue }
            guard Date().timeIntervalSince(debounced[rule.id] ?? .distantPast) > 20 else { continue }
            debounced[rule.id] = Date()
            var status = rule.title
            switch rule.action {
            case .timer, .rest:
                if h.prefs.has(.focus), !h.toolkit.focus.active {
                    h.toolkit.start(rule.action == .rest)
                } else {
                    status = "Таймер уже работает или выключен."
                }
            case .freeze:
                if h.prefs.has(.recorder), h.log.collect, !h.pilot.frames.isEmpty, h.pilot.frozen == nil {
                    h.pilot.freeze()
                } else {
                    status = "Данные недоступны или уже зафиксированы."
                }
            case .notify: h.notify("Напоминание MacSense", rule.label); status = rule.label
            case .workspace:
                if let desk = h.log.desks.first(where: { $0.id.uuidString == rule.uid }) {
                    suggest(desk, h)
                } else {
                    status = "Сохранённый профиль недоступен."
                }
            case .organize:
                if let dir = h.finder.dir, h.finder.observe {
                    h.finder.prepareOnRefresh = true
                    if !h.finder.busy { h.finder.read(dir) }
                    status = "Проверьте план в «Мой Mac» → «Загрузки»."
                } else {
                    status = "Сначала включите наблюдение за загрузками."
                }
            case .sound:
                if let uid = rule.uid, Routes4.outputs().contains(where: { $0.uid == uid }) {
                    let before = SoundRoute.current(false)?.uid
                    if SoundRoute.set(uid: uid, input: false) {
                        if before != uid { priorOutput = before }; h.routes(); status = "Выход звука • " + rule.label
                    } else {
                        status = "Смена звука не удалась."
                    }
                } else {
                    status = "Выход звука не подключён."
                }
            }
            last = status; h.toast(status)
            if h.log.collect { h.note("bolt.horizontal", "Сценарий • " + rule.title); h.save() }
        }
    }
    var canRevert: Bool { priorOutput != nil }
    func undoSound(_ h: Hub) {
        guard !testing, let priorOutput else { return }
        if SoundRoute.set(uid: priorOutput, input: false) {
            self.priorOutput = nil; h.routes(); last = "Звук восстановлен."
        } else {
            last = "Предыдущее устройство недоступно."
        }
    }
    func activate(_ mode: WorkMode?, _ h: Hub) {
        guard !testing else { return }
        h.plus.mode = mode
        if mode == .show { h.toolkit.clearClips(); h.media8.clearClips() }
        if mode == .travel { h.pilot.quick = false }
        if mode == .show || mode == .travel, h.floating { MacSenseApp.instance?.toggleMeter() }
        h.bars.restore(h); h.schedule(); h.save()
        guard let mode else { last = "Обычный режим."; return }
        let linked = h.log.desks.first(where: { $0.id == h.plus.profiles[mode.rawValue] })
        switch mode {
        case .work, .rest:
            if h.prefs.has(.focus) { if !h.toolkit.focus.active { h.toolkit.start(mode == .rest) }; h.jump(.focus) }
        case .travel: if h.prefs.has(.efficiency) { h.jump(.efficiency) }
        case .show: break
        }
        if let linked { suggest(linked, h) }
        last = "Включён режим «\(mode.rawValue)»."
    }
}
