import AppKit
import SwiftUI

enum Symptom: String, CaseIterable, Identifiable {
    case load = "Тормозит"
    case power = "Быстро садится"
    case sleep = "После сна"
    case usb = "USB"
    case network = "Интернет"
    case space = "Диск"
    var id: String { rawValue }
    var target: Page {
        switch self {
        case .load: return .load
        case .power: return .energy
        case .sleep: return .devices
        case .usb: return .devices
        case .network: return .network
        case .space: return .files
        }
    }
}
struct Guide: View {
    @ObservedObject var h: Hub
    @Environment(\.dismiss) var dismiss
    @State var selected: Symptom = .load
    var explanation: (String, String, [String]) {
        let s = h.live
        let bat = s.battery
        switch selected {
        case .load:
            var what =
                "Процессор загружен на " + (s.cpu.map { num($0, 0) + " %" } ?? dash) + ". Тепловая нагрузка · "
                + s.thermalText.lowercased() + "."
            if let base = h.analysis.typicalCPU { what += " Медиана ваших замеров · \(num(base)) %." }
            if let p = s.tasks.first { what += " Больше всего CPU использует \(p.name) (\(num(p.cpu)) % одного ядра)." }
            return (
                "Mac стал работать медленнее", what,
                [
                    "Сравните загрузку в покое и при действии, которое вызывает задержку. Дайте графику обновиться несколько раз.",
                    s.thermal >= 2
                        ? "Дайте тяжёлой задаче завершиться. Проверьте, снизился ли тепловой уровень."
                        : "Отсортируйте процессы по памяти. В «Мониторинге системы» сравните график давления памяти до и после задержки.",
                    "Посмотрите историю новых фоновых записей и обновлений приложений. Одного совпадения по времени для вывода недостаточно.",
                ]
            )
        case .power:
            let comparison = h.analysis.periods[3]
            var what = bat.map { "Заряд · \($0.percent) %. \($0.state)." } ?? "Система не сообщает о батарее."
            if let c = comparison, let rate = c.recent.power.rate {
                what += " За последние три дня расход составил \(num(rate)) п. п./ч."
                if let before = c.previous.power.rate { what += " За три дня до этого • \(num(before)) п. п./ч." }
                if let row = c.recent.power.ranked.first {
                    what +=
                        " В \(row.count) из \(c.recent.power.falling) интервалов со снижением заряда по CPU лидировал процесс \(row.name). Его доля расхода энергии неизвестна."
                }
            } else {
                what += " Для первой оценки нужно 20 минут замеров без адаптера."
            }
            return (
                "Что влияет на заряд", what,
                [
                    "Сравните два периода работы от батареи с одинаковой яркостью экрана и похожими задачами.",
                    "В «Мониторинге системы» откройте «Энергия». Сопоставьте активные программы с лидерами по CPU.",
                    "Если заряд уходит при закрытой крышке, проверьте время пробуждений и процессы, задерживающие сон.",
                ]
            )
        case .sleep:
            let n = h.sleep?.filter { $0.kind == "DarkWake" }.count
            let desc = n.map { "За сутки фоновых выходов из сна · \($0)." } ?? "Сведения о сне пока недоступны."
            var extra = h.afterSleep ?? " Для сравнения устройств оставьте MacSense открытым до сна и после него."
            if let plan = h.recovery, plan.canApply {
                extra += " В «Устройствах» можно восстановить " + plan.summary + "."
            }
            return (
                "Что произошло после сна", desc + " " + extra,
                [
                    "Найдите последнее пробуждение в журнале. Фоновое обслуживание возможно без включения экрана.",
                    "Если перестала работать камера, откройте «Перед звонком» и проверьте изображение.",
                    "В «Устройствах» сравните несколько пробуждений с док-станцией и при прямом подключении.",
                ]
            )
        case .usb:
            let n = s.usb.map { "Система видит USB-устройств · \($0.count)." } ?? "Список USB недоступен."
            return (
                "Проверка порта и кабеля", n + " " + (h.afterSleep ?? ""),
                [
                    "Откройте «Устройства» и сохраните текущий список для сравнения. Проверьте ту же камеру или гарнитуру напрямую.",
                    "Поменяйте только кабель, оставив тот же порт и устройство. Повторите проверку USB. Не отсоединяйте док с работающими дисками.",
                    "Если изменился режим USB, повторите опыт. На него могут влиять устройство и порт, а также переходник или кабель.",
                ]
            )
        case .network:
            let report =
                h.results.isEmpty
                ? "Внешние сайты ещё не проверялись."
                : "Ответили серверы · \(h.results.filter{$0.ms != nil}.count) из 2."
            return (
                "Проверка подключения", "Маршрут · \(h.net). " + report,
                [
                    "В «Интернете» выполните проверку двух сайтов по HTTPS. Отметьте ошибки разрешения имён и время ожидания.",
                    "Сравните доступ к тем же адресам в браузере и на другом устройстве в этой сети.",
                    "Проверьте, повторяется ли проблема в другой сети. Учитывайте сетевые фильтры, прокси и VPN.",
                ]
            )
        case .space:
            let free = s.disk.map { "Свободно \(num($0.0)) из \(num($0.1)) ГБ." } ?? "Нет данных о разделе."
            return (
                "Куда уходит место",
                free + " "
                    + (h.analysis.forecast.map {
                        "При сохранении темпа место закончится примерно через \(max(1,Int($0))) дн."
                    } ?? "Устойчивого прогноза ещё нет."),
                [
                    "Откройте «Хранилище» и выберите папку загрузок для проверки. Начните с файлов размером от 500 МБ.",
                    "Покажите найденные файлы в Finder. Проверьте назначение каждого и наличие резервной копии важных данных.",
                    "Сравните доступное место через день. При монтаже проверьте, куда записываются кэш и готовые экспорты.",
                ]
            )
        }
    }
    var context: Note? {
        h.log.notes.last { n in
            guard Date().timeIntervalSince(n.date) < day else { return false }
            switch selected {
            case .load: return ["cpu", "thermometer.medium", "power", "app"].contains(n.icon)
            case .power: return ["bolt", "cpu", "app"].contains(n.icon)
            case .usb, .sleep: return ["sunrise", "cable.connector", "arrow.uturn.backward"].contains(n.icon)
            case .network: return n.icon == "network"
            case .space: return n.icon == "internaldrive"
            }
        }
    }
    var body: some View {
        let q = explanation
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Что случилось с Mac?").font(.system(size: 23, weight: .bold, design: .rounded))
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Проблема", selection: $selected) { ForEach(Symptom.allCases) { s in Text(s.rawValue).tag(s) } }
                .pickerStyle(.segmented).labelsHidden()
            VStack(alignment: .leading, spacing: 9) {
                Label(q.0, systemImage: selected.target.icon).font(.headline)
                Text(q.1).textSelection(.enabled).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(
                Color.accentMS.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
            ForEach(q.2.indices, id: \.self) { i in
                HStack(alignment: .top, spacing: 12) {
                    Text("\(i+1)").bold().foregroundStyle(Color.accentMS).frame(width: 24, height: 24).background(
                        Color.accentMS.opacity(0.11), in: Circle())
                    Text(q.2[i]).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let note = context {
                Button {
                    dismiss(); h.selectedEvent = note.id; h.page = .history
                } label: {
                    HStack {
                        Image(systemName: note.icon)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Сравнить до и после • " + stamp(note.date)).font(.caption)
                            Text(note.text).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "arrow.right")
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Color.accentMS)
            }
            Divider()
            HStack {
                Act("Обновить замеры", "arrow.clockwise") { h.check() }.disabled(h.loading)
                Spacer()
                Act("Открыть «\(selected.target.rawValue)»", "arrow.right", true) {
                    dismiss()
                    h.page = selected.target
                }
            }
        }.padding(26).frame(width: 652).tint(Color.accentMS)
    }
}
