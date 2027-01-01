import SwiftUI
import AppKit

enum Cluster4: String, CaseIterable, Identifiable {
    case mind = "Наблюдения", craft = "Файлы и текст", auto = "Сценарии", watch = "Контроль", panels = "Панели"
    var id: String { rawValue }
    var tabs: [Section4] { Section4.allCases.filter { $0.group == self } }
}
enum Section4: String, CaseIterable, Identifiable, Codable {
    case memory, cases, crashes, shelf, text, video, downloads, photos, modes, rules, safety, sensors, flows, panels
    var id: String { rawValue }
    var info: (Cluster4, String, String, String) {
        switch self {
        case .memory:
            (.mind, "Личная сводка", "chart.line.uptrend.xyaxis", "привычки прогноз заряда батареи статистика память")
        case .cases: (.mind, "Задержки и проверка", "waveform.path.ecg", "зависание зависло результат до исправления")
        case .crashes: (.mind, "Вылеты", "exclamationmark.triangle", "сбой отчеты причины ips crash")
        case .shelf: (.craft, "Полка", "tray.2", "перенести перетащить файлы")
        case .text: (.craft, "Текст и OCR", "text.viewfinder", "перевод вставка формат распознать область текст")
        case .video: (.craft, "Запись", "record.circle", "видео запись экрана сжатие")
        case .downloads: (.craft, "Загрузки", "arrow.down.circle", "скачанные загрузки сортировка порядок папка")
        case .photos: (.craft, "Фото", "photo.stack", "похожие фотографии изображения объединить")
        case .modes:
            (
                .auto, "Режимы и вход", "laptopcomputer",
                "восстановить перезагрузка рабочее место отдых путешествие презентация"
            )
        case .rules:
            (.auto, "Если → то", "point.3.connected.trianglepath.dotted", "автоматизация правило звук смена наушники")
        case .safety: (.watch, "Диски и копии", "externaldrive", "time machine резервная копия smart здоровье ssd")
        case .sensors: (.watch, "Доступы", "hand.raised", "камера микрофон мониторинг разрешения приложений")
        case .flows: (.watch, "Трафик программ", "arrow.up.arrow.down", "монитор сеть приложения интернет активность")
        case .panels:
            (.panels, "Панели и Spotlight", "rectangle.3.group", "док dock вырез виджеты рабочий стол spotlight")
        }
    }
    var group: Cluster4 { info.0 }
    var title: String { info.1 }
    var icon: String { info.2 }
    var words: String { info.3 }
}
enum ShortAction: String, CaseIterable, Identifiable, Codable {
    case refresh, pin, timer, overlay, shelf, ocr, sort, report
    var id: String { rawValue }
    var details: (String, String, String) {
        switch self {
        case .refresh: ("Проверить Mac", "arrow.clockwise", "обновить показатели")
        case .pin: ("Зафиксировать сбой", "pin", "запомнить зависание")
        case .timer: ("Запустить фокус", "timer", "таймер работать")
        case .overlay: ("Переключить мини-монитор", "macwindow", "плавающая панель")
        case .shelf: ("Открыть полку", "tray.2", "полка")
        case .ocr: ("Открыть распознавание текста", "text.viewfinder", "ocr")
        case .sort: ("Разобрать загрузки", "arrow.down.circle", "файлы")
        case .report: ("Открыть сводку", "chart.bar", "сводка")
        }
    }
    var words: String { details.2 }
    var title: String { details.0 }
    var icon: String { details.1 }
}
struct PlusSettings: Codable {
    var capture = true
    var disabled = Set<Section4>()
    func has(_ item: Section4) -> Bool { !disabled.contains(item) }
    var ruleList = [Scenario]()
    var mode: WorkMode?
    var profiles = [String: UUID]()
    var atLogin: UUID?
    var dock: [ShortAction] = [.refresh, .pin, .timer, .shelf, .ocr]
    var spotlight = false
    var panels = Set<PanelKind>()
}
@MainActor extension Hub {
    func visit(_ item: Section4) {
        guard plus.has(item) else { overlay = .configure; return }
        location = item; page = .center
    }
    func configureSections(_ hidden: Set<Section4>) {
        let prior = plus.disabled
        plus.disabled = hidden
        if !plus.has(location) { location = Section4.allCases.first(where: { plus.has($0) }) ?? .memory }
        if !plus.has(.cases) { mind.cancelCheck() }
        if !plus.has(.downloads) { finder.observe = false; finder.prepareOnRefresh = false }
        if !plus.has(.crashes) { mind.observeReports(false, self) }
        if !plus.has(.sensors) { inspection.observe(false) }
        if !plus.has(.modes) { plus.mode = nil; rules.proposed = nil }
        if !testing && prior != hidden { mind.configure(self); bars.restore(self) }
        save()
    }
    func execute(_ action: ShortAction) {
        switch action {
        case .refresh: check(); toast("Обновляем показатели…")
        case .pin:
            guard prefs.has(.recorder), log.collect else {
                page = .privacy; toast("Включите историю и модуль «Последние 10 минут»."); return
            }
            pilot.freeze(); jump(.recorder)
        case .timer:
            jump(.focus)
            if prefs.has(.focus), !toolkit.focus.active, !testing { toolkit.start(false) }
        case .overlay: if !testing { MacSenseApp.instance?.toggleMeter() }
        case .shelf: visit(.shelf)
        case .ocr: visit(.text)
        case .sort: visit(.downloads)
        case .report: visit(.memory)
        }
    }
    func startPlus() {
        mind.configure(self)
        rules.start(self)
        bars.restore(self)
    }
    func samplePlus(_ old: Live) {
        rules.pulse(self, old)
        mind.pulse(self)
    }
    func stopPlus() {
        mind.stop(); studio.stop(); inspection.stop(); bars.hideAll(); rules.stop()
    }
    func resetPlus() {
        plus.ruleList = []; plus.atLogin = nil; plus.profiles = [:]; plus.mode = nil
        rules.stop(); mind.clear(); studio.clearText(); finder.clear(); inspection.stop()
        if !testing { mind.configure(self); rules.start(self, launch: false); bars.restore(self) }
    }
}
struct Center4: View {
    @ObservedObject var h: Hub
    var body: some View {
        let visible = Section4.allCases.filter { h.plus.has($0) }
        let here = visible.first(where: { $0 == h.location }) ?? visible.first ?? .memory
        let group = here.group
        let tabs = visible.filter { $0.group == group }
        if visible.isEmpty {
            Paper("Модули скрыты", "square.stack.3d.up") {
                Act("Выбрать модули", "slider.horizontal.3") { h.overlay = .configure }
            }
        } else {
            Picker(
                "Раздел",
                selection: Binding(
                    get: { group }, set: { if let top = $0.tabs.first(where: { h.plus.has($0) }) { h.location = top } })
            ) {
                ForEach(Cluster4.allCases.filter { group in visible.contains { $0.group == group } }) { section in
                    Text(section.rawValue).tag(section)
                }
            }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("center.sections")
            if tabs.count > 1 {
                HStack(spacing: 7) {
                    ForEach(tabs) { tab in
                        let active = here == tab
                        Button {
                            h.location = tab
                        } label: {
                            Label(tab.title, systemImage: tab.icon).font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1).minimumScaleFactor(0.86).frame(maxWidth: .infinity).padding(.vertical, 10)
                                .foregroundStyle(active ? Color.white : Color.primary)
                                .background(active ? h.prefs.tint.solid : Color.surface, in: .rect(cornerRadius: 11))
                        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : []).accessibilityIdentifier(
                            "center." + tab.id)
                    }
                }
            }
            Group {
                switch here {
                case .memory: MemorySummary(h: h, watch: h.watch)
                case .cases: MomentView(h: h, m: h.mind)
                case .crashes: CrashView(h: h, m: h.mind)
                case .shelf: ShelfView(h: h, f: h.finder)
                case .text: WordsView(h: h, s: h.studio)
                case .video: MovieView(s: h.studio)
                case .downloads: DownloadsView(f: h.finder)
                case .photos: PhotosView(f: h.finder)
                case .modes: ModesView(h: h, r: h.rules)
                case .rules: ScenarioView(h: h, r: h.rules)
                case .safety: DriveView(i: h.inspection)
                case .sensors: AccessView(h: h, i: h.inspection)
                case .flows: FlowView(i: h.inspection)
                case .panels: PanelOptions(h: h)
                }
            }.id(here)
        }
    }
}
