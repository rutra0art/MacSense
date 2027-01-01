import SwiftUI

struct HardwareDay8: Codable {
    struct Average: Codable {
        var sum = 0.0
        var count = 0
        var value: Double? { count > 0 ? sum / Double(count) : nil }
        mutating func add(_ x: Double?) {
            guard let x, x.isFinite else { return }
            sum += x
            count += 1
        }
    }

    var date: Date
    var count = 0
    var cpu = Average()
    var gpu = Average()
    var ram = Average()
    var temperature = Average()
    var draw = Average()
    var free: Double?

    mutating func add(_ point: Sample) {
        count += 1
        cpu.add(point.cpu)
        gpu.add(point.gpu)
        ram.add(point.ram)
        temperature.add(point.temperatures?.cpu)
        if point.ac == false, let watts = point.watts, watts < 0 { draw.add(-watts) }
        if let n = point.free, n.isFinite { free = n }
    }

    static func summaries(_ points: [Sample], calendar: Calendar = .current) -> [Self] {
        var days = [Date: Self]()
        for point in points {
            let key = calendar.startOfDay(for: point.date)
            days[key, default: Self(date: key)].add(point)
        }
        return days.values.sorted { $0.date < $1.date }
    }

    static func record(_ point: Sample, in log: inout Diary) {
        guard log.collect else { return }
        // On migration the caller already appended the current reading to the raw history.
        if log.hardwareDays == nil {
            log.hardwareDays = summaries(log.samples.filter { $0.date < point.date })
        }
        let date = Calendar.current.startOfDay(for: point.date)
        if let index = log.hardwareDays?.lastIndex(where: { $0.date == date }) {
            log.hardwareDays?[index].add(point)
        } else {
            var today = Self(date: date)
            today.add(point)
            log.hardwareDays?.append(today)
        }
    }
}

struct MonthlyHardware8: View {
    @ObservedObject var h: Hub
    @State private var selected: Date?
    @State private var line = 0
    var body: some View {
        let calendar = Calendar.current
        let date = calendar.startOfDay(for: Date())
        let target = calendar.date(byAdding: .month, value: -1, to: date) ?? date
        let summaries = h.log.hardwareDays ?? HardwareDay8.summaries(h.log.samples)
        let previous = summaries.filter { $0.date < date }
        let old = previous.first { $0.date == selected } ?? previous.first { $0.date == target } ?? previous.first
        let today = summaries.first { $0.date == date }
        let health = h.tracker.book.health
        let before = health.last { calendar.isDate($0.date, inSameDayAs: old?.date ?? target) }
        let after = health.last { calendar.isDate($0.date, inSameDayAs: date) }
        Paper("Что изменилось за месяц", "calendar") {
            if !h.log.collect { Hint("История выключена. Новые замеры не сохраняются.") }
            if let old {
                HStack {
                    Picker("Сравнить с", selection: Binding(get: { old.date }, set: { selected = $0 })) {
                        ForEach(previous.reversed(), id: \.date) { item in
                            Text(stamp(item.date, "d MMMM") + (item.date == target ? " • месяц назад" : ""))
                                .tag(item.date)
                        }
                    }.frame(maxWidth: 250)
                    Spacer()
                    Status("Замеров за день  •  \(old.count) и \(today?.count ?? 0)")
                }
                if old.date != target && selected == nil {
                    Hint("За \(stamp(target, "d MMMM")) данных нет. Выбран самый ранний день из доступных.")
                }
            } else {
                Hint("Пока нет замеров за прошлые дни. Сравнение станет доступно со следующего дня наблюдений.")
            }
            Grid(alignment: .trailing, horizontalSpacing: 20, verticalSpacing: 10) {
                GridRow {
                    Text("Показатель").gridColumnAlignment(.leading)
                    Text(stamp(old?.date ?? target, "dd.MM"))
                    Text("Сегодня")
                    Text("Изменение")
                }.font(.caption.bold()).foregroundStyle(.secondary)
                Divider()
                row("Загрузка CPU", old?.cpu.value, today?.cpu.value, " %", delta: " п. п.")
                row("Загрузка GPU", old?.gpu.value, today?.gpu.value, " %", delta: " п. п.")
                row("Температура CPU", old?.temperature.value, today?.temperature.value, " °C")
                row("Занято памяти", old?.ram.value, today?.ram.value, " ГБ")
                row("Свободно на диске", old?.free, today?.free, " ГБ")
                row("Расход от батареи", old?.draw.value, today?.draw.value, " Вт")
                row(
                    "Ёмкость батареи", before.map { Double($0.health) }, after.map { Double($0.health) }, " %",
                    delta: " п. п.", precision: 0)
                row("Циклы зарядки", before?.cycles.map(Double.init), after?.cycles.map(Double.init), "", precision: 0)
            }.monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
            Hint(
                "Средние по замерам за день. Для диска, ёмкости и циклов берётся последнее значение. Прочерк означает отсутствие данных. Результат зависит от времени работы и открытых приложений."
            )
        }
        if summaries.count >= 2 {
            Paper("Динамика по дням", "chart.xyaxis.line") {
                Picker("График", selection: $line) {
                    Text("CPU").tag(0)
                    Text("GPU").tag(1)
                    Text("Нагрев CPU").tag(2)
                    Text("Память").tag(3)
                    Text("Свободно").tag(4)
                    Text("Расход").tag(5)
                }.pickerStyle(.segmented).labelsHidden()
                let dots = summaries.compactMap { item -> TrendDot? in
                    let options: [Double?] = [
                        item.cpu.value, item.gpu.value, item.temperature.value, item.ram.value, item.free,
                        item.draw.value,
                    ]
                    return options[line].map { TrendDot(item.date, $0) }
                }
                if dots.isEmpty {
                    Hint("Нет замеров для этого показателя.")
                } else {
                    TrendPlot(samples: dots, unit: [" %", " %", " °C", " ГБ", " ГБ", " Вт"][line], gap: 1.5 * day)
                }
                Hint(
                    "MacSense хранит суточные сводки за 35 дней. Можно выбрать точку на графике и посмотреть значение.")
            }
        }
    }

    private func row(
        _ title: String, _ a: Double?, _ b: Double?, _ unit: String, delta: String? = nil, precision: Int = 1
    ) -> some View {
        GridRow {
            Text(title).gridColumnAlignment(.leading).foregroundStyle(.secondary)
            Text(a.map { num($0, precision) + unit } ?? dash)
            Text(b.map { num($0, precision) + unit } ?? dash)
            if let a, let b {
                let d = abs(b - a) < 0.05 ? 0 : b - a
                Text((d > 0 ? "+" : "") + num(d, precision) + (delta ?? unit)).fontWeight(.medium)
            } else {
                Text(dash)
            }
        }
    }
}
