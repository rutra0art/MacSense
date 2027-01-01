import Foundation

/// A measured interval needs two battery readings and no gap from sleep, charging or a paused journal.
struct BatteryPeriod {
    var seconds: TimeInterval = 0
    var lost = 0
    var falling = 0
    var leaders = [String: Int]()
    var rate: Double? { seconds >= 1200 ? Double(lost) * 3600 / seconds : nil }
    var ranked: [(name: String, count: Int)] {
        leaders.map { (name: $0.key, count: $0.value) }.sorted {
            $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count
        }
    }
    init(_ points: [Sample]) {
        for (x, y) in zip(points, points.dropFirst()) {
            let time = y.date.timeIntervalSince(x.date)
            guard time > 0, time < 480, x.ac == false, y.ac == false, y.discontinuity != true,
                let a = x.battery, let b = y.battery, (0...100).contains(a), (0...a).contains(b)
            else { continue }
            lost += a - b
            seconds += time
            if a > b {
                falling += 1
                if let p = y.busiest, !p.isEmpty { leaders[p, default: 0] += 1 }
            }
        }
    }
}

struct PeriodStats {
    let count: Int
    let cpu: Double?
    let ram: Double?
    let free: Double?
    let power: BatteryPeriod
    init(_ rows: [Sample]) {
        count = rows.count
        let loads = rows.compactMap(\.cpu)
        cpu = loads.count >= 3 ? Diary.median(loads) : nil
        let mem = rows.compactMap(\.ram)
        ram = mem.count >= 3 ? Diary.median(mem) : nil
        free = rows.last?.free
        power = BatteryPeriod(rows)
    }
}
struct Comparison {
    let previous: PeriodStats
    let recent: PeriodStats
    let start: Date
    let end: Date
    let split: Date
    init(_ points: [Sample], split: Date, span: TimeInterval) {
        self.split = split
        let a = split.addingTimeInterval(-span), b = split.addingTimeInterval(span)
        start = a; end = b
        previous = PeriodStats(points.filter { $0.date >= a && $0.date < split })
        recent = PeriodStats(points.filter { $0.date >= split && $0.date < b })
    }
    var powerChange: Double? {
        guard let a = previous.power.rate, a >= 0.1, let b = recent.power.rate else { return nil }
        return (b - a) * 100 / a
    }
    var headline: String? {
        if let delta = powerChange, delta >= 20, recent.power.lost >= 3, previous.power.lost >= 3 {
            return "Батарея разряжается на \(num(delta,0)) % быстрее"
        }
        if let a = previous.cpu, let b = recent.cpu, b - a >= 15 {
            return "Загрузка процессора выросла на \(num(b-a,0)) п. п."
        }
        if let a = previous.free, let b = recent.free, a - b >= 5 {
            return "Свободного места стало на \(num(a-b)) ГБ меньше"
        }
        return nil
    }
}
/// Rebuilt at the persistence cadence, not whenever a visible view refreshes.
struct Insights {
    let typicalCPU: Double?
    let forecast: Double?
    let periods: [Int: Comparison]
    init(_ log: Diary, now: Date = Date()) {
        typicalCPU = log.cpuBase
        forecast = log.forecast
        periods = Dictionary(
            uniqueKeysWithValues: [1, 3, 7].map { n in
                let span = Double(n) * day
                return (n, Comparison(log.samples, split: now.addingTimeInterval(-span), span: span))
            })
    }
}
extension Diary {
    func activities(before date: Date, within span: TimeInterval) -> [Note] {
        notes.reversed().filter { $0.date < date && date.timeIntervalSince($0.date) <= span }
    }
}

