import AppKit
import SwiftUI
import Combine

struct Hardware8Panel: View {
    @ObservedObject var h: Hub
    @ObservedObject var lab: Hardware8
    @State private var pending: Bench8?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Picker("Проверка", selection: $lab.tab) {
                ForEach(HardwareTab8.allCases, id: \.self) { tab in Text(tab.rawValue).tag(tab) }
            }
            .labelsHidden().pickerStyle(.segmented).disabled(lab.busy).accessibilityIdentifier("hardware.tabs")
            if lab.running != nil {
                Paper {
                    HStack {
                        Text(lab.stage).monospacedDigit()
                        Spacer()
                        Act("Остановить", "stop.fill", danger: true) { lab.stop() }
                            .accessibilityIdentifier("hardware.stop")
                    }
                    ProgressView(value: lab.progress)
                }
            } else if let failure = lab.failure, lab.failureTab == lab.tab {
                Label(failure, systemImage: "info.circle").foregroundStyle(.secondary)
            }
            switch lab.tab {
            case .display: PatternsPanel8(lab: lab)
            case .storage: disk
            case .power: PowerPanel8(visible: h.mainVisible, lab: lab)
            case .stress: stress
            case .month: MonthlyHardware8(h: h)
            }
        }
        .onDisappear { lab.stop() }
        .alert(
            "Запустить тест \(pending?.rawValue ?? "")?",
            isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), presenting: pending
        ) { kind in
            Button("Запустить") { lab.start(kind) }
            Button("Отмена", role: .cancel) {}
        } message: { kind in
            if kind == .storage {
                Text(
                    "MacSense запишет и прочитает 128 МиБ во временном файле. Место освободится автоматически, в том числе при отмене."
                )
            } else {
                Text(
                    "До 8 секунд активных вычислений. Возможны нагрев, шум вентиляторов и замедление других приложений. Оставьте вентиляцию свободной. Тест можно остановить в любой момент."
                )
            }
        }
    }

    @ViewBuilder private var disk: some View {
        Paper("Скорость диска", "internaldrive") {
            RowInfo(
                "Последовательная запись и чтение", "Временный файл • блоки по 1 МиБ • сверка содержимого", "128 МиБ",
                "doc.badge.clock")
            HStack {
                Act("Измерить скорость", "speedometer", true) { pending = .storage }
                    .disabled(lab.busy).accessibilityIdentifier("hardware.disk")
                Spacer()
                if let free = h.live.disk?.0 { Status("Свободно \(num(free)) ГБ") }
            }
            Hint(
                "Тест выполняется в локальном временном каталоге. Блоки записываются с отключённым файловым кэшем. Результат зависит от нагрузки, контроллера и объёма теста."
            )
        }
        if let result = lab.results[.storage], let write = result.writeMB, let read = result.readMB {
            Paper("Последний замер", "gauge.with.dots.needle.67percent") {
                HStack(spacing: 12) {
                    Metric("Запись", num(write, 0), "МБ/с", "arrow.down.doc")
                    Metric("Чтение", num(read, 0), "МБ/с", "arrow.up.doc")
                }
                Hint("\(stamp(result.date))  •  Данные совпали. Время сверки исключено из скорости чтения.")
            }
        }
    }

    @ViewBuilder private var stress: some View {
        Paper("Короткая проверка под нагрузкой", "cpu") {
            HStack {
                Status("Нагрузка по температуре • " + h.live.thermalText, h.live.thermal < 2)
                Spacer()
                Text("CPU  " + Thermals.label(h.live.temperatures.cpu))
                Text("GPU  " + Thermals.label(h.live.temperatures.gpu))
            }.font(.callout).monospacedDigit()
            Hint(
                "Каждый тест нагружает один компонент до 8 секунд. MacSense остановит вычисления при высокой тепловой нагрузке macOS либо при показаниях от 92 °C для CPU или GPU и от 44 °C для аккумулятора. Учитываются только доступные датчики."
            )
            HStack {
                Act("Тест CPU", "cpu", true) { pending = .cpu }.accessibilityIdentifier("hardware.cpu")
                Act("Тест GPU", "gpu", true) { pending = .gpu }.accessibilityIdentifier("hardware.gpu")
            }.disabled(lab.busy)
            Hint(
                "Для сопоставимых результатов подключите питание и закройте тяжёлые приложения. Тест GPU использует Metal."
            )
        }
        ForEach([Bench8.cpu, .gpu], id: \.self) { kind in
            if let result = lab.results[kind], let average = result.average {
                Paper("Последний тест \(kind.rawValue)", kind == .cpu ? "cpu" : "gpu") {
                    RowInfo(
                        "Скорость вычислений", stamp(result.date) + "  •  " + num(result.duration) + " с",
                        num(average) + " млн итераций/с")
                    RowInfo(
                        "Температура", "В начале и на пике",
                        Thermals.label(result.startHeat) + "  →  " + Thermals.label(result.peakHeat))
                    if let change = result.change {
                        RowInfo(
                            "Изменение скорости", "Последние три интервала относительно первых трёх",
                            (change > 0 ? "+" : "") + num(change) + " %")
                    }
                    Hint(
                        "Сравнивайте повторные запуски на одном компоненте. Снижение скорости само по себе не доказывает перегрев или неисправность."
                    )
                }
            }
        }
    }
}

private struct PatternsPanel8: View {
    @ObservedObject var lab: Hardware8
    @State private var screens = NSScreen.screens
    private var screen: NSScreen? { screens.first { $0.msDisplayID == lab.screenID } ?? screens.first }

