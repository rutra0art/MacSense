import AVFoundation
import AppKit
import ApplicationServices
import SwiftUI

struct BasicMetrics: View {
    @ObservedObject var h: Hub
    var body: some View {
        let v = h.live
        HStack(spacing: 11) {
            Button {
                h.page = .load
            } label: {
                Metric(
                    "Процессор", v.cpu.map { num($0, 0) + " %" } ?? dash, v.thermalText, "cpu", (v.cpu ?? 0) / 100,
                    heat: Thermals.label(v.temperatures.cpu))
            }
            Button {
                h.page = .load
            } label: {
                Metric(
                    "Память", v.mem.map { num($0) + " ГБ" } ?? dash, "из \(num(h.ram,0)) ГБ", "memorychip",
                    (v.mem ?? 0) / h.ram, heat: "Зона ОЗУ · " + Thermals.label(v.temperatures.memory))
            }
            Button {
                h.page = .energy
            } label: {
                Metric(
                    "Батарея", v.battery.map { "\($0.percent) %" } ?? dash, v.battery?.state ?? "Нет данных",
                    v.battery?.charging == true ? "battery.100percent.bolt" : "battery.75percent",
                    Double(v.battery?.percent ?? 0) / 100, heat: Thermals.label(v.temperatures.battery))
            }
            Button {
                h.page = .files
            } label: {
                Metric(
                    "Свободно", v.disk.map { num($0.0, 0) + " ГБ" } ?? dash,
                    v.disk.map { "из \(num($0.1,0)) ГБ" } ?? "Нет данных", "internaldrive",
                    v.disk.map { $0.0 / $0.1 } ?? 0, heat: "SSD · " + Thermals.label(v.temperatures.drive))
            }
        }.buttonStyle(.plain)
    }
}
struct Overview: View {
    @ObservedObject var h: Hub
    @State var aiState = Assistant.status()
    var body: some View {
        MainStatus(h: h)
        GamingBar(h: h, game: h.gaming)
        OptimizePanel(h: h, disk: h.cleanup, programs: h.programs, coach: h.connection).bar
        if h.recovery?.canApply == true || !h.recoveryMessage.isEmpty {
            Paper { RecoveryControls(h: h) }
        }
        ForEach(h.prefs.order.filter { !h.prefs.hidden.contains($0) }) { tile in
            VStack(alignment: .leading, spacing: 9) {
                switch tile {
                case .stats: BasicMetrics(h: h)
                case .charts: connectionChart
                case .advice: advice
                case .timeline: OverviewChanges(h: h)
                case .pilot: PilotBanner(h: h, p: h.pilot)
                case .shortcuts: QuickTiles(h: h)
                }
            }.frame(maxWidth: .infinity)
                .overlay(alignment: .topTrailing) { TileHandle(tile: tile).offset(x: 3, y: -8) }
                .dropDestination(for: String.self) { items, _ in _ = h.reorder(items.first ?? "", tile) }
        }
        if h.prefs.order.allSatisfy({ h.prefs.hidden.contains($0) }) {
            Act("Добавить виджеты", "plus") { h.overlay = .configure }
        }
    }
    var connectionChart: some View {
        let v = h.live
        return HStack(alignment: .top, spacing: 13) {
            DashboardChart(points: h.graph, memory: h.ram) { h.page = .load }
            Paper("Подключения", "point.3.connected.trianglepath.dotted") {
                jump(.network, h.netOK == false ? "Нет маршрута" : h.net, "Сеть")
                ListLine()
                jump(.devices, v.usb.map { "\($0.count)" } ?? dash, "USB")
                ListLine()
                jump(.meet, h.input == nil ? "Нет входа" : "Проверить", "Звонок")
                ListLine()
                jump(.screen, "\(h.display.count)", "Дисплей")
            }.frame(width: 268)
        }
    }
    @ViewBuilder var advice: some View {
        let v = h.live
        Paper {
            HStack {
                Label("Что происходит с Mac?", systemImage: "sparkles").font(.system(size: 16, weight: .semibold))
                Spacer()
                if h.aiBusy { ProgressView().controlSize(.small) }
                if Assistant.ready {
                    Act("Объяснить с ИИ", "apple.intelligence") { h.explain() }.disabled(h.aiBusy || v.sampled == nil)
                }
            }
            Hint(
                (Assistant.ready
                    ? aiState + " · только обезличенные показатели" : aiState + " · доступны пояснения по правилам")
                    + ".")
            if !h.aiText.isEmpty {
                Text(h.aiText).textSelection(.enabled).padding(12).background(
                    Color.accentMS.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
            }
            ForEach(h.advice) { row in
                ListLine()
                Button {
                    h.page = row.page
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: row.warn ? "exclamationmark.triangle.fill" : row.page.icon).font(
                            .system(size: 16)
                        ).foregroundStyle(row.warn ? Color.amberMS : Color.accentMS).frame(width: 24)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(row.title).fontWeight(.semibold)
                            Text(row.advice).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                .lineSpacing(2)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if h.advice.isEmpty {
                Hint("Пояснения появятся после проверки. Кнопка «Проверить Mac» обновляет локальные данные.")
            }
        }.onAppear { aiState = Assistant.status() }.onChange(of: h.lastCheck) { _, _ in aiState = Assistant.status() }
        Hint(
            "Автоматически обновляются локальные показатели. Для проверки сайтов, камеры, микрофона и папок откройте нужный раздел."
        )
    }
    func jump(_ p: Page, _ value: String, _ title: String) -> some View {
        Button {
            h.page = p
        } label: {
            HStack {
                Image(systemName: p.icon).frame(width: 20).foregroundStyle(Color.accentMS)
                Text(title)
                Spacer()
                Text(value).fontWeight(.medium).lineLimit(1).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
struct LoadPanel: View {
    @ObservedObject var h: Hub
    var body: some View {
        BasicMetrics(h: h)
        Paper("Процессор и тепловая нагрузка", "thermometer.medium") {
            ActivityPlot(points: h.graph, key: \.cpu, maxY: 100)
            RowInfo(
                "Тепловая нагрузка", "Общая оценка macOS", h.live.thermalText)
            if let gpu = h.live.gpu {
                HStack {
                    RowInfo("Загрузка GPU", "Сейчас", num(gpu) + " %", "square.stack.3d.up")
                    ProgressView(value: gpu, total: 100).frame(width: 180).tint(.purple)
                    Button("График") { h.openExtra(.heat) }
                }
            }
            let heat = h.live.temperatures
            if let temp = heat.gpu {
                RowInfo("Графический процессор", "Самое высокое показание GPU", Thermals.label(temp), "cpu")
            }
            Hint(
                "CPU — среднее по доступным датчикам (" + String(heat.cpuSensors) + "). Память — датчик в зоне ОЗУ"
                    + (heat.memorySensor.map { " (" + $0 + ")" } ?? "")
                    + ". Для батареи и SSD показан максимум. Если датчик не отвечает, значение не подставляется.")
            if let b = h.analysis.typicalCPU {
                RowInfo(
                    "Обычная нагрузка", "Медиана последних 2016 замеров или меньшей доступной выборки.", num(b) + " %")
            } else {
                Hint(
                    "Для сравнения с обычной нагрузкой нужны 24 замера истории. Сейчас \(h.log.samples.compactMap{$0.cpu}.count) из 24."
                )
            }
        }
        ProcessBrowser(h: h)
    }
}
struct Energy: View {
    @ObservedObject var h: Hub
    var body: some View {
        if let b = h.live.battery {
            HStack(spacing: 11) {
                Metric(
                    "Батарея", "\(b.percent) %", b.state + " · " + Thermals.label(h.live.temperatures.battery),
                    "battery.75percent")
                Metric("Адаптер", b.adapter.map { "\($0) Вт" } ?? dash, "По данным системы", "powerplug")
                Metric(
                    "На батарее", b.watts.map { num(abs($0)) + " Вт" } ?? dash,
                    (b.watts ?? 0) > 0 ? "Поступает в батарею" : "Расход батареи", "bolt")
                Metric("Ёмкость", h.capacity ?? dash, b.cycles.map { "Циклов · \($0)" } ?? "Циклы недоступны", "heart")
            }
            AppPowerPanel(h: h)
            TrendsPanel(insights: h.analysis, battery: true)
            Paper("Питание", "bolt.circle") {
                if let min = b.remaining {
                    RowInfo(
                        b.charging ? "До полного заряда" : "Оценка оставшегося времени", "Оценка macOS",
                        "\(min/60) ч \(min%60) мин")
                }
                Hint(
                    "Мощность батареи рассчитана по напряжению и току. Номинал адаптера может быть выше из-за питания других компонентов и ограничений зарядки."
                )
                Act("Смотреть процессы", "cpu") { h.page = .load }
            }
        } else {
            Paper("Батарея", "battery.0percent") { Hint("Встроенная батарея не обнаружена или её данные недоступны.") }
            AppPowerPanel(h: h)
        }
        if !h.blockers.isEmpty {
            Paper("Что мешает сну", "moon.stars") {
                Hint(h.blockers.joined(separator: ", "))
                Act("Ночной отчёт", "moon") { h.jump(.sleep) }
            }
        }
    }
}
struct Devices: View {
    @ObservedObject var h: Hub
    @State var arm = "A"
    @State var mark = 0
    @State var reset = false
    var body: some View {
        Paper("После пробуждения", "sunrise") {
            if h.recovery?.canApply == true || !h.recoveryMessage.isEmpty { RecoveryControls(h: h); ListLine() }
            Text(
                h.afterSleep
                    ?? "Оставьте MacSense открытым во время сна. Через 12 секунд после пробуждения он проверит USB, экраны и звук. Сравнение окон можно включить в «Приватности»."
            )
            Hint(
                "Присутствие в списке не гарантирует работу устройства. Проверьте изображение или звук. Уведомления можно включить в разделе «Приватность»."
            )
            HStack {
                Act("Камера и звук", "video") { h.page = .meet }
                Act("Уведомления", "bell") { h.page = .privacy }
            }
        }
        Paper("USB и носители", "cable.connector") {
            if let u = h.live.usb {
                if u.isEmpty { Hint("Сейчас система не показывает подключённых USB-устройств.") }
                ForEach(u) { p in RowInfo(p.name, p.detail, "", p.icon) }
            } else {
                Hint("Данные USB недоступны.")
            }
            ForEach(h.live.external) { p in RowInfo(p.name, p.detail, "", p.icon) }
            Hint(
                "Режим соединения указан там, где он доступен. Для сравнения кабелей подключите одно устройство к одному порту по очереди и обновите проверку. Режим USB не измеряет скорость передачи файла."
            )
            HStack {
                Act("Сохранить для сравнения", "camera.metering.center.weighted") { h.usbReference = h.live.usb }
                    .disabled(h.live.usb == nil)
                if h.usbReference != nil { Act("Убрать сравнение") { h.usbReference = nil } }
            }
            if let ref = h.usbReference, let now = h.live.usb {
                let diff = usbChanges(ref, now)
                Hint(
                    "Снимок хранится до выхода. Устройства сопоставляются по названиям. Для одинаковых моделей возможны совпадения."
                )
                if diff.isEmpty { Status("Изменений нет", true) }
                ForEach(Array(diff.enumerated()), id: \.offset) { _, line in Text(line).textSelection(.enabled) }
                Act("Обновить USB", "arrow.clockwise") { h.update(true) }.disabled(h.loading)
            }
            Act("Информация о системе", "info.circle") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/System Information.app"))
            }
        }
        Paper("Дисплеи", "display") {
            ForEach(h.display, id: \.number) { s in
                HStack {
                    RowInfo(s.name, "Масштаб интерфейса", "\(Int(s.w)) × \(Int(s.h))", "display")
                    Act("Настроить", "slider.horizontal.3") {
                        h.screens.select(s.number); h.page = .screen
                    }
                }
            }
            Button("Настройки дисплеев macOS") { DisplayDesk.systemSettings() }
        }
        Paper("Bluetooth", "antenna.radiowaves.left.and.right") {
            HStack {
                Act("Проверить Bluetooth", "antenna.radiowaves.left.and.right") { h.scanBT() }.disabled(h.bluetoothBusy)
                if h.bluetoothBusy { ProgressView().controlSize(.small) }
                Spacer()
                Act("Настройки Bluetooth") { openSettings("com.apple.BluetoothSettings") }
            }
            if let list = h.bluetoothRows {
                if list.isEmpty { Hint("Подключённых устройств в отчёте Bluetooth нет.") }
                ForEach(list) { p in RowInfo(p.name, p.detail, "", p.icon) }
            }
        }
        Paper("Сравнение подключений", "arrow.left.arrow.right") {
            Hint(
                "Сравнивайте одну камеру или гарнитуру в одинаковых условиях. Чередуйте варианты. Перед сном проверьте работу, после пробуждения подождите 12 секунд. Диски и док с носителями не отключайте."
            )
            ForEach(["A", "B"], id: \.self) { arm in
                RowInfo(arm == "A" ? "A  ·  Через док" : "B  ·  Напрямую", Attempt.summary(h.log.attempts, arm))
            }
            Picker("Подключение", selection: $arm) {
                Text("A · Через док").tag("A")
                Text("B · Напрямую").tag("B")
            }.pickerStyle(.segmented)
            HStack {
                Picker("Результат", selection: $mark) {
                    ForEach(Attempt.names.indices, id: \.self) { i in Text(Attempt.names[i]).tag(i) }
                }.frame(width: 290)
                Act("Добавить", "plus", true) {
                    h.log.attempts.append(Attempt(group: arm, status: mark))
                    h.log.trim()
                    h.save()
                    arm = arm == "A" ? "B" : "A"
                    mark = 0
                }
            }
            if !h.log.attempts.isEmpty {
                ListLine()
                ForEach(Array(h.log.attempts.suffix(5).reversed())) { a in
                    HStack {
                        Text(a.group).bold()
                        Text(Attempt.names[a.status])
                        Spacer()
                        Text(stamp(a.date)).foregroundStyle(.secondary)
                        Button {
                            h.log.attempts.removeAll { $0.id == a.id }
                            h.save()
                        } label: {
                            Image(systemName: "xmark.circle")
                        }.buttonStyle(.plain).help("Удалить запись")
                    }
                }
                HStack {
                    Act("Сохранить TXT", "square.and.arrow.up") { h.export(true) }
                    Act("Очистить сравнение", danger: true) { reset = true }
                }
            }
            Hint(
                "Ручной журнал ведётся для одного опыта, сохраняет последние 500 записей. Сравнение указывает на закономерность, но не определяет причину сбоя."
            )
        }.alert("Очистить результаты сравнения?", isPresented: $reset) {
            Button("Отмена", role: .cancel) {}
            Button("Очистить", role: .destructive) {
                h.log.attempts = []
                h.save()
            }
        }
    }
}
struct Internet: View {
    @ObservedObject var h: Hub
    var body: some View {
        HStack(spacing: 11) {
            Metric("Подключение", h.net, h.limited ? "Лимит трафика" : "По данным macOS", "network")
            Metric(
                "Доступность", h.results.isEmpty ? dash : "\(h.results.filter{$0.ms != nil}.count) из 2",
                h.netDate.map { stamp($0) } ?? "Проверка по запросу", "globe")
        }
        ConnectionPanel(h: h, coach: h.connection)
        Paper("Проверка двух сайтов", "globe.europe.africa") {
            Hint(
                "По нажатию MacSense отправит запросы HTTPS HEAD на www.apple.com и www.cloudflare.com. Сайты увидят ваш IP-адрес. Журнал, имена устройств и файлы не отправляются."
            )
            HStack {
                Act("Проверить интернет", "arrow.up.arrow.down", true) { h.testNet() }.disabled(h.checking)
                if h.checking { ProgressView().controlSize(.small) }
                Spacer()
                Act("Настройки сети") { openSettings("com.apple.Network-Settings.extension") }
            }
            ForEach(h.results) { r in
                ListLine()
                RowInfo(r.id, r.info, r.ms.map { "\($0) мс" } ?? "Нет ответа", "network")
            }
            if !h.results.isEmpty {
                let hits = h.results.compactMap { $0.ms }.count
                Hint(
                    hits == 2
                        ? "Оба сервера ответили. Время включает установку соединения и ответ HTTP. Код 4xx или 5xx означает ошибку сайта или ограничение доступа."
                        : hits == 1
                            ? "Один сервер отвечает. Проверьте проблемный сайт в браузере. Возможно, недоступен только конкретный адрес."
                            : "Ответов нет. Сравните с другим устройством в той же сети. Учтите настройки DNS, VPN и авторизацию Wi-Fi."
                )
            }
        }
        Paper("Как локализовать проблему", "checklist") {
            RowInfo(
                "01   Откройте те же сайты на телефоне",
                "Подключитесь к той же сети Wi-Fi. Убедитесь, что телефон не перешёл на мобильную сеть.")
            RowInfo(
                "02   Сравните с браузером на Mac",
                "Если браузер не открывает страницу, а проверка успешна, проверьте расширения и настройки браузера.")
            RowInfo(
                "03   Повторите в другой сети",
                "Если проблема проявляется только в одной сети, проверьте роутер и обратитесь к администратору.")
            Hint("Тест оценивает доступность двух адресов. Скорость канала и причину сбоя он не определяет.")
        }
    }
}
struct Call: View {
    @ObservedObject var h: Hub
    @ObservedObject var media: MediaTest
    var body: some View {
        Paper("Камера", "video") {
            if let capture = media.preview {
                Preview(capture: capture).frame(height: 230).clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "video.slash").font(.system(size: 29))
                    Text("Предпросмотр выключен").font(.subheadline)
                }
                .foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 102).background(
                    .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            }
            HStack {
                Act(media.preview == nil ? "Включить камеру" : "Остановить камеру", "video", true) {
                    if media.preview == nil { media.request(.video) } else { media.stopVideo() }
                }.disabled(media.starting)
                if media.starting { ProgressView().controlSize(.small) }
                Spacer()
                Act("Остановить всё", "stop.fill") { media.stop() }
            }
            if !media.error.isEmpty { Hint(media.error) }
            Hint(
                "Камера и микрофон включаются по запросу. Видео и звук не сохраняются. При переходе между разделами или закрытии окна проверка останавливается."
            )
        }
        Paper("Микрофон и динамики", "waveform") {
            RowInfo("Вход", h.input?.name ?? "Микрофон не найден", media.mic ? "Проверяется" : "Выключено", "mic")
            if media.mic {
                ProgressView(value: media.level, total: 1).progressViewStyle(.linear)
                Hint("Скажите несколько слов и проверьте движение индикатора.")
            }
            HStack {
                Act(media.mic ? "Выключить микрофон" : "Проверить микрофон", "mic") {
                    if media.mic { media.stopMic() } else { media.request(.audio) }
                }.disabled(media.starting)
                Act("Настройки звука") { openSettings("com.apple.Sound-Settings.extension") }
            }
            ListLine()
            RowInfo("Выход", h.outputRoute?.name ?? "Нет устройства", "", "speaker.wave.2")
            HStack {
                Act("Воспроизвести сигнал", "play.fill") { NSSound(named: NSSound.Name("Glass"))?.play() }
                Act("Обновить список", "arrow.clockwise") { h.routes() }
            }
        }
        Paper("Интернет", "globe") {
            HStack {
                Status(h.net, h.netOK)
                Hint("Проверьте доступность сайтов перед звонком.")
                Spacer()
                Act("Перейти к тесту") { h.page = .network }
            }
        }
    }
}
