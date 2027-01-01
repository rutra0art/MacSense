import SwiftUI
import AppKit

struct DisplayPage: View {
    @ObservedObject var panel: DisplayDesk
    let visible: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            if let data = panel.current {
                DisplayCard(panel: panel, data: data)
                BrightnessCard(panel: panel, data: data, boost: panel.boost)
                ModeCard(panel: panel, data: data)
                Paper("Характеристики", "list.bullet.rectangle") {
                    RowInfo("Название", data.name, data.builtIn ? "Встроенный" : "Внешний", "display")
                    RowInfo(
                        "Разрешение матрицы", "По нативному режиму macOS", data.native?.physical ?? dash,
                        "square.grid.3x3")
                    RowInfo("Интерфейс", "Логические точки", data.mode.dimensions, "macwindow")
                    RowInfo(
                        "Буфер изображения", "До масштабирования на матрицу", data.mode.physical,
                        "rectangle.on.rectangle")
                    RowInfo(
                        "Диагональ и плотность", "По размерам, указанным дисплеем",
                        data.inches.map { num($0) + "″  •  " + data.ppi } ?? dash, "ruler")
                    RowInfo("Цветовой профиль", "Текущее цветовое пространство", data.gamut, "paintpalette")
                    RowInfo(
                        "Обновление", "Режим • предел macOS", data.mode.rate + " • \(data.hertz) кадр/с",
                        "arrow.triangle.2.circlepath")
                    RowInfo(
                        "Масштаб и поворот", "Коэффициент отрисовки",
                        num(data.scale) + "×  •  " + num(data.rotation, 0) + "°", "rotate.right")
                    RowInfo(
                        "Диапазон EDR", "Текущий • потенциальный",
                        num(panel.headroom, 2) + "×  •  " + num(data.potential, 2) + "×", "sun.max")
                    Hint(
                        "Герцы относятся к выбранному режиму. Для адаптивной частоты macOS может показывать «Авто». Потенциальный EDR показывает возможности для светлых участков видео. Он не означает, что экран станет вдвое ярче."
                    )
                    HStack {
                        Act("Настройки дисплеев macOS", "arrow.up.forward") { DisplayDesk.systemSettings() }
                        Act("Обновить", "arrow.clockwise") { panel.refresh(reset: true) }
                    }
                }
            } else {
                Paper("Дисплей", "display") {
                    Hint("Нет доступных экранов.")
                    Button("Настройки дисплеев macOS") { DisplayDesk.systemSettings() }
                }
            }
        }.task(id: visible) {
            guard visible || testing else { return }
            panel.refresh()
            guard !testing else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                panel.sample()
            }
        }
        .sheet(item: Binding(get: { panel.approval }, set: { if $0 == nil { panel.finish(false) } })) { card in
            ModeConfirm(panel: panel, card: card)
        }
    }
}
struct DisplayCard: View {
    @ObservedObject var panel: DisplayDesk
    let data: ScreenData
    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 9) {
                Text(data.type).font(.callout.weight(.medium)).opacity(0.9)
                Text(data.title).font(.system(size: 23, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                HStack(spacing: 7) {
                    if let native = data.native { Text(native.physical) }
                    if let inches = data.inches { Text("•"); Text(num(inches) + "″") }
                    Text("•"); Text(data.mode.rate)
                    if data.air { Text("•  Liquid Retina") }
                }.font(.system(size: 13.5, weight: .medium)).monospacedDigit()
                Button {
                    DisplayDesk.systemSettings()
                } label: {
                    Label("Настройки дисплеев macOS", systemImage: "arrow.up.forward").font(.callout.weight(.medium))
                        .padding(.horizontal, 13).padding(.vertical, 7).background(.white.opacity(0.18), in: Capsule())
                }.buttonStyle(.plain).accessibilityIdentifier("display.settings")
            }
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(.black.opacity(0.82)).frame(width: 145, height: 92)
                ZStack {
                    LinearGradient(
                        colors: [.indigo, .blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing);
                    SignalArt()
                }
                .frame(width: 137, height: 84).clipShape(.rect(cornerRadius: 6))
                if data.builtIn { Capsule().fill(.black).frame(width: 22, height: 5).offset(y: -41) }
                if !data.builtIn { Rectangle().fill(.white.opacity(0.8)).frame(width: 8, height: 11).offset(y: 51) }
                Capsule().fill(.white.opacity(0.85)).frame(width: data.builtIn ? 165 : 49, height: 5).offset(
                    y: data.builtIn ? 47 : 56)
            }.frame(width: 175, height: 108)
        }.padding(.horizontal, 22).padding(.vertical, 16).foregroundStyle(.white)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.07, green: 0.12, blue: 0.32), .pine, .blue], startPoint: .leading,
                    endPoint: .trailing), in: .rect(cornerRadius: 20))
        if panel.screens.count > 1 {
            Picker("Дисплей", selection: Binding(get: { panel.selected }, set: { panel.select($0) })) {
                ForEach(Array(panel.screens.enumerated()), id: \.element.id) { i, item in
                    Text("\(i+1). " + item.title).tag(item.id)
                }
            }.frame(maxWidth: 510)
        }
    }
}
struct BrightnessCard: View {
    @ObservedObject var panel: DisplayDesk
    let data: ScreenData
    @ObservedObject var boost: BrightnessSession
    @State private var confirm = false
    @State private var chosen: LightEffect = .sunshine
    private var allowsHDR: Bool {
        LightEffect.allowsHDR(standardAir: data.air, potential: data.potential, mirrored: data.mirrored)
    }
    private var route: LightEffect { boost.active ? boost.effect : allowsHDR ? chosen : .sunshine }
    private var adjustsBacklight: Bool { data.builtIn && panel.brightness != nil && boost.maximizeLight }
    private var explanation: String {
        if route == .sunshine {
            let backlight =
                adjustsBacklight ? "Если подсветка ниже 100 %, MacSense временно поднимет её до максимума. " : ""
            return backlight
                + "Полутона и тени станут светлее. Максимальная яркость белого останется прежней. Для точной работы с цветом выключите режим. Выйдите из других программ коррекции гаммы. Остановить режим можно кнопкой «Выключить» или закрытием окна."
        }
        return
            "MacSense выведет небольшой HDR-участок и проверит запас EDR. При его наличии приложение временно изменит цветовую таблицу. Расход батареи может вырасти. Не используйте другие программы коррекции гаммы. Для остановки нажмите «Выключить» или закройте окно MacSense."
    }
    @State private var moving = false
    @State private var draft = 1.0
    var body: some View {
        Paper("Яркость", "sun.max") {
            if let value = panel.brightness {
                HStack(spacing: 13) {
                    Image(systemName: "sun.min")
                    Slider(
                        value: Binding(
                            get: { moving ? draft : max(0.01, value) },
                            set: { new in
                                draft = new; panel.setLight(new)
                            }), in: 0.01...1,
                        onEditingChanged: { on in
                            if on { draft = value }; moving = on
                        }
                    ).accessibilityLabel("Подсветка дисплея").accessibilityIdentifier("display.light")
                    Image(systemName: "sun.max.fill")
                    Text(num(100 * (moving ? draft : value), 0) + " %").fontWeight(.semibold).monospacedDigit().frame(
                        width: 54, alignment: .trailing)
                    Button("Максимум") { panel.setLight(1) }.disabled(value >= 0.999)
                }.disabled(boost.active)
            } else {
                Hint(
                    "Для этого экрана macOS не предоставила регулятор подсветки. Используйте настройки дисплея или кнопки монитора."
                )
            }
            Divider()
            HStack(spacing: 12) {
                if allowsHDR && !boost.active {
                    Picker("Режим", selection: $chosen) {
                        Text("На солнце").tag(LightEffect.sunshine)
                        Text("Усиление HDR").tag(LightEffect.hdr)
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 270)
                } else {
                    Label(route.rawValue, systemImage: route == .sunshine ? "sun.max.fill" : "bolt.fill")
                        .font(.headline)
                }
                Spacer()
                if boost.active {
                    if boost.confirmed {
                        Label("Включено", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(
                            .callout.weight(.medium))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    if let time = boost.deadline { Text(time, style: .timer).monospacedDigit().frame(width: 68) }
                    Act(route == .probe ? "Отменить" : "Выключить", "stop.circle", true) {
                        boost.stop(); panel.sample()
                    }
                    .accessibilityIdentifier("display.brightness.stop")
                } else {
                    Picker("На", selection: $boost.minutes) {
                        ForEach([5, 15, 30, 60], id: \.self) { value in Text("\(value) мин").tag(value) }
                    }.frame(width: 142)
                    Act(route == .sunshine ? "Включить" : "Запросить HDR", "sun.max.fill", true) { confirm = true }
                        .disabled(data.mirrored)
                        .accessibilityIdentifier(route == .sunshine ? "display.sunshine.start" : "display.hdr.request")
                }
            }
            if route == .sunshine {
                HStack(spacing: 12) {
                    Text("Осветление полутонов")
                    Slider(value: $boost.sunshine, in: 0.1...1, step: 0.05)
                        .accessibilityLabel("Степень осветления полутонов")
                        .accessibilityIdentifier("display.sunshine.amount")
                    Text(num(boost.sunshine * 100, 0) + " %").monospacedDigit().frame(width: 52, alignment: .trailing)
                }.disabled(data.mirrored)
                if data.builtIn, let light = panel.brightness, light < 0.999 && !boost.active {
                    Toggle("Временно поднять подсветку до 100 %", isOn: $boost.maximizeLight)
                }
                if data.air {
                    Hint(
                        "MacBook Air M4 • 500 нит. HDR не повышает яркость выше 100 % на этом экране. «На солнце» осветляет тени и полутона, сохраняя белый."
                    )
                } else if !data.mirrored {
                    Hint("Временно осветляет тени и полутона. Процент на шкале показывает силу коррекции.")
                }
            } else if route == .hdr {
                HStack {
                    Text("Усиление")
                    Slider(value: $boost.intensity, in: 1.05...1.60, step: 0.05).accessibilityLabel(
                        "Желаемый коэффициент HDR")
                    Text(num(boost.intensity, 2) + "×").monospacedDigit()
                }
                Hint(
                    "MacSense ограничивает усиление фактическим запасом HDR. Если его нет, режим остановится автоматически."
                )
            }
            if data.mirrored {
                Hint("Для отдельной настройки отключите дублирование экранов.")
            } else if data.potential > 1.01 {
                HStack(spacing: 8) {
                    Image(systemName: "waveform.path.ecg")
                    Text(
                        "Запас HDR " + num(boost.active && route != .sunshine ? boost.available : panel.headroom, 2)
                            + "×"
                    )
                    .monospacedDigit()
                    Spacer()
                    if !boost.active {
                        Button("Проверить за 8 секунд") { boost.request(data.id, mode: .probe) }
                            .accessibilityIdentifier("display.hdr.test")
                            .help("Покажем небольшой участок HDR и измерим доступный запас без изменения настроек.")
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }
            if boost.resultFor == data.id && !boost.status.isEmpty {
                Text(boost.status).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: data.id) {
            chosen = .sunshine; confirm = false
        }
        .alert(
            route == .sunshine ? "Включить режим «На солнце»?" : "Запросить повышенную яркость HDR?",
            isPresented: $confirm
        ) {
            Button("Отмена", role: .cancel) {}
            Button("Включить на \(boost.minutes) мин") {
                boost.request(data.id, mode: route); panel.sample()
            }
        } message: {
            Text(explanation)
        }
    }
}
struct ModeCard: View {
    @ObservedObject var panel: DisplayDesk
    let data: ScreenData
    @State private var ask = false
    var body: some View {
        Paper("Масштаб и частота", "rectangle.expand.vertical") {
            let planned = panel.target ?? data.mode
            let variants = data.choices.filter { $0.key == planned.key }
            HStack(spacing: 16) {
                Picker("Масштаб", selection: Binding(get: { planned.key }, set: { panel.chooseSize($0) })) {
                    ForEach(data.rates, id: \.key) { opt in Text(opt.label).tag(opt.key) }
                }.accessibilityIdentifier("display.size")
                Picker("Частота", selection: $panel.modeID) {
                    ForEach(variants) { opt in Text(opt.rate).tag(opt.id) }
                }.frame(width: 176).disabled(variants.count <= 1).accessibilityIdentifier("display.rate")
                Act("Применить", "checkmark", true) { ask = true }.disabled(
                    planned.id == data.mode.id || panel.approval != nil)
            }.disabled(data.mirrored || data.choices.isEmpty)
            if !data.mirrored { CustomScale(panel: panel, data: data).id(data.id) }
            if data.mirrored {
                Hint("Для отдельных настроек отключите дублирование экранов в macOS.")
            } else {
                Hint(
                    "Меньшее разрешение увеличивает интерфейс. HiDPI сохраняет чёткость текста. Доступны режимы, переданные macOS. На подтверждение изменения даётся 15 секунд."
                )
            }
            if !panel.feedback.isEmpty { Text(panel.feedback).font(.callout.weight(.medium)) }
        }.alert("Изменить режим дисплея?", isPresented: $ask) {
            Button("Отмена", role: .cancel) {}
            Button("Применить") { panel.applyMode() }
        } message: {
            Text(
                "Применим \((panel.target ?? data.mode).label) • \((panel.target ?? data.mode).rate). Экран может ненадолго погаснуть. Без подтверждения вернём прежний режим."
            )
        }
    }
}
struct ModeConfirm: View {
    @ObservedObject var panel: DisplayDesk
    let card: DisplayDesk.Approval
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Сохранить новый режим?").font(.title2.bold())
            Text(card.name)
            HStack {
                Text("Вернём прежний режим через"); Text(card.deadline, style: .timer).monospacedDigit()
            }
            HStack {
                Button("Вернуть") { panel.finish(false) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Оставить") { panel.finish(true) }.buttonStyle(.borderedProminent).keyboardShortcut(
                    .defaultAction)
            }
        }.padding(24).frame(width: 436).interactiveDismissDisabled()
    }
}