    var body: some View {
        Paper("Проверка пикселей и подсветки", "display") {
            if let screen {
                HStack {
                    Picker("Экран", selection: Binding(get: { screen.msDisplayID }, set: { lab.screenID = $0 })) {
                        ForEach(screens, id: \.msDisplayID) { s in Text(s.localizedName).tag(s.msDisplayID) }
                    }.frame(maxWidth: 350)
                    Spacer()
                    Status("\(Int(screen.frame.width)) × \(Int(screen.frame.height)) точек")
                }
                HStack(spacing: 8) {
                    ForEach(ScreenPattern8.allCases, id: \.self) { sample in
                        Button {
                            lab.pattern = sample
                        } label: {
                            VStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(
                                        sample == .ramp
                                            ? AnyShapeStyle(
                                                LinearGradient(
                                                    colors: [.black, .white], startPoint: .leading, endPoint: .trailing)
                                            ) : AnyShapeStyle(Color(nsColor: sample.tone))
                                    )
                                    .frame(height: 54)
                                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(.primary.opacity(0.16)))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12).inset(by: -3)
                                            .stroke(Color.accentMS, lineWidth: lab.pattern == sample ? 2 : 0))
                                Text(sample.rawValue).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(lab.pattern == sample ? .isSelected : [])
                    }
                }.padding(.vertical, 4)
                HStack {
                    Act("На весь экран", "arrow.up.left.and.arrow.down.right", true) { lab.show(screen) }
                        .disabled(lab.busy).accessibilityIdentifier("hardware.pattern")
                    Spacer()
                    Status("Esc для выхода")
                    Status("Автовыход через 60 с")
                }
                Hint(
                    "Щелчок или пробел переключает заливку. Стрелки листают вперёд и назад. Esc или правый щелчок завершает проверку. Настройки дисплея остаются без изменений."
                )
            } else {
                Hint("Нет доступных экранов.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) {
            _ in
            lab.closePattern()
            screens = NSScreen.screens
        }
        Paper("На что смотреть", "eye") {
            RowInfo(
                "Битые и застрявшие пиксели",
                "На белом фоне ищите тёмные точки, на чёрном и цветных — постоянно светящиеся или отличающиеся по цвету."
            )
            RowInfo(
                "Равномерность",
                "На сером заметнее пятна и разница оттенков. На градиенте проверьте плавность переходов. Оценка визуальная."
            )
        }
    }
}

private struct PowerPanel8: View {
    let visible: Bool
    @ObservedObject var lab: Hardware8
    var body: some View {
        Paper("Зарядное устройство", "powerplug") {
            if let source = lab.link, source.ac {
                RowInfo(
                    source.name ?? "Внешнее питание", "Мощность адаптера по данным macOS", watts(source.wattage),
                    "powerplug")
                RowInfo(
                    "Напряжение и ток", "Заявленные параметры подключения",
                    (source.voltage.map { num($0, 2) + " В" } ?? dash) + "  •  "
                        + (source.current.map { num($0, 2) + " А" } ?? dash), "bolt")
                if let input = source.input {
                    RowInfo("Входная мощность", "По данным контроллера питания", watts(input), "bolt.circle")
                }
                RowInfo(
                    "Батарея", source.charging ? "Идёт зарядка" : "Питание подключено, зарядка приостановлена",
                    watts(source.batteryWatts), "battery.75percent")
                RowInfo("Кабель", "Идентификация в macOS", source.cable ?? "Нет данных", "cable.connector")
                Hint(
                    "Мощность на батарее учитывает потребление самого Mac. При заряде значение положительное, при разряде отрицательное. При почти полной батарее зарядка может замедлиться или остановиться."
                )
            } else if lab.link != nil {
                Hint("Mac работает от батареи. Подключите зарядное устройство для проверки.")
            } else {
                Hint("Нет показаний контроллера питания. На некоторых Mac данные зарядки недоступны.")
            }
        }
        .task(id: visible) {
            guard visible && !testing else { return }
            while !Task.isCancelled {
                let fresh = await Task.detached(priority: .utility) { PowerLink8.read() }.value
                guard !Task.isCancelled else { return }
                lab.link = fresh
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        Paper("Сравнить два кабеля", "cable.connector") {
            Hint(
                "Запомните показания с первым кабелем. Замените только кабель, оставив тот же адаптер и порт. Дождитесь стабильных значений при похожей нагрузке. Показания обновляются каждые две секунды."
            )
            if let old = lab.reference {
                RowInfo(
                    "Первый кабель • " + stamp(old.date, "HH:mm:ss"), "Адаптер  •  батарея",
                    watts(old.wattage) + "  •  " + watts(old.batteryWatts))
                if let source = lab.link, source.ac {
                    RowInfo(
                        "Сейчас", "Адаптер  •  батарея", watts(source.wattage) + "  •  " + watts(source.batteryWatts))
                }
            }
            HStack {
                Act(lab.reference == nil ? "Запомнить показания" : "Заменить первый замер", "pin", true) {
                    lab.reference = lab.link
                }
                .disabled(lab.link?.ac != true)
                if lab.reference != nil { Act("Сбросить", "xmark") { lab.reference = nil } }
            }
            Hint(
                "Это косвенная проверка. macOS не всегда сообщает допустимый ток кабеля. По одной разнице мощности нельзя определить его исправность или скорость передачи данных."
            )
        }
    }

    private func watts(_ value: Double?) -> String { value.map { num($0) + " Вт" } ?? dash }
}
