import AVFoundation
import AppKit
import ApplicationServices
import SwiftUI

struct Workplace: View {
    @ObservedObject var h: Hub
    @State private var name = "Мой стол"
    @State private var withWindows = false
    @State private var status = ""
    @State private var confirm: Desk?
    @State private var kind = ""
    var body: some View {
        if h.recovery?.canApply == true || !h.recoveryMessage.isEmpty { Paper { RecoveryControls(h: h) } }
        Paper("Сохранить текущий профиль", "desktopcomputer") {
            ForEach(h.display, id: \.number) { s in
                RowInfo(s.name, "Позиция · \(Int(s.x)), \(Int(s.y))", "\(Int(s.w)) × \(Int(s.h))", "display")
            }
            Act("Настроить дисплей", "display") { h.page = .screen }
            RowInfo("Выход звука", h.outputRoute?.name ?? dash, "", "speaker.wave.2")
            RowInfo("Вход звука", h.input?.name ?? dash, "", "mic")
            ListLine()
            TextField("Название профиля", text: $name).textFieldStyle(.roundedBorder)
            Toggle("Сохранить позиции обычных окон видимых приложений", isOn: $withWindows)
            if withWindows && !AXIsProcessTrusted() {
                Hint(
                    "Чтобы управлять окнами, разрешите MacSense универсальный доступ. Профили экранов и звука доступны отдельно."
                )
                Act("Открыть универсальный доступ", "arrow.up.forward") {
                    openSettings("com.apple.preference.security?Privacy_Accessibility")
                }
            }
            HStack {
                Act("Сохранить профиль", "plus", true) {
                    let item = Desk.capture(
                        String(name.prefix(60)), h.live.usb?.map(\.name) ?? [], withWindows: withWindows)
                    h.log.desks.insert(item, at: 0)
                    h.note("desktopcomputer", "Сохранён профиль рабочего места.")
                    h.save()
                    status = "Профиль сохранён. Окон: \(item.windows.count)."
                    name = "Стол \(h.log.desks.count+1)"
                }.disabled(
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || (withWindows && !AXIsProcessTrusted()))
                Act("Обновить", "arrow.clockwise") { h.routes() }
            }
            Hint(
                "Профиль сохраняет положения дисплеев, выбранные устройства звука, список USB и идентификаторы открытых приложений. Заголовки окон и содержимое документов не записываются."
            )
        }
        if !status.isEmpty { Paper { Text(status).foregroundStyle(Color.accentMS) } }
        ForEach(h.log.desks) { item in
            Paper(item.name, "rectangle.3.group") {
                Hint(
                    stamp(item.date)
                        + " · Экранов: \(item.screens.count) · Окон: \(item.windows.count) · USB: \(item.usb.count)")
                let absent = missingDevices(item.usb, h.live.usb?.map(\.name) ?? [])
                if !absent.isEmpty { Hint("Нет в текущем списке USB · " + absent.joined(separator: ", ")) }
                let need = item.apps.filter { id in
                    !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == id })
                }
                if !need.isEmpty { Hint("Закрыты · " + need.joined(separator: ", ")) }
                HStack {
                    Act("Звук", "speaker.wave.2") {
                        kind = "Звук"
                        confirm = item
                    }.disabled(item.outUID == nil && item.inUID == nil)
                    Act("Экраны", "display") {
                        kind = "Экраны"
                        confirm = item
                    }.disabled(item.screens.count < 2)
                    Act("Окна", "macwindow") {
                        kind = "Окна"
                        confirm = item
                    }.disabled(item.windows.isEmpty)
                    Spacer()
                    Act("Удалить", "trash", danger: true) {
                        kind = "Удаление"
                        confirm = item
                    }
                }
            }
        }
        Hint(
            "Окна сопоставляются по приложению и порядку в нём. Если порядок изменился, позиции могут отличаться. Рабочие столы Spaces и полноэкранные окна пропускаются. Положение экранов меняется только для текущего сеанса и того же набора дисплеев."
        )
        .alert(
            "Профиль рабочего места", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
            presenting: confirm
        ) { item in
            Button("Отмена", role: .cancel) {}
            Button(kind == "Удаление" ? "Удалить" : "Применить", role: kind == "Удаление" ? .destructive : nil) {
                switch kind {
                case "Звук": status = item.restoreAudio()
                case "Экраны": status = item.restoreScreens()
                case "Окна": status = item.restoreWindows()
                default:
                    h.log.desks.removeAll { $0.id == item.id }
                    h.save()
                    status = "Профиль удалён."
                }
                h.routes()
            }
        } message: { item in
            Text(
                kind == "Удаление"
                    ? "Удалить профиль «\(item.name)»?"
                    : "Применить раздел «\(kind)» из профиля «\(item.name)»? Текущие параметры этого раздела изменятся."
            )
        }
    }
}
struct Storage: View {
    @ObservedObject var h: Hub
    var body: some View {
        if let (free, total) = h.live.disk {
            HStack(spacing: 11) {
                Metric(
                    "Свободно", num(free) + " ГБ", "из \(num(total)) ГБ", "internaldrive", free / total,
                    heat: "SSD · " + Thermals.label(h.live.temperatures.drive))
                Metric("Занято", num(total - free) + " ГБ", "Раздел с домашней папкой", "chart.pie", 1 - free / total)
            }
        }
        CleanupPanel(store: h.cleanup) { h.update() }
        Paper("Когда закончится место", "chart.line.uptrend.xyaxis") {
            if let d = h.analysis.forecast {
                Text(d > 365 ? "Больше года при текущем темпе" : "Ориентировочно дней до заполнения · \(max(1,Int(d)))")
                    .font(.title3.bold())
            } else {
                Hint(
                    "Для прогноза нужны минимум 12 замеров за три календарных дня, 48 часов наблюдений и устойчивое сокращение свободного места более чем на 100 МБ в сутки."
                )
            }
            if h.log.samples.count > 1 {
                ActivityPlot(points: Array(h.log.samples.suffix(2016)), key: \.free, maxY: max(h.live.disk?.1 ?? 1, 1))
            }
            Hint(
                "Расчёт использует медианный темп изменения по дням за последние две недели. Очистка кэша и снимки APFS могут изменить прогноз."
            )
        }

    }
}
struct Startup: View {
    @ObservedObject var h: Hub
    @State var search = ""
    var body: some View {
        Paper("Что запускается вместе с Mac", "power") {
            Hint(
                "Здесь собраны объекты входа, фоновые программы и службы. Включать и отключать их можно в системных настройках."
            )
            HStack {
                Act("Открыть объекты входа", "arrow.up.forward.app", true) {
                    openSettings("com.apple.LoginItems-Settings.extension")
                }
                Act("Проверить изменения", "arrow.clockwise") {
                    h.check(); h.logins.refresh(true)
                }.disabled(h.loading)
            }
        }
        LoginApplications(h: h, catalog: h.logins, agents: h.auto, search: $search)
        Paper("Конфигурации · \(h.auto.count)", "list.bullet.rectangle") {
            let rows = h.auto.filter {
                search.isEmpty || ($0.name + $0.type + $0.condition).localizedCaseInsensitiveContains(search)
            }
            if rows.isEmpty { Hint("Подходящие записи не найдены.") }
            LazyVStack(spacing: 14) {
                ForEach(rows) { item in
                    HStack {
                        AppBadge8(h: h, url: item.application, size: 27, fallback: "gearshape")
                        RowInfo(item.name, item.type, item.condition).help(item.url.path)
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([item.url])
                        } label: {
                            Image(systemName: "folder")
                        }.buttonStyle(.plain).help("Показать в Finder")
                    }
                    ListLine()
                }
            }
        }
    }
}
struct Privacy: View {
    @ObservedObject var h: Hub
    @State var reset = false
    @AppStorage("appearance") var appearance = "system"
    @AppStorage("wakeWindows") var wakeWindows = false
    func status(_ type: AVMediaType) -> String {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return "Разрешено"
        case .denied: return "Запрещено"
        case .restricted: return "Ограничено"
        default: return "Нет запроса"
        }
    }
    func permission(_ title: String, _ s: String, _ usage: String, _ key: String) -> some View {
        HStack {
            RowInfo(title, usage, s)
            Act("Настройки") { openSettings("com.apple.preference.security?Privacy_" + key) }
        }
    }
    var body: some View {
        let _ = h.permissionTick
        Act("Модули и оформление", "slider.horizontal.3", true) { h.overlay = .configure }
        Paper("Оформление", "circle.lefthalf.filled") {
            Picker("Тема", selection: $appearance) {
                Text("Как в системе").tag("system")
                Text("Светлая").tag("light")
                Text("Тёмная").tag("dark")
            }.pickerStyle(.segmented).frame(maxWidth: 455)
        }
        Paper("Разрешения MacSense", "hand.raised") {
            permission("Камера", status(.video), "Только для предпросмотра в разделе звонка.", "Camera")
            ListLine()
            permission("Микрофон", status(.audio), "Только для индикатора громкости.", "Microphone")
            ListLine()
            permission(
                "Универсальный доступ", AXIsProcessTrusted() ? "Разрешено" : "Нет доступа",
                "Для окон и прямой вставки текста.", "Accessibility")
            Hint(
                "Для проверки разрешений других программ откройте нужную категорию macOS. База разрешений системы не читается."
            )
        }
        Paper("Наблюдения", "bell") {
            Toggle(
                "Уведомления о состоянии Mac, сети и готовых сводках",
                isOn: Binding(get: { h.log.alert && h.noticesOK }, set: { h.toggleNotices($0) }))
            Toggle("Сравнивать позиции окон до и после сна", isOn: $wakeWindows)
                .onChange(of: wakeWindows) { if !wakeWindows { h.forgetWindowSnapshot() } }
            Hint(
                "Требуется универсальный доступ. Временный снимок хранится в памяти до следующего сна или выхода. Восстановление требует подтверждения."
            )
            Toggle(
                "Хранить историю и рассчитывать персональные показатели",
                isOn: Binding(
                    get: { h.log.collect },
                    set: { on in
                        h.skipInterval = true
                        h.log.collect = on
                        h.tidy8.snapshots = on ? (h.log.diskHistory8 ?? []) : []
                        h.mind.configure(h)
                        if !on {
                            h.tracker.pause(); h.power.clear(); h.pilot.clearBuffer(); h.schedule(); h.watch.stop()
                        } else {
                            h.watch.resume()
                        }
                        h.save()
                    }))
            Hint(
                "После закрытия окна приложение остаётся в строке меню. В открытом окне замеры выполняются раз в 5–30 секунд в зависимости от раздела, в фоне обычно раз в минуту. Выход из MacSense останавливает наблюдение."
            )
        }
        Paper("Данные на этом Mac", "lock.shield") {
            Hint(
                "До 35 дней сохраняются суточные показатели и пути крупнейших папок за две общие проверки. До 32 дней хранятся почасовые суммы расхода энергии с именами приложений. Время в программах и трафик записываются только при отдельном включении. Хранятся до 150 замеров скорости и 366 дневных значений ёмкости. Очистка истории не удаляет файлы сейфа."
            )
            Hint(
                "При включённых модулях анализа сохраняются нагрузка и версии до 24 приложений за семь дней. История размеров выбранной папки содержит относительные пути и хранится до 32 дней. До 80 эпизодов нагрузки хранятся до 28 дней. Списки процессов сохраняются в журнале. Чат и буфер обмена хранятся только в памяти."
            )
            Hint(
                "Журнал хранится в Application Support/MacSense. До 28 дней сохраняются замеры с интервалом 5 минут, ведущие процессы, события и изменения версий запущенных программ. Профили, идентификаторы аудиоустройств, список USB, версии и ручные проверки сохраняются до очистки. При паузе прежние данные сохраняются."
            )
            Hint(
                "Проверка двух сайтов и замер скорости через серверы Apple запускаются по запросу. Анализ Wi-Fi и трафика выполняется локально. Объяснения ИИ используют локальную модель Apple, если она доступна. Файлы, фото, звук и содержимое окон не передаются. Экспорт TXT не включает имена приложений, файлов или устройств."
            )
            HStack {
                Act("Разрешения macOS", "gearshape") { openSettings("com.apple.settings.PrivacySecurity.extension") }
                Act("Очистить журнал и профили", "trash", danger: true) { reset = true }
            }
        }.alert("Удалить данные MacSense?", isPresented: $reset) {
            Button("Отмена", role: .cancel) {}
            Button("Очистить", role: .destructive) {
                if !h.media8.busy && h.media8.confirmReplace() {
                    h.reset()
                } else {
                    h.toast("Данные оставлены без изменений.")
                }
            }
        } message: {
            Text(
                "Удалятся замеры, события, профили, правила, снимки размеров папки и результаты сравнения. Полка, текст, буфер и история загрузок будут очищены. Отчёты, которые вы сохранили отдельно, останутся."
            )
        }
    }
}
struct History: View {
    @ObservedObject var h: Hub
    @State var search = ""
    var body: some View {
        EventInspector(h: h)
        TrendsPanel(insights: h.analysis)
        Paper("Последние 7 дней", "calendar") {
            ForEach(h.weeklyLines, id: \.self) { s in Text(s).font(.system(size: 13.6)).monospacedDigit() }
            HStack {
                Act("Сохранить сводку TXT", "square.and.arrow.up", true) { h.export() }
                Spacer()
                Status(h.log.collect ? "История включена" : "История на паузе", h.log.collect)
                Act("Настройки") { h.page = .privacy }
            }
            Hint(
                "Сводка пересчитывается по доступным замерам. В отчёт также входят текущие предупреждения и журнал ручных проверок USB. Результаты касаются только времени работы приложения."
            )
        }
        Paper("Что изменилось", "clock.arrow.circlepath") {
            Hint(
                "Здесь появятся изменения USB, питания, тепловой нагрузки и сети. При полной проверке сравниваются также записи автозапуска и версии запущенных программ. Совпадение событий по времени не устанавливает причину."
            )
            TextField("Фильтр событий", text: $search).textFieldStyle(.roundedBorder)
            let notes = h.log.notes.reversed().filter {
                search.isEmpty || $0.text.localizedCaseInsensitiveContains(search)
            }
            if notes.isEmpty { Hint("Подходящих событий пока нет.") }
            LazyVStack(spacing: 11) {
                ForEach(notes) { n in
                    Button {
                        h.selectedEvent = n.id
                    } label: {
                        HStack(spacing: 11) {
                            Image(systemName: n.icon).frame(width: 24).foregroundStyle(Color.accentMS)
                            Text(n.text).lineLimit(2)
                            Spacer()
                            Text(stamp(n.date)).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Сравнить показатели до и после")
                    ListLine()
                }
            }
        }
    }
}
