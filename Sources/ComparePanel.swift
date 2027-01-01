import AppKit
import SwiftUI

struct PeriodTable: View {
    let c: Comparison
    var event = false
    func metric(_ title: String, _ before: Double?, _ after: Double?, _ suffix: String, _ unit: String? = nil)
        -> some View
    {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            Text(before.map { num($0) + suffix } ?? dash)
            Text(after.map { num($0) + suffix } ?? dash)
            if let a = before, let b = after {
                let d = b - a
                Text((abs(d) < 0.05 ? "0" : (d > 0 ? "+" : "") + num(d)) + (unit ?? suffix)).fontWeight(.medium)
            } else {
                Text(dash)
            }
        }
    }
    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 17, verticalSpacing: 10) {
            GridRow {
                Text("Показатель").gridColumnAlignment(.leading)
                Text(event ? "До события" : "Ранее")
                Text(event ? "После" : "Сейчас")
                Text("Изменение")
            }.font(.caption.bold()).foregroundStyle(.secondary)
            Divider()
            metric("Процессор", c.previous.cpu, c.recent.cpu, " %", " п. п.")
            metric("Занято памяти", c.previous.ram, c.recent.ram, " ГБ")
            metric("Свободно на диске", c.previous.free, c.recent.free, " ГБ")
            if c.previous.power.seconds > 0 || c.recent.power.seconds > 0 {
                metric("Разряд в час", c.previous.power.rate, c.recent.power.rate, " п. п.")
            }
        }.monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct TrendsPanel: View {
    let insights: Insights
    var battery = false
    @State private var days = 3
    var body: some View {
        Paper(battery ? "Темп разряда" : "Что изменилось на Mac", battery ? "battery.50percent" : "chart.xyaxis.line") {
            HStack {
                Text("Сравнить соседние периоды").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Picker("Сравнить", selection: $days) {
                    Text("24 часа").tag(1)
                    Text("3 дня").tag(3)
                    Text("7 дней").tag(7)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 228)
                    .accessibilityIdentifier("comparison.period")
            }
            if let c = insights.periods[days] {
                if battery {
                    PowerDetail(c: c)
                } else {
                    if let title = c.headline { Text(title).font(.headline) }
                    PeriodTable(c: c)
                    Hint(
                        "Медианы CPU и памяти требуют трёх замеров за период. Для диска используется последнее значение. Прочерк означает, что данных пока мало."
                    )
                }
                ListLine()
                HStack {
                    period("Ранее", c.start, c.split, c.previous)
                    Spacer()
                    period("Сейчас", c.split, c.end, c.recent)
                }
            }
        }
    }
    func period(_ title: String, _ start: Date, _ end: Date, _ stats: PeriodStats) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title + " • " + stamp(start, "dd.MM HH:mm") + " – " + stamp(end, "dd.MM HH:mm")).font(.callout)
            Text("Замеров \(stats.count) • на батарее \(Int(stats.power.seconds/60)) мин").font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
