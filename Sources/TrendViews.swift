import SwiftUI
import AppKit
import Charts

struct TrendDot: Identifiable {
    var date: Date
    var value: Double
    var id: Date { date }
    init(_ date: Date, _ value: Double) { self.date = date; self.value = value }
}
struct TrendPlot: View {
    let samples: [TrendDot]
    var tint: Color = .accentMS
    var unit = ""
    var gap: Double = 440
    @State private var cursor: Date?
    struct Datum: Identifiable { let dot: TrendDot; let line: Int; var id: Date { dot.date } }
    var connected: [Datum] {
        var group = 0, last = Date.distantPast
        return samples.map { d in
            if d.date.timeIntervalSince(last) > gap { group += 1 }
            last = d.date; return Datum(dot: d, line: group)
        }
    }
    var body: some View {
        if let latest = samples.last {
            let selected =
                cursor.flatMap { t in
                    samples.min { abs($0.date.timeIntervalSince(t)) < abs($1.date.timeIntervalSince(t)) }
                } ?? latest
            let low = samples.map(\.value).min() ?? 0
            let high = samples.map(\.value).max() ?? 1
            HStack {
                Text(stamp(selected.date, "dd.MM HH:mm:ss")).foregroundStyle(.secondary)
                Text(num(selected.value) + unit).bold().foregroundStyle(tint)
                Spacer()
                Text("Мин. " + num(low) + "   •   Макс. " + num(high) + unit).foregroundStyle(.secondary)
            }.font(.callout).monospacedDigit()
            if samples.count > 1 {
                Chart {
                    ForEach(connected) { item in
                        LineMark(
                            x: .value("Время", item.dot.date), y: .value("Значение", item.dot.value),
                            series: .value("Интервал", item.line)
                        )
                        .foregroundStyle(tint).lineStyle(StrokeStyle(lineWidth: 2))
                        if samples.count < 80 {
                            PointMark(x: .value("Время", item.dot.date), y: .value("Значение", item.dot.value))
                                .foregroundStyle(tint).symbolSize(13)
                        }
                    }
                    RuleMark(x: .value("Замер", selected.date)).foregroundStyle(tint.opacity(0.3))
                    PointMark(x: .value("Замер", selected.date), y: .value("Показание", selected.value))
                        .foregroundStyle(tint)
                }.chartYScale(
                    domain: max(0, low - max(1, (high - low) * 0.12))...max(1, high + max(1, (high - low) * 0.12))
                )
                .chartXSelection(value: $cursor).environment(\.locale, Locale(identifier: "ru_RU")).frame(height: 153)
            } else {
                Hint("Первый замер получен. График появится со следующей точкой.")
            }
        } else {
            Hint("За этот период пока нет измерений.")
        }
    }
}
enum HeatMetric: String, CaseIterable, Identifiable {
    case cpu = "CPU", gpu = "GPU", memory = "Зона ОЗУ", battery = "Батарея", drive = "SSD"
    var id: Self { self }
    func read(_ t: Thermals?) -> Double? {
        switch self {
        case .cpu: t?.cpu;
        case .gpu: t?.gpu;
        case .memory: t?.memory;
        case .battery: t?.battery;
        case .drive: t?.drive
        }
    }
    var color: Color {
        switch self {
        case .cpu: .accentMS;
        case .gpu: .purple;
        case .memory: .pink;
        case .battery: .healthy;
        case .drive: .orange
        }
    }
}
struct HeatHistory: View {
    @ObservedObject var h: Hub
    @State private var selected = HeatMetric.cpu
    @State private var hours = 1
    var points: [Sample] {
        let since = Date().addingTimeInterval(-Double(hours) * 3600)
        let stored = h.log.samples.filter { $0.date >= since }
        let current = h.graph.filter { $0.date >= since && $0.date > (stored.last?.date ?? .distantPast) }
        return stored + current
    }
    var body: some View {
        Paper("Температуры", "thermometer.medium") {
            Picker("Период", selection: $hours) {
                Text("Час").tag(1); Text("Сутки").tag(24); Text("Неделя").tag(168)
            }.pickerStyle(.segmented).frame(maxWidth: 355)
            HStack {
                ForEach(HeatMetric.allCases) { item in
                    Button {
                        selected = item
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(item.rawValue).font(.callout.weight(.medium))
                            Text(Thermals.label(item.read(h.live.temperatures))).font(.headline).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.65)
                        }.padding(11).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(
                            selected == item ? .white : item.color
                        )
                        .background(
                            selected == item ? item.color : item.color.opacity(0.09), in: .rect(cornerRadius: 11))
                    }.buttonStyle(.plain)
                }
            }
            TrendPlot(
                samples: points.compactMap { p in selected.read(p.temperatures).map { TrendDot(p.date, $0) } },
                tint: selected.color, unit: " °C"
            ).id(selected)
            Hint(
                h.log.collect
                    ? "Выберите датчик. В историю попадает один замер примерно в пять минут. Пропуски после сна не соединяются линией."
                    : "История выключена. Доступны последние замеры открытого сеанса.")
        }
        Paper("Загрузка GPU", "cpu") {
            TrendPlot(samples: points.compactMap { p in p.gpu.map { TrendDot(p.date, $0) } }, tint: .purple, unit: " %")
            Hint("Показания графического ускорителя macOS. При нескольких GPU показан самый загруженный из доступных.")
        }
    }
}
struct ChargeHistory: View {
    @ObservedObject var h: Hub
    @ObservedObject var tracker: UsageTracker
    @State private var hours = 24
    static func rates(_ points: [Sample]) -> [TrendDot] {
        zip(points, points.dropFirst()).compactMap { a, b in
            let span = b.date.timeIntervalSince(a.date)
            guard a.ac == true, b.ac == true, b.discontinuity != true, a.charging == true || b.charging == true,
                let x = a.battery, let y = b.battery, y >= x, (180...480).contains(span)
            else { return nil }
            return TrendDot(b.date, Double(y - x) * 3600 / span)
        }
    }
    var body: some View {
        let rows = h.log.samples.filter { Date().timeIntervalSince($0.date) < Double(hours) * 3600 }
        let health = tracker.book.health
        Paper("Состояние аккумулятора", "battery.100percent") {
            HStack {
                Status("Ёмкость • " + (h.capacity ?? dash), true)
                Status("Циклы • " + (h.live.battery?.cycles.map { String($0) } ?? dash))
                if let first = health.first, let last = health.last, first.date != last.date {
                    Text("Изменение с " + stamp(first.date, "dd.MM") + " • \(last.health-first.health) п. п.").font(
                        .callout)
                }
            }
            TrendPlot(
                samples: health.map { TrendDot($0.date, Double($0.health)) }, tint: .healthy, unit: " %", gap: 2 * day)
            Hint(
                "Максимальная ёмкость по данным macOS. Сохраняется одно показание за день, до 366 дней. Измерения начинаются с этой версии."
            )
            if health.count > 1 {
                DisclosureGroup("Показания по дням") {
                    ForEach(health.reversed()) { p in
                        RowInfo(
                            stamp(p.date, "dd.MM.yyyy"), p.cycles.map { "Циклов • \($0)" } ?? "",
                            String(p.health) + " %")
                    }
                }
            }
        }
        Paper("Как заряжался Mac", "bolt.fill") {
            Picker("Период", selection: $hours) {
                Text("Сутки").tag(24); Text("Неделя").tag(168); Text("28 дней").tag(672)
            }.pickerStyle(.segmented).frame(maxWidth: 355)
            Text("Мощность, поступающая в аккумулятор").font(.headline)
            TrendPlot(
                samples: rows.compactMap { p in
                    guard p.ac == true, p.charging == true, let w = p.watts, w >= 0 else { return nil };
                    return TrendDot(p.date, w)
                }, tint: .accentMS, unit: " Вт")
            Divider()
            Text("Скорость роста заряда").font(.headline)
            TrendPlot(samples: Self.rates(rows), tint: .healthy, unit: " п. п./ч")
            Hint(
                "Учитываются пары замеров на зарядке без сна и смены питания. Из-за округления уровня заряда отдельные интервалы могут отличаться. Мощность адаптера и заряд аккумулятора измеряются отдельно."
            )
        }
    }
}
enum UsageKind: String {
    case appTime = "Время в программах", power = "Расход по приложениям", network = "Трафик по программам"
    func metric(_ value: UsageTotals) -> Double {
        switch self {
        case .appTime: value.seconds;
        case .power: value.energy;
        case .network: value.traffic
        }
    }
    func value(_ a: Double) -> String {
        switch self {
        case .appTime: Self.duration(a);
        case .power: num(a, 2) + " мВт·ч";
        case .network: bytes(Int64(a))
        }
    }
    static func duration(_ t: Double) -> String {
        let s = Int(t); return s < 60 ? "\(s) с" : s < 3600 ? "\(s/60) мин" : "\(s/3600) ч \(s/60%60) мин"
    }
}
struct UsageView: View {
    @ObservedObject var h: Hub
    @ObservedObject var tracker: UsageTracker
    let type: UsageKind
    @State private var length = 7
    @State private var search = ""
    @State private var limit = 25
    var body: some View {
        let today = Calendar.current.startOfDay(for: Date())
        let since = Calendar.current.date(byAdding: .day, value: 1 - length, to: today) ?? today
        let stats = tracker.book.summary(since: since)
        let values = stats.values.filter { type.metric($0.value) > 0 }.sorted {
            type.metric($0.value) > type.metric($1.value)
        }
        let rows = values.filter { search.isEmpty || $0.key.localizedCaseInsensitiveContains(search) }
        Paper(type.rawValue, type == .network ? "arrow.up.arrow.down" : type == .power ? "battery.75percent" : "clock")
        {
            if type != .power {
                Toggle(
                    type == .appTime ? "Учитывать время в активном приложении" : "Собирать объёмы трафика",
                    isOn: Binding(
                        get: { type == .appTime ? tracker.book.timeEnabled : tracker.book.trafficEnabled },
                        set: { on in
                            tracker.pause()
                            if type == .appTime {
                                tracker.book.timeEnabled = on
                            } else {
                                tracker.book.trafficEnabled = on
                            }
                            h.save(); h.update()
                        })
                ).disabled(!h.log.collect)
            }
            if !h.log.collect { Hint("Сбор приостановлен. Включите историю в «Приватности».") }
            HStack {
                Picker("Период", selection: $length) {
                    Text("Сегодня").tag(1); Text("7 дней").tag(7); Text("30 дней").tag(30)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 276)
                Spacer()
                Text(type.value(values.reduce(0) { $0 + type.metric($1.value) })).font(.title2.bold()).monospacedDigit()
            }
            switch type {
            case .power:
                Hint(
                    "За период измерено " + UsageKind.duration(stats.onBattery)
                        + " на батарее. Считаем энергию процессов без подсветки и системных затрат. Данные сохраняются между запусками."
                )
            case .network:
                Hint(
                    "Отдельное наблюдение по счётчикам процессов раз в 30–60 секунд. Нужны два замера. Короткие подключения могут быть пропущены. Учитывается локальный трафик, через VPN возможен двойной учёт. Адреса и содержимое не сохраняются."
                )
            case .appTime:
                Hint(
                    "Оценка по активному окну. Засчитывается время между замерами одной программы без длительного простоя. Тексты, названия окон и нажатия не сохраняются."
                )
            }
            if values.isEmpty {
                Hint(
                    "За выбранные дни записей ещё нет. Сбор начинается после включения и работает, пока MacSense запущен."
                )
            } else {
                TextField("Найти приложение", text: $search).textFieldStyle(.roundedBorder)
                ForEach(rows.prefix(limit), id: \.key) { name, total in
                    HStack(spacing: 16) {
                        Text(name).lineLimit(1).truncationMode(.middle).frame(width: 177, alignment: .leading).help(
                            name)
                        ProgressView(value: type.metric(total) / max(0.00001, type.metric(values[0].value))).tint(
                            .accentMS)
                        Text(type.value(type.metric(total))).monospacedDigit().frame(
                            minWidth: 128, alignment: .trailing)
                    }
                    if type == .network {
                        Hint("Получено " + bytes(Int64(total.download)) + " • отправлено " + bytes(Int64(total.upload)))
                    }
                }
                if rows.count > limit { Button("Показать ещё") { limit += 25 } }
            }
            Hint("Объединяем по имени. Локальная история хранит почасовые суммы за последние 32 дня.")
        }
    }
}

