import SwiftUI
import AppKit

@MainActor extension Hub {
    func applyPreferences(_ value: SettingsV3) {
        prefs = value
        prefs.welcomed = true
        if !prefs.has(.recorder) { pilot.clearBuffer(); schedule() }
        if !prefs.has(.windows) { toolkit.tiles.disable() }
        if !prefs.has(.clipboard) { toolkit.clearClips(); media8.clearClips() }
        if !prefs.has(.chat) { pilot.clearChat() }
        if !prefs.has(.focus) { toolkit.resetClock() }
        if !prefs.has(.workspace) { pilot.scenario = nil }
        if !prefs.has(.traffic) { toolkit.transfers = []; toolkit.counters = nil; toolkit.radio = nil }
        if prefs.has(.folders) && log.collect { watch.resume() } else { watch.stop() }
        pilot.updateStats(log, prefs)
        if !enabledPilot.contains(pilotTab) { pilotTab = enabledPilot.first ?? .recorder }
        if !enabledTools.contains(toolTab) { toolTab = enabledTools.first ?? .focus }
        if !testing { MacSenseApp.instance?.refreshStatus() }
        save()
    }
    func reorder(_ key: String, _ target: Tile) -> Bool {
        guard key.hasPrefix("macsense:"), let tile = Tile(rawValue: String(key.dropFirst(9))) else { return false }
        prefs.move(tile, to: target); save(); return true
    }
}
struct PreferencesView: View {
    @ObservedObject var h: Hub
    @Environment(\.dismiss) var dismiss
    @State var options: SettingsV3
    @State private var disabled = Set<Section4>()
    @State private var section = 0
    @State private var target: Tile?
    @State var appearance = "system"
    init(h: Hub) {
        self.h = h; _options = State(initialValue: h.prefs);
        _disabled = State(initialValue: h.plus.disabled)
        _appearance = State(initialValue: UserDefaults.standard.string(forKey: "appearance") ?? "system")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 14) {
                BrandMark(size: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text(h.prefs.welcomed ? "Настройки MacSense" : "Добро пожаловать в MacSense").font(
                        .system(size: 22, weight: .bold, design: .rounded))
                    Hint("Настройте помощника под себя. Открыть настройки снова можно сочетанием ⌘ и запятой.")
                }
                Spacer()
            }
            Picker("Настройки", selection: $section) {
                Text("Оформление").tag(0)
                Text("Модули").tag(1)
                Text("Виджеты").tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    switch section {
                    case 0: looks
                    case 1: features
                    default: arrange
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(2)
            }.frame(height: 344)
            Divider()
            HStack {
                Button("По умолчанию") {
                    options = SettingsV3(); disabled = []; appearance = "system"
                }
                Spacer()
                Button(h.prefs.welcomed ? "Отмена" : "Позже") {
                    if !h.prefs.welcomed { h.prefs.welcomed = true; h.save() }
                    dismiss()
                }.keyboardShortcut(.cancelAction)
                Button(h.prefs.welcomed ? "Сохранить" : "Начать работу") {
                    if !testing { UserDefaults.standard.set(appearance, forKey: "appearance") };
                    h.configureSections(disabled); h.applyPreferences(options); dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).accessibilityIdentifier(
                    "preferences.apply")
            }
        }.padding(24).frame(width: 640).tint(options.tint.solid)
    }
    var looks: some View {
        Group {
            ZStack(alignment: .leading) {
                LinearGradient(colors: options.tint.tints, startPoint: .leading, endPoint: .trailing)
                SignalArt().padding(.leading, 180)
                VStack(alignment: .leading, spacing: 8) {
                    Text("MacSense 0.6.0").font(.title2.bold())
                    Text("Автопилот и утилиты для Mac").font(.callout)
                }.foregroundStyle(.white).padding(.leading, 18)
            }.frame(height: 82).clipShape(.rect(cornerRadius: 16))
            HStack {
                ForEach(Hue.allCases) { hue in
                    Button {
                        options.tint = hue
                    } label: {
                        Label(hue.title, systemImage: options.tint == hue ? "checkmark.circle.fill" : "circle.fill")
                            .foregroundStyle(hue.solid)
                            .padding(9).frame(maxWidth: .infinity).background(hue.solid.opacity(0.10), in: Capsule())
                    }.buttonStyle(.plain)
                }
            }
            Picker("Тема", selection: $appearance) {
                Text("Системная").tag("system"); Text("Светлая").tag("light"); Text("Тёмная").tag("dark")
            }.pickerStyle(.segmented)
            HStack {
                Text("В строке меню").fontWeight(.semibold)
                Spacer()
                Toggle("CPU", isOn: $options.menuCPU)
                Toggle("Память", isOn: $options.menuRAM)
                Toggle("Батарея", isOn: $options.menuBattery)
            }
            Hint(
                "Показатели и журнал хранятся на вашем Mac. Буфер обмена, горячие клавиши и наблюдение за папкой включаются только по вашей команде. Историю можно приостановить в «Приватности»."
            )
        }
    }
    var features: some View {
        Group {
            Text("Мой Mac").font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 13) {
                ForEach(Section4.allCases) { item in
                    Toggle(
                        isOn: Binding(
                            get: { !disabled.contains(item) },
                            set: { on in
                                if on { disabled.remove(item) } else { disabled.insert(item) }
                            })
                    ) { Label(item.title, systemImage: item.icon) }
                    .accessibilityIdentifier("section." + item.id)
                }
            }
            Hint(
                "Скрытие приостанавливает наблюдение и правила выбранного модуля. Активные операции с файлами завершатся. Параметры входа и индекс Spotlight меняются отдельно."
            )
            Divider()
            ForEach([true, false], id: \.self) { pilot in
                Text(pilot ? "Автопилот" : "Утилиты").font(.headline)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 13) {
                    ForEach(Feature.allCases.filter { $0.pilot == pilot }) { f in
                        Toggle(
                            isOn: Binding(
                                get: { options.has(f) },
                                set: { on in
                                    if on { options.disabled.remove(f) } else { options.disabled.insert(f) }
                                })
                        ) { Label(f.name, systemImage: f.icon) }.accessibilityIdentifier("feature." + f.rawValue)
                    }
                }
                Divider()
            }
            Hint("Отключение скрывает модуль и останавливает его фоновые задачи. Показанные утилиты можно найти по ⌘K.")
        }
    }
    var arrange: some View {
        Group {
            Hint("Перетяните строку, чтобы изменить порядок блоков на главной. Снимите отметку, чтобы скрыть блок.")
            ForEach(options.order) { tile in
                HStack {
                    Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                    Toggle(
                        tile.title,
                        isOn: Binding(
                            get: { !options.hidden.contains(tile) },
                            set: { flag in
                                if flag { options.hidden.remove(tile) } else { options.hidden.insert(tile) }
                            }))
                    Spacer()
                    ForEach([-1, 1], id: \.self) { n in
                        let i = (options.order.firstIndex(of: tile) ?? 0) + n
                        Button {
                            if options.order.indices.contains(i) { options.move(tile, to: options.order[i]) }
                        } label: {
                            Image(systemName: n < 0 ? "chevron.up" : "chevron.down")
                        }
                        .disabled(!options.order.indices.contains(i)).accessibilityLabel(n < 0 ? "Выше" : "Ниже")
                    }
                }.padding(.horizontal, 12).padding(.vertical, 7)
                    .background(
                        (target == tile ? options.tint.solid : Color.primary).opacity(target == tile ? 0.16 : 0.045),
                        in: .rect(cornerRadius: 9)
                    )
                    .draggable("macsense:" + tile.rawValue)
                    .dropDestination(for: String.self) { items, _ in
                        guard let key = items.first, key.hasPrefix("macsense:"),
                            let source = Tile(rawValue: String(key.dropFirst(9)))
                        else { return false }
                        options.move(source, to: tile); return true
                    } isTargeted: {
                        target = $0 ? tile : nil
                    }
            }
        }
    }
}
struct TileHandle: View {
    let tile: Tile
    var body: some View {
        Image(systemName: "line.3.horizontal").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            .frame(width: 23, height: 18).background(.regularMaterial, in: Capsule())
            .draggable("macsense:" + tile.rawValue)
            .help("Перетяните этот блок за маркер").accessibilityLabel("Переместить " + tile.title)
    }
}
struct PilotBanner: View {
    @ObservedObject var h: Hub
    @ObservedObject var p: PilotHistory
    var current: (Feature, String, String) {
        if let item = p.grows.first(where: { !p.ignored.contains($0.id) }) {
            return (
                .growth, item.current.name + " • +" + bytes(item.delta),
                "Память растёт на протяжении \(Int(item.seconds/60)) мин. Проверить замеры"
            )
        }
        if let desk = p.scenario {
            return (.workspace, "Подключён профиль «\(desk.name)»", "Проверить экраны, окна, программы и звук")
        }
        if let u = p.updates.first {
            return (.updates, "Обновлено приложение " + u.name, u.from + " → " + u.to + " • сравнить показатели")
        }
        if h.prefs.has(.sleep), let sleep = h.overnight.first, sleep.elapsed >= 10800, let loss = sleep.loss, loss > 0 {
            return (
                .sleep, "За сон ушло \(loss) п. п. заряда",
                "Фоновых пробуждений \(sleep.background.count) • посмотреть отчёт"
            )
        }
        if h.prefs.has(.recorder) {
            return (
                .recorder, "Mac только что завис?",
                h.log.collect ? "Откройте замеры за последние 10 минут" : "История на паузе"
            )
        }
        return (.chat, "Спросить MacSense", "Спросите о нагрузке или расходе батареи")
    }
    var body: some View {
        let c = current
        if h.prefs.has(c.0) {
            Button {
                h.jump(c.0)
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "sparkles").font(.system(size: 18)).foregroundStyle(.white).frame(
                        width: 36, height: 36
                    ).background(h.prefs.tint.solid.gradient, in: .rect(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(c.1).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(c.2).foregroundStyle(.secondary).font(.callout).lineLimit(2)
                    }
                    Spacer()
                    Text("Автопилот").font(.callout.weight(.medium)).foregroundStyle(Color.accentMS)
                    Image(systemName: "chevron.right").foregroundStyle(Color.accentMS)
                }.padding(.horizontal, 18).padding(.vertical, 13).background(Color.surface, in: .rect(cornerRadius: 17))
                    .overlay(RoundedRectangle(cornerRadius: 17).stroke(h.prefs.tint.solid.opacity(0.17))).contentShape(
                        Rectangle())
            }.buttonStyle(.plain)
        }
    }
}
struct QuickTiles: View {
    @ObservedObject var h: Hub
    var body: some View {
        Paper("Быстрые действия", "bolt") {
            HStack {
                Act(h.floating ? "Скрыть панель" : "Мини-монитор", "macwindow") { MacSenseApp.instance?.toggleMeter() }
                ForEach([Feature.chat, .focus, .convert].filter { h.prefs.has($0) }) { item in
                    Act(item == .chat ? "Чат" : item == .focus ? "Фокус" : "Конвертер", item.icon) { h.jump(item) }
                }
            }
        }
    }
}
