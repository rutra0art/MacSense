import SwiftUI
import AppKit

struct MemorySummary: View {
    @ObservedObject var h: Hub
    @ObservedObject var watch: FolderJournal
    var duration: String? {
        guard let battery = h.live.battery, !battery.ac, let load = h.live.cpu,
            let hours = PersonalStats.hours(h.log.samples, level: battery.percent, cpu: load)
        else { return nil }
        return "\(Int(hours)) ч \(Int(hours*60)%60) мин"
    }
    var body: some View {
        let highlights = PersonalStats.highlights(h.log)
        let count = h.log.samples.count
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 9) {
                Label(h.log.collect ? "Локальная история" : "История на паузе", systemImage: "clock").font(
                    .callout.weight(.medium))
                Text(
                    !h.log.collect
                        ? "Запись приостановлена" : count < 24 ? "Изучаю обычную нагрузку" : "Ваш Mac в цифрах"
                ).font(.system(size: 24, weight: .bold))
                Text("Замеров \(count)   •   Событий \(h.log.notes.count)").font(.callout).opacity(0.9)
            }
            Spacer()
            Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 48, weight: .light)).opacity(0.8)
        }.padding(21).foregroundStyle(.white).background(
            LinearGradient(colors: h.prefs.tint.tints, startPoint: .topLeading, endPoint: .bottomTrailing),
            in: .rect(cornerRadius: 20))
        HStack(spacing: 10) {
            Metric("Обычная нагрузка", h.analysis.typicalCPU.map { num($0, 0) + " %" } ?? dash, "Медиана CPU", "cpu")
            Metric(
                "Прогноз работы", duration ?? dash,
                h.live.battery?.ac == true ? "Питание от сети" : "При похожей нагрузке", "battery.75percent")
            Metric("Зафиксировано", String(h.log.records?.count ?? 0), "Эпизоды и проверки", "waveform.path.ecg")
        }
        Paper("Что изменилось", "sparkles") {
            if let watch = watch.saved, let current = watch.points.last, let prev = watch.before(7) {
                let change = current.total - prev.total
                RowInfo(
                    watch.folder.lastPathComponent, stamp(prev.date) + " → " + stamp(current.date),
                    (change >= 0 ? "+" : "") + bytes(change), "folder")
            }
            ForEach(highlights.prefix(6)) { item in RowInfo(item.title, item.detail, "", item.icon) }
            if highlights.isEmpty {
                Hint(
                    "Пока нет устойчивых изменений в памяти приложений, расходе заряда или работе звукового выхода после подключения USB."
                )
            }
            if let recent = h.log.records?.last {
                RowInfo(recent.kind, stamp(recent.date), "", "clock.arrow.circlepath")
            }
            HStack {
                Act("Сравнить до и после", "arrow.left.arrow.right", true) { h.visit(.cases) }
                Act("Рост папок", "folder") { h.jump(.folders) }
                Act("Журнал", "clock") { h.page = .history }
            }
        }
        Hint(
            "Прогноз до разряда требует не менее 30 минут на батарее и расхода от трёх процентных пунктов при близкой загрузке CPU за неделю. Яркость, приложения и режим работы влияют на точность."
        )
    }
}
struct MomentView: View {
    @ObservedObject var h: Hub
    @ObservedObject var m: MemoryController
    func summary(_ points: [Sample]) -> String {
        let cpu = Diary.median(points.compactMap(\.cpu)).map { num($0) + " % CPU" } ?? dash
        let ram = Diary.median(points.compactMap(\.ram)).map { num($0) + " ГБ" } ?? dash
        return cpu + " • " + ram
    }
    var body: some View {
        Paper("Когда Mac замедлился", "waveform.path.ecg") {
            Toggle(
                "Сохранять эпизоды автоматически",
                isOn: Binding(
                    get: { h.plus.capture },
                    set: {
                        h.plus.capture = $0; m.configure(h); h.save()
                    })
            ).disabled(!h.log.collect)
            Hint(
                "Фиксируются устойчивая нагрузка CPU и задержки активного окна MacSense от трёх секунд. Это признаки замедления. Во время полного зависания данные могут быть недоступны."
            )
            Divider()
            Text("Помогло ли исправление?").font(.headline)
            if let until = m.planned {
                HStack {
                    Text("Сравним с замерами после изменения"); Text(until, style: .timer).monospacedDigit(); Spacer();
                    Button("Отменить") { m.cancelCheck() }
                }
            } else if h.log.collect {
                Hint(
                    "Начните проверку перед изменением, например перед закрытием тяжёлой вкладки. Через минуту появится сравнение медиан CPU и памяти."
                )
                Act("Начать проверку", "play.fill", true) { m.begin(h) }
            } else {
                Act("Возобновить историю", "hand.raised") { h.page = .privacy }
            }
        }
        Paper("Последние эпизоды", "clock") {
            let records = h.log.records ?? []
            if records.isEmpty {
                Hint("Нет сохранённых эпизодов. Здесь появятся замеры перед задержкой и результаты проверок.")
            }
            ForEach(records.reversed().prefix(12)) { record in
                DisclosureGroup {
                    if !record.after.isEmpty {
                        RowInfo("До", summary(record.points), "")
                        RowInfo("После", summary(record.after), "")
                    }
                    if record.points.count > 1 { ActivityPlot(points: record.points, key: \.cpu, maxY: 100) }
                    if let top = record.points.last?.busiest { RowInfo("Последний лидер CPU", top, "", "app") }
                    ForEach(PersonalStats.connections(record.date, notes: h.log.notes)) { n in
                        RowInfo(n.text, stamp(n.date), "", n.icon)
                    }
                } label: {
                    RowInfo(
                        record.kind, stamp(record.date), record.after.isEmpty ? summary(record.points) : "Сравнение",
                        "clock")
                }
            }
        }
    }
}
struct CrashView: View {
    @ObservedObject var h: Hub
    @ObservedObject var m: MemoryController
    var body: some View {
        Paper("Отчёты о вылетах и зависаниях", "exclamationmark.triangle") {
            Text("Выберите источник отчётов").font(.headline)
            Hint(
                "MacSense разберёт до 35 последних файлов IPS, CRASH, HANG или SPIN до 8 МБ каждый. Сводка остаётся в памяти. Содержимое отчётов в журнал не записывается."
            )
            HStack {
                Act("Отчёты macOS", "doc.text.magnifyingglass", true) { m.read(m.folder) }
                Act("Выбрать папку", "folder") { if let folder = chooseFolder4("Открыть отчёты") { m.read(folder) } }
                if m.reading {
                    ProgressView().controlSize(.small)
                } else if !m.reports.isEmpty {
                    Button("Очистить") {
                        m.reports = []; m.scanState = ""
                    }
                }
            }.disabled(m.reading || m.automatic)
            Toggle(
                "Следить за новыми отчётами macOS до выхода",
                isOn: Binding(get: { m.automatic }, set: { m.observeReports($0, h) })
            ).disabled(m.reading)
            Hint(
                "Проверка раз в 45 секунд. При включённых истории и фиксации эпизодов в журнал попадут имя приложения, время и код нового сбоя."
            )
            if !m.scanState.isEmpty { Hint(m.scanState) }
            Hint(
                "Сопоставляем время с изменениями версии за сутки и подключениями за 15 минут. Совпадения не доказывают причину."
            )
        }
        let common = CrashDigest.repeated(m.reports, notes: h.log.notes)
        if !common.isEmpty {
            Paper("Повторяющиеся совпадения", "repeat") {
                ForEach(common) { row in RowInfo(row.title, row.detail, "", row.icon) }
            }
        }
        ForEach(m.reports) { report in
            Paper(report.name, "app") {
                RowInfo(report.code, stamp(report.date), "")
                Text(report.detail).textSelection(.enabled)
                ForEach(PersonalStats.connections(report.date, notes: h.log.notes)) { n in
                    RowInfo(n.text, stamp(n.date), "", n.icon)
                }
                Button("Показать отчёт в Finder") { NSWorkspace.shared.activateFileViewerSelecting([report.file]) }
            }
        }
    }
}
@MainActor func chooseFolder4(_ prompt: String) -> URL? {
    guard !testing else { return nil }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = prompt
    return panel.runModal() == .OK ? panel.url?.standardizedFileURL.resolvingSymlinksInPath() : nil
}