struct LinkHealthView: View {
    @ObservedObject var h: Hub
    @ObservedObject var service: PingMonitor
    var body: some View {
        let points = service.points
        let replies = points.compactMap { row in row.delay.map { TrendDot(row.date, $0) } }
        let losses = points.count - replies.count
        Paper("Стабильность интернета", "waveform.path.ecg") {
            HStack {
                Picker("Точка", selection: $service.destination) {
                    Text("Cloudflare • 1.1.1.1").tag("1.1.1.1")
                    Text("Google • 8.8.8.8").tag("8.8.8.8")
                }.frame(width: 235).disabled(service.running).onChange(of: service.destination) { service.points = [] }
                Spacer()
                if service.running {
                    ProgressView().controlSize(.small); Act("Остановить", "stop") { service.stop() }
                } else {
                    Act("Начать мониторинг", "play.fill", true) { service.start(h) }
                }
            }
            Hint(
                "После запуска отправляется один ICMP-запрос примерно каждые 5 секунд до остановки или выхода. Выбранный сервер видит ваш IP. Блокировка ICMP может выглядеть как потеря пакетов."
            )
            Toggle("Предупреждать при нестабильном соединении", isOn: $service.alert)
            if service.alert {
                Hint(
                    "При 3 потерях или 4 задержках выше 200 мс в последних 12 замерах появится сообщение. Для системных уведомлений включите их в «Приватности». Интервал предупреждений — 10 минут."
                )
            }
            if !service.error.isEmpty { Hint(service.error) }
            if !points.isEmpty {
                Divider()
                HStack {
                    Status("Запросов • \(points.count)")
                    Status("Без ответа • " + num(Double(losses) * 100 / Double(points.count)) + " %", losses == 0)
                    if let median = Diary.median(replies.map(\.value)) { Status("Медиана • " + num(median) + " мс") }
                    Spacer()
                    Text(
                        PingPoint.unstable(points)
                            ? "Нестабильно" : points.count < 6 ? "Идёт оценка" : "Без частых потерь"
                    ).font(.callout.weight(.semibold))
                }
                TrendPlot(samples: replies, tint: .accentMS, unit: " мс", gap: 9)
                HStack(spacing: 2) {
                    ForEach(points) { p in
                        RoundedRectangle(cornerRadius: 2).fill(
                            p.delay == nil ? Color.red : (p.delay ?? 0) > 200 ? .orange : .healthy
                        )
                        .frame(maxWidth: 14).help(
                            stamp(p.date, "HH:mm:ss") + " • " + (p.delay.map { num($0) + " мс" } ?? "Без ответа"))
                    }
                }.frame(height: 18)
                Hint(
                    "Последние 120 запросов. Зелёный — ответ получен, оранжевый — задержка выше 200 мс, красный — нет ответа."
                )
            }
        }
    }
}
struct SpeedHistory: View {
    @ObservedObject var h: Hub
    @ObservedObject var tracker: UsageTracker
    @State private var down = true
    var body: some View {
        let rows = tracker.book.speeds
        Paper("История скорости", "speedometer") {
            HStack {
                Picker("Скорость", selection: $down) {
                    Text("Загрузка").tag(true); Text("Отдача").tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 210)
                Spacer()
                Act("К замеру скорости", "arrow.right") { h.extra = nil }
            }
            TrendPlot(
                samples: rows.map { TrendDot($0.date, down ? $0.reading.down : $0.reading.up) },
                tint: down ? .accentMS : .healthy, unit: " Мбит/с", gap: .infinity)
            Hint(
                "Сохраняются последние 150 успешных ручных измерений при включённой истории. Замер скорости расходует трафик и запускается по подтверждению."
            )
            ForEach(rows.reversed()) { p in
                RowInfo(
                    stamp(p.date, "dd.MM.yyyy HH:mm"), p.reading.rpm.map { num($0, 0) + " RPM" } ?? "",
                    "↓ " + num(p.reading.down) + "    ↑ " + num(p.reading.up) + " Мбит/с")
            }
        }
    }
}