struct PowerDetail: View {
    let c: Comparison
    var body: some View {
        let a = c.previous.power, b = c.recent.power
        if let rate = b.rate {
            HStack {
                Text(num(rate) + " п. п./ч").font(.system(size: 25, weight: .semibold, design: .rounded))
                Spacer()
                if let before = a.rate {
                    Text("Ранее " + num(before) + " п. п./ч").foregroundStyle(.secondary)
                    if let d = c.powerChange, a.lost >= 3, b.lost >= 3 {
                        Status((d > 0 ? "+" : "") + num(d, 0) + " %", d <= 0)
                    }
                }
            }
            if b.falling > 0 && !b.leaders.isEmpty {
                Text("Лидеры по CPU при снижении заряда").font(.headline)
                ForEach(Array(b.ranked.prefix(5)), id: \.name) { row in
                    HStack {
                        Text(row.name).lineLimit(1).frame(width: 160, alignment: .leading)
                        ProgressView(value: Double(row.count), total: Double(b.falling))
                        Text("\(row.count) из \(b.falling)").monospacedDigit().frame(width: 93, alignment: .trailing)
                        Text("ранее \(a.leaders[row.name] ?? 0) из \(a.falling)").font(.caption).foregroundStyle(
                            .secondary)
                    }
                }
                Hint(
                    "Числа показывают, как часто процесс лидировал по загрузке CPU в конце интервала с потерей заряда. Это совпадение по времени. Измерить долю энергии отдельного приложения так нельзя."
                )
            } else {
                Hint("Нет интервалов снижения заряда с данными о процессах.")
            }
        } else {
            Label("Нужно 20 минут работы от батареи", systemImage: "clock").font(.headline)
            ProgressView(value: min(1200, b.seconds), total: 1200)
            Hint(
                "Есть \(Int(b.seconds/60)) из 20 минут. При каждом замере учитываются только интервалы без адаптера. Паузы и длительный сон исключаются."
            )
        }
        if b.rate != nil && a.rate == nil {
            Hint("Для сравнения в предыдущем периоде тоже нужно 20 минут работы от батареи.")
        }
    }
}
struct EventInspector: View {
    @ObservedObject var h: Hub
    @State private var hours = 1
    var body: some View {
        if let note = h.log.notes.first(where: { $0.id == h.selectedEvent }) {
            let span = Double(hours) * 3600
            let c = Comparison(h.log.samples, split: note.date, span: span)
            let earlier = h.log.activities(before: note.date, within: span)
            Paper("До и после события", "clock.arrow.2.circlepath") {
                HStack {
                    RowInfo(note.text, stamp(note.date), "", note.icon)
                    Button("Закрыть") { h.selectedEvent = nil }
                }
                Picker("Интервал с каждой стороны", selection: $hours) {
                    Text("1 час").tag(1)
                    Text("6 часов").tag(6)
                    Text("24 часа").tag(24)
                }.pickerStyle(.segmented).frame(width: 390)
                PeriodTable(c: c, event: true)
                Hint(
                    "Замеров до события \(c.previous.count), после \(c.recent.count). Для процессора и памяти нужны три замера с каждой стороны."
                )
                if !earlier.isEmpty {
                    ListLine()
                    Text("Что произошло перед этим").font(.headline)
                    ForEach(Array(earlier.prefix(4))) { item in
                        Button {
                            h.selectedEvent = item.id
                        } label: {
                            HStack {
                                Image(systemName: item.icon).foregroundStyle(Color.accentMS)
                                Text(item.text).lineLimit(2)
                                Spacer()
                                Text(stamp(item.date)).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                Hint("Порядок событий помогает проверить гипотезу, но сам по себе не доказывает причину.")
            }
        }
    }
}
struct QuitAppControl: View {
    let process: TaskStat
    @ObservedObject var h: Hub
    @State private var request: NSRunningApplication?
    var body: some View {
        if let app = eligible() {
            Button {
                request = app
            } label: {
                Image(systemName: "stop.circle")
            }.buttonStyle(.plain)
                .accessibilityLabel("Запросить выход из " + process.name)
                .help("Предложить приложению завершить работу")
                .alert(
                    "Запросить выход из приложения?",
                    isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
                    presenting: request
                ) { captured in
                    Button("Отмена", role: .cancel) {}
                    Button("Запросить выход") {
                        guard !testing, !captured.isTerminated, let live = eligible(), captured.isEqual(live) else {
                            h.notice = "Список процессов изменился. Обновите проверку."; return
                        }
                        h.notice =
                            captured.terminate()
                            ? "Запрос отправлен. Проверьте окно приложения на случай запроса сохранения."
                            : "Приложение отклонило запрос."
                    }
                } message: { captured in
                    Text(
                        "Приложение «" + (captured.localizedName ?? process.name)
                            + "» получит обычную команду выхода. Сохраните документы перед продолжением.")
                }
        }
    }
    func eligible() -> NSRunningApplication? {
        guard let pid = pid_t(exactly: process.id), pid > 1, pid != getpid(),
            let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
            let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier, id != "com.apple.finder",
            let path = app.bundleURL?.path, !path.hasPrefix("/System/Library/"), !app.isTerminated,
            process.ownerURL == nil || process.ownerURL?.path == path
        else { return nil }
        return app
    }
}
