import SwiftUI
import AppKit
import Charts
import QuickLook
import ApplicationServices

struct Workshop: View {
    @ObservedObject var h: Hub
    var body: some View {
        ModuleChooser(h: h, features: h.enabledTools, selected: h.toolTab)
        if h.enabledTools.contains(h.toolTab) {
            switch h.toolTab {
            case .focus: ClockPanel(h: h, kit: h.toolkit)
            case .windows: WindowPanel(tiler: h.toolkit.tiles)
            case .traffic: TrafficPanel(kit: h.toolkit)
            case .clipboard:
                Act("Файлы и изображения", "photo.on.rectangle") {
                    h.media8.section = .clipboard; h.openExtra(.media)
                }
                ClipboardPanel(kit: h.toolkit)
            case .disks: DiskPanel(h: h, kit: h.toolkit)
            case .folders: FolderTrends(watch: h.watch)
            case .convert: ConversionPanel(lab: h.filesLab)
            case .rename: RenamePanel(lab: h.filesLab)
            case .shots: ShotsPanel(h: h, lab: h.filesLab)
            default: EmptyView()
            }
        }
    }
}
struct ClockPanel: View {
    @ObservedObject var h: Hub
    @ObservedObject var kit: UtilityKit
    var body: some View {
        Paper("Фокус и перерывы", "timer") {
            HStack(spacing: 31) {
                TimelineView(.periodic(from: Date(), by: 1)) { context in
                    let timer = kit.focus
                    let seconds = timer.active ? timer.remaining(context.date) : Double(kit.workMinutes * 60)
                    ZStack {
                        Circle().stroke(h.prefs.tint.solid.opacity(0.10), lineWidth: 12)
                        Circle().trim(from: 0, to: timer.active ? min(1, seconds / max(timer.duration, 1)) : 1)
                            .stroke(h.prefs.tint.solid.gradient, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 5) {
                            Text(
                                !timer.active
                                    ? "Готов к старту"
                                    : timer.paused != nil ? "Пауза" : timer.rest ? "Перерыв" : "Работа"
                            ).foregroundStyle(.secondary)
                            Text(timer.active ? timer.clock(context.date) : String(format: "%02d:00", kit.workMinutes))
                                .font(.system(size: 36, weight: .semibold, design: .rounded)).monospacedDigit()
                        }
                    }.frame(width: 178, height: 178)
                }
                VStack(alignment: .leading, spacing: 15) {
                    Stepper("Работа • \(kit.workMinutes) мин", value: $kit.workMinutes, in: 1...120).disabled(
                        kit.focus.active)
                    Stepper("Перерыв • \(kit.restMinutes) мин", value: $kit.restMinutes, in: 1...45).disabled(
                        kit.focus.active)
                    HStack {
                        if kit.focus.active {
                            Act(
                                kit.focus.running ? "Пауза" : "Продолжить",
                                kit.focus.running ? "pause.fill" : "play.fill", true
                            ) {
                                if kit.focus.running { kit.focus.pause(Date()) } else { kit.focus.resume(Date()) }
                                kit.planAlarm()
                            }
                            Act("Сбросить", "stop") { kit.resetClock() }
                        } else {
                            Act("Начать", "play.fill", true) { kit.start(false) }.accessibilityIdentifier("focus.start")
                            Act("Перерыв", "cup.and.saucer") { kit.start(true) }
                        }
                    }
                    Hint("Завершено за этот сеанс • \(kit.cycles)")
                    if !kit.reminder.isEmpty { Text(kit.reminder).font(.headline) }
                }
            }.padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            HStack {
                Hint("Таймер работает, пока MacSense открыт. При разрешённых уведомлениях придёт напоминание.")
                Spacer()
                Button("Уведомления") { h.page = .privacy }
            }
        }
    }
}
struct WindowPanel: View {
    @ObservedObject var tiler: WindowTiler
    var body: some View {
        Paper("Разложить окна", "rectangle.split.2x1") {
            RowInfo(
                "Последнее активное приложение",
                tiler.kit?.front?.localizedName ?? "Сначала переключитесь на другое окно.", "", "macwindow")
            Hint(
                "Команда изменит положение первого обычного окна программы. Для управления нужен универсальный доступ. Автоматического запроса разрешения нет."
            )
            if !AXIsProcessTrusted() {
                Act("Открыть универсальный доступ", "arrow.up.forward") {
                    openSettings("com.apple.preference.security?Privacy_Accessibility")
                }
            }
            HStack {
                ForEach(Snap.allCases) { cmd in
                    Button {
                        tiler.perform(cmd)
                    } label: {
                        VStack(spacing: 8) {
                            Image(systemName: cmd.symbol).font(.title)
                            Text(cmd.name).fontWeight(.medium)
                            Text(cmd.shortcut).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(Color.accentMS.opacity(0.08), in: .rect(cornerRadius: 12))
                    }.buttonStyle(.plain)
                }
            }
            Toggle(
                "Глобальные клавиши ⌃⌥ и стрелки до выхода",
                isOn: Binding(
                    get: { tiler.active },
                    set: { on in if on { tiler.enable() } else { tiler.disable(); tiler.note = "" } }))
            Hint(tiler.note)
        }
    }
}
struct ClipboardPanel: View {
    @ObservedObject var kit: UtilityKit
    @State private var confirm = false
    @State private var filter = ""
    var body: some View {
        Paper("Буфер обмена", "doc.on.clipboard") {
            Hint(
                "Только текст, до 20 фрагментов в оперативной памяти. Автоматическая запись выключена при каждом запуске. Защищённые форматы и вероятные секреты пропускаются. Фильтр может ошибаться."
            )
            HStack {
                Toggle(
                    "Запоминать до выхода",
                    isOn: Binding(
                        get: { kit.clipOn }, set: { on in if on { confirm = true } else { kit.clearClips() } }))
                Spacer()
                Act("Добавить текущий текст", "plus") { kit.readClip(true) }
                Button("Очистить") { kit.clearClips() }
            }
            if kit.clipOn {
                DisclosureGroup("Исключить приложения") {
                    let apps = NSWorkspace.shared.runningApplications.filter {
                        $0.activationPolicy == .regular && $0.bundleIdentifier != nil
                            && $0.processIdentifier != getpid()
                    }
                    ForEach(apps, id: \.processIdentifier) { app in
                        if let id = app.bundleIdentifier {
                            Toggle(
                                app.localizedName ?? id,
                                isOn: Binding(
                                    get: { kit.excluded.contains(id) },
                                    set: { on in
                                        if on { kit.excluded.insert(id) } else { kit.excluded.remove(id) }
                                    })
                            ).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Hint("При проверке учитывается активная программа. Перед работой с секретами остановите запись.")
                }
            }
            if !kit.clipHint.isEmpty { Hint(kit.clipHint) }
            if !kit.clips.isEmpty { TextField("Фильтр по тексту", text: $filter).textFieldStyle(.roundedBorder) }
            ForEach(kit.clips.filter { filter.isEmpty || $0.text.localizedCaseInsensitiveContains(filter) }) { clip in
                ListLine()
                HStack {
                    Text(clip.text).lineLimit(3).textSelection(.enabled)
                    Spacer()
                    Text(stamp(clip.date, "HH:mm")).foregroundStyle(.secondary)
                    Button("Копировать") { kit.copy(clip) }
                    Button {
                        kit.clips.removeAll { $0.id == clip.id }
                    } label: {
                        Image(systemName: "trash")
                    }.accessibilityLabel("Убрать фрагмент")
                }
            }
        }.alert("Включить историю скопированного текста?", isPresented: $confirm) {
            Button("Отмена", role: .cancel) {}
            Button("Включить до выхода") { kit.toggleClipboard(true) }
        } message: {
            Text(
                "Приложение будет проверять системный буфер каждую секунду. Скопированные пароли и личные данные могут попасть в список, если не помечены как защищённые. Выключение очищает список."
            )
        }
    }
}
struct TrafficPanel: View {

    @ObservedObject var kit: UtilityKit
    var body: some View {
        Paper("Сетевой трафик", "arrow.up.arrow.down") {
            HStack {
                Metric("Входящий", kit.transfers.last.map { num($0.down, 2) } ?? dash, "Мбит/с", "arrow.down")
                Metric("Исходящий", kit.transfers.last.map { num($0.up, 2) } ?? dash, "Мбит/с", "arrow.up")
            }
            if kit.transfers.count > 1 {
                Chart {
                    ForEach(kit.transfers) { t in
                        LineMark(x: .value("Время", t.date), y: .value("Мбит/с", t.down)).foregroundStyle(
                            by: .value("Направление", "Приём"))
                        LineMark(x: .value("Время", t.date), y: .value("Мбит/с", t.up)).foregroundStyle(
                            by: .value("Направление", "Отправка"))
                    }
                }.frame(height: 130)
                    .environment(\.locale, Locale(identifier: "ru_RU"))

                    .chartForegroundStyleScale(["Приём": Color.accentMS, "Отправка": Color.healthy])
            }
            Hint(
                "Показываем фактический трафик сетевых интерфейсов en за интервал, включая локальную сеть. Для графика нужны два замера. Максимальная скорость тарифа не измеряется."
            )
        }
        Paper("Качество Wi-Fi", "wifi") {
            if let signal = kit.radio {
                RowInfo("Сигнал • " + signal.quality, signal.channel.map { "Канал \($0)" } ?? "", "\(signal.rssi) дБм")
                if signal.noise < 0 && signal.rssi > signal.noise {
                    RowInfo("Сигнал относительно шума", "", "\(signal.rssi-signal.noise) дБ")
                }
                if signal.rate > 0 {
                    RowInfo("Скорость радиосоединения", "Между Mac и точкой доступа", num(signal.rate, 0) + " Мбит/с")
                }
            } else {
                Hint("Нет доступных показаний Wi-Fi. Проверьте подключение к точке доступа.")
            }
            Button("Обновить сигнал") {
                kit.radioDate = .distantPast; kit.sampleNetwork()
            }
        }
    }
}
struct DiskPanel: View {
    @ObservedObject var h: Hub
    @ObservedObject var kit: UtilityKit
    @State private var confirm: ExternalDisk?
    var body: some View {
        Paper("Подключённые тома", "externaldrive") {
            if kit.disks.isEmpty { Hint("Внешние тома не обнаружены.") }
            ForEach(kit.disks) { disk in
                HStack {
                    RowInfo(
                        disk.name, disk.free.map { "Свободно " + bytes($0) } ?? "", disk.total.map(bytes) ?? "",
                        "externaldrive")
                    Button("Открыть") { NSWorkspace.shared.open(disk.url) }
                    Button("Извлечь") { confirm = disk }
                }
            }
            Button("Обновить") { kit.refreshDisks() }
            if !kit.ejectStatus.isEmpty { Hint(kit.ejectStatus) }
        }.onAppear { kit.refreshDisks() }
            .alert(
                "Извлечь накопитель?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                presenting: confirm
            ) { disk in
                Button("Отмена", role: .cancel) {}
                Button("Извлечь") { kit.eject(disk) }
            } message: { disk in
                Text(
                    "Завершите запись и закройте файлы на «\(disk.name)». Могут отключиться все тома накопителя. Дождитесь подтверждения macOS."
                )
            }
        Paper("История USB", "cable.connector") {
            let events = h.log.notes.reversed().filter { $0.icon == "cable.connector" || $0.icon == "sunrise" }
            if events.isEmpty { Hint("Сюда попадут изменения состава USB и результаты проверок после сна.") }
            ForEach(events.prefix(40)) { event in
                Button {
                    h.selectedEvent = event.id; h.page = .history
                } label: {
                    HStack {
                        Text(event.text); Spacer(); Text(stamp(event.date)).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
            }
        }
    }
}
