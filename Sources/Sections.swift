import SwiftUI
enum Extra: String, CaseIterable, Identifiable {
    case optimize = "Оптимизация", heat = "Температуры и GPU", time = "Время в программах", wear = "Износ и зарядка",
        energy = "Расход по дням", latency = "Стабильность", speed = "История скорости", traffic = "Трафик", map =
        "Карта диска", apps = "Приложения", archive = "Архивы", pdf = "PDF", vault = "Сейф", share = "Передача", awake =
        "Не засыпать"
    case hardware = "Тесты Mac", controls = "Звук и меню", keyboard = "Клавиатура", media = "Медиа", updates =
        "Обновления", extras = "Разбор файлов"
    var id: String { rawValue }
    var page: Page {
        switch self {
        case .optimize: .overview
        case .heat, .time: .load
        case .wear, .energy: .energy
        case .latency, .speed, .traffic: .network
        case .map, .apps, .updates, .extras: .files
        case .hardware, .controls, .keyboard: .devices
        default: .workshop
        }
    }
    var keywords: String {
        switch self {
        case .optimize: "оптимизировать mac очистка диагностика"
        case .heat: "история нагрева температуры cpu gpu"
        case .apps: "карточка приложения удаление менеджер программ деинсталлятор"
        case .hardware: "ssd тест скорость нагрев троттлинг нагрузка дисплей битые пиксели зарядка кабель история месяц"
        case .controls: "громкость приложения микшер строка меню значки"
        case .keyboard: "раскладка клавиши сочетания горячие"
        case .media: "файлы изображения буфер обмена конвертация видео аудио редактор снимков скриншоты"
        case .updates: "обновить macsense программы магазин"
        case .extras: "куда пропало место изменения кэш xcode docker npm пустые папки забытые загрузки фото"
        case .time: "экранное время активность"
        case .archive: "распаковать zip 7z rar"
        case .pdf: "объединить разделить сжать пдф"
        case .vault: "Touch ID защищённые файлы"
        case .share: "передать файлы airdrop сеть"
        case .latency: "ping пинг потери пакетов"
        case .awake: "сон запретить сон"
        default: ""
        }
    }
}
@MainActor extension Hub {
    func openExtra(_ target: Extra) { page = target.page; extra = target }
}
struct ExtraStrip: View {
    @ObservedObject var h: Hub
    var title: String {
        switch h.page {
        case .devices: "Подключения"
        case .files: "Умная очистка";
        case .load: "Процессы";
        case .energy: "Сейчас";
        case .network: "Соединение";
        default: "Инструменты"
        }
    }
    var body: some View {
        let choices = Extra.allCases.filter { $0.page == h.page }
        if h.page != .overview, !choices.isEmpty {
            Picker("Раздел", selection: $h.extra) {
                Text(title).tag(Extra?.none)
                ForEach(choices) { item in Text(item.rawValue).tag(Optional(item)) }
            }.pickerStyle(.segmented).labelsHidden().controlSize(h.page == .workshop ? .regular : .large)
                .accessibilityIdentifier("sections.picker")
        }
    }
}
struct ExtraPage: View {
    @ObservedObject var h: Hub
    let item: Extra
    var body: some View {
        switch item {
        case .apps: ProgramView(h: h, list: h.programs)
        case .hardware: Hardware8Panel(h: h, lab: h.hardware8)
        case .controls: Controls8Panel(h: h, lab: h.controls8)
        case .media: Media8Panel(h: h, lab: h.media8)
        case .keyboard: KeyboardPanel8(h: h, keys: h.keys8)
        case .extras: FileReview8(h: h, lab: h.tidy8, store: h.cleanup)
        case .updates: UpdatesPanel8(h: h, list: h.programs, manager: h.updates8, local: h.releases8)
        case .optimize: OptimizePanel(h: h, disk: h.cleanup, programs: h.programs, coach: h.connection)
        case .map: DiskMapPage(store: h.cleanup)
        case .heat: HeatHistory(h: h)
        case .wear: ChargeHistory(h: h, tracker: h.tracker)
        case .time: UsageView(h: h, tracker: h.tracker, type: .appTime)
        case .energy: UsageView(h: h, tracker: h.tracker, type: .power)
        case .traffic: UsageView(h: h, tracker: h.tracker, type: .network)
        case .latency: LinkHealthView(h: h, service: h.latency)
        case .speed: SpeedHistory(h: h, tracker: h.tracker)
        case .archive, .share, .pdf: DocumentPanel(bench: h.bench, kind: item)
        case .awake: AwakePanel(model: h.awake)
        case .vault: SafePanel(box: h.vault)
        }
    }
}