struct SearchHit: Identifiable {
    let id: String
    let title: String
    let detail: String
    let page: Page
    let symptom: Symptom?
    var event: UUID?
    var scan: ScanKind?
    var feature: Feature?
    var section: Section4?
    var command: ShortAction?
    var more: Extra?
    static func tokens(_ text: String) -> [String] {
        let skip: Set<String> = [
            "как", "мой", "мак", "mac", "почему", "что", "где", "на", "и", "с", "после", "не", "со", "в", "из", "меня",
            "у", "мне", "сделать",
        ]
        return text.lowercased().replacingOccurrences(of: "ё", with: "е").replacingOccurrences(
            of: "wi-fi", with: "wifi"
        )
        .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { !skip.contains($0) }
    }
    static let guides: [(Symptom, String, String)] = [
        (
            .load, "Почему Mac тормозит или греется?",
            "медленно нагрев нагревается шумит горячий вентилятор фриз лагает зависает тормоза перегрев температура нагрузка память процессор cpu ram"
        ),
        (
            .power, "Почему быстро садится батарея?",
            "расход разряжается заряд аккумулятор заряжается батареи питание адаптер энергия"
        ),
        (
            .sleep, "Что изменилось после сна?",
            "просыпается сон сна пробуждение спит уснул окна монитор звук пропал экран док"
        ),
        (.usb, "Почему пропадает USB-устройство?", "кабель порт подключение камера док usb хаб ssd"),
        (
            .network, "Почему нет интернета?",
            "сеть сети wifi вайфай вай фай подключение vpn отключается соединение скорость"
        ),
        (
            .space, "Как освободить место на диске?",
            "места диск память хранилище очистка мусор копии дубликаты файлы остатки"
        ),
    ]
    static let topics: [Page: String] = [
        .overview: "главная статус сводка",
        .load: "списки процессов температура память процессы cpu ram сортировка pid завершить график греется",
        .energy: "энергия расход приложений зарядка аккумулятор сравнить пробуждения спит",
        .screen:
            "дисплей монитор экран настройки экрана разрешение свой масштаб hdr edr xdr яркость на солнце солнце свет улица полутона гамма подсветка герцы частота цвет профиль",
        .network: "улучшить соединение измерить скорость интернет wifi сеть связь",
        .devices: "bluetooth usb экран порт восстановить сон сна",
        .meet: "камера микрофон видео аудио звонок", .desk: "расположение восстановить окна звук профиль стол монитор",
        .files: "очистка очистить копии дубликаты остатки старые архивы место диск мусор папки",
        .startup: "вход запускается фоновая служба",
        .privacy: "разрешения уведомления тема оформление данные удалить доступ",
        .history: "изменилось события сравнить периоды было стало экспорт отчет журнал обновления",
    ]
    static func results(_ query: String, notes: [Note]) -> [Self] {
        let terms = tokens(query)
        var ranked = [(Int, Self)]()
        func score(_ text: String) -> Int {
            let candidates = tokens(text)
            return terms.reduce(0) { n, word in
                n
                    + (candidates.map { w -> Int in
                        if w == word { return 8 }
                        if word.count >= 2 && w.hasPrefix(word) { return 5 }
                        if word.count >= 4 && w.hasPrefix(String(word.prefix(4))) { return 3 }
                        return 0
                    }.max() ?? 0)
            }
        }
        if !terms.isEmpty {
            for item in Extra.allCases {
                let n = score(item.rawValue + " " + item.keywords)
                if n > 0 {
                    ranked.append(
                        (
                            n + 1,
                            Self(
                                id: "extra." + item.id, title: item.rawValue, detail: item.page.rawValue,
                                page: item.page, symptom: nil, more: item)
                        ))
                }
            }
        }
        for action in ShortAction.allCases {
            let rank = score(action.title + " " + action.words)
            if rank > 0 || terms.isEmpty {
                ranked.append(
                    (
                        terms.isEmpty ? 3 : rank + 2,
                        Self(
                            id: "do." + action.rawValue, title: action.title, detail: "Выполнить команду",
                            page: .center, symptom: nil, command: action)
                    ))
            }
        }
        for item in Section4.allCases {
            let rank = score(item.title + " " + item.words)
            if rank > 0 {
                ranked.append(
                    (
                        rank + 1,
                        Self(
                            id: "go." + item.rawValue, title: item.title, detail: "Мой Mac • " + item.group.rawValue,
                            page: .center, symptom: nil, section: item)
                    ))
            }
        }
        for (s, title, words) in guides {
            let n = score(title + " " + words)
            if terms.isEmpty || n > 0 {
                ranked.append(
                    (
                        n + (query.lowercased().contains("почему") ? 4 : 0),
                        Self(
                            id: "guide." + s.rawValue, title: title,
                            detail: "Диагностика", page: s.target, symptom: s)
                    ))
            }
        }
        for page in Page.allCases {
            let n = score(page.rawValue + " " + page.subtitle + " " + (topics[page] ?? ""))
            let boost = score(page.rawValue) + ([Page.files, .desk].contains(page) && n > 0 ? 1 : 0)
            if n > 0 || terms.isEmpty {
                ranked.append(
                    (
                        n + boost,
                        Self(id: page.rawValue, title: page.rawValue, detail: page.subtitle, page: page, symptom: nil)
                    ))
            }
        }
        if !terms.isEmpty {
            for feature in Feature.allCases {
                let rank = score(feature.name + " " + feature.keywords)
                if rank > 0 {
                    ranked.append(
                        (
                            rank + 1,
                            Self(
                                id: "feature." + feature.rawValue, title: feature.name,
                                detail: feature.pilot ? "Автопилот" : "Утилиты",
                                page: feature.pilot ? .pilot : .workshop, symptom: nil, feature: feature)
                        ))
                }
            }
            for (mode, keywords) in [
                (ScanKind.smart, "умная очистка проверка всего макбука ноутбука полный скан кэши мусор очистить"),
                (ScanKind.twins, "копии дубликаты совпадения одинаковые файлы"),
                (.leftovers, "остатки следы удаленные программы кэши мусор"),
                (.large, "крупные старые архивы установщики"),
            ] {
                let rank = score(keywords)
                if rank > 0 {
                    ranked.append(
                        (
                            rank + 2,
                            Self(
                                id: "scan." + mode.rawValue, title: mode.rawValue, detail: "Хранилище", page: .files,
                                symptom: nil, scan: mode)
                        ))
                }
            }
            for event in notes.reversed().filter({ e in terms.allSatisfy { e.text.localizedCaseInsensitiveContains($0) }
            }).prefix(5) {
                ranked.append(
                    (
                        1,
                        Self(
                            id: event.id.uuidString, title: event.text, detail: "История · " + stamp(event.date),
                            page: .history, symptom: nil, event: event.id)
                    ))
            }
        }
        return ranked.sorted { $0.0 > $1.0 }.map { $0.1 }
    }
}
enum Overlay: Identifiable {
    case configure
    case search
    case guide(Symptom)
    var id: String {
        switch self {
        case .search: return "search"
        case .configure: return "configure"
        case .guide(let s): return s.rawValue
        }
    }
}
@MainActor extension Hub {
    var primarySymptom: Symptom {
        if recovery?.canApply == true { return .sleep }
        switch warnings.first?.page {
        case .energy: return .power
        case .devices: return .sleep
        case .files: return .space
        case .network: return .network
        default: return .load
        }
    }
}
