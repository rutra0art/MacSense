import SwiftUI
import AppKit
import FoundationModels

struct ModuleChooser: View {
    @ObservedObject var h: Hub
    let features: [Feature]
    let selected: Feature
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if features.isEmpty {
                Paper {
                    Text("Все модули в этом разделе отключены").font(.headline)
                    Act("Выбрать модули", "slider.horizontal.3") { h.overlay = .configure }
                }
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: features.count > 8 ? 3 : 4),
                    spacing: 9
                ) {
                    ForEach(features) { item in
                        let chosen = item == selected
                        Button {
                            h.jump(item)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: item.icon).foregroundStyle(chosen ? Color.white : Color.accentMS)
                                    .font(.system(size: 15, weight: .medium)).frame(width: 21)
                                Text(item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                    .minimumScaleFactor(0.82)
                                Spacer(minLength: 0)
                            }.foregroundStyle(chosen ? Color.white : Color.primary)
                                .frame(height: 40).padding(.horizontal, 10)
                                .background(chosen ? h.prefs.tint.solid : Color.surface, in: .rect(cornerRadius: 13))
                                .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(0.055)))
                        }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : []).accessibilityIdentifier(
                            "module." + item.rawValue)
                    }
                }
            }
        }
    }
}

struct PilotPage: View {
    @ObservedObject var h: Hub
    @ObservedObject var p: PilotHistory
    @State private var restart: AppReading?
    @State private var proposed: Desk?
    var body: some View {
        Paper("Что делает автопилот", "sparkles") {
            Text(
                "Следит за нагрузкой, замечает рост памяти и сравнивает работу приложений до и после обновлений. После сна помогает разобраться с расходом батареи."
            )
            .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Что происходит автоматически") {
                Hint(
                    "При включённой истории и соответствующих модулях доступны последние 10 минут работы, ночной отчёт и сравнение версий. При подключении монитора MacSense может предложить сохранённое рабочее место. Перезапуск приложений и восстановление окон требуют подтверждения. Набор модулей меняется в настройках."
                )
            }
        }
        ModuleChooser(h: h, features: h.enabledPilot, selected: h.pilotTab)
        if h.enabledPilot.contains(h.pilotTab) {
            switch h.pilotTab {
            case .recorder: RecorderPanel(h: h, p: p)
            case .growth: growth
            case .updates: updates
            case .sleep: night
            case .workspace: desktops
            case .efficiency: economy
            case .chat: ChatPanel(h: h, p: p)
            default: EmptyView()
            }
        }
    }
    var night: some View {
        Paper("Ночной сон и заряд", "moon.stars") {
            let list = h.overnight
            Hint(
                "Показаны целиком завершённые периоды сна, из которых хотя бы пять минут пришлись на последнюю ночь с 22:00 до 09:00."
            )
            if let sleep = list.first {
                HStack(spacing: 10) {
                    Metric(
                        "Самый долгий сон", "\(Int(sleep.elapsed/3600)) ч \(Int(sleep.elapsed/60)%60) мин",
                        stamp(sleep.start.date), "moon")
                    Metric(
                        "Изменение заряда", sleep.loss.map { ($0 < 0 ? "+" : "") + String(-$0) + " п. п." } ?? dash,
                        "К моменту пробуждения", "battery.50percent")
                    Metric("Фоновые выходы", String(sleep.background.count), stamp(sleep.end.date), "sunrise")
                }
                if let a = sleep.start.charge, let b = sleep.end.charge {
                    RowInfo(
                        "Заряд до и после сна", stamp(sleep.start.date) + " → " + stamp(sleep.end.date),
                        "\(a) % → \(b) %", "bolt")
                }
                let reasons = Dictionary(grouping: sleep.background, by: \.reason)
                ForEach(
                    reasons.keys.sorted { (reasons[$0]?.count ?? 0) > (reasons[$1]?.count ?? 0) }.prefix(5), id: \.self
                ) { key in
                    RowInfo(key, "", String(reasons[key]?.count ?? 0), "clock")
                }
                if list.count > 1 {
                    ListLine()
                    Text("Другие периоды сна").font(.headline)
                    ForEach(list.dropFirst()) { s in
                        RowInfo(
                            stamp(s.start.date) + " → " + stamp(s.end.date), "Фоновых выходов \(s.background.count)",
                            s.loss.map { String(-$0) + " п. п." } ?? dash, "moon")
                    }
                }
            } else {
                Hint(h.readingSleep ? "Читаем журнал питания…" : "За эту ночь в журнале нет подходящих периодов сна.")
            }
            Hint(
                "Это разница между двумя показаниями macOS. Если был подключён адаптер, заряд мог увеличиться. Фоновые выходы сами по себе не означают неисправность."
            )
            HStack {
                Act("Обновить", "arrow.clockwise") { h.readSleep() }.disabled(h.readingSleep);
                Act("Все пробуждения", "clock") { h.page = .energy }
            }
        }
    }
    var growth: some View {
        Paper("Рост занятой памяти", "memorychip") {
            let visible = p.grows.filter { !p.ignored.contains($0.id) }
            if visible.isEmpty {
                Text(h.log.collect ? "Устойчивого роста пока не обнаружено" : "История приостановлена").font(.headline)
            }
            ForEach(visible) { row in
                RowInfo(
                    row.current.name,
                    bytes(row.initial) + " → " + bytes(row.current.memory) + " за \(Int(row.seconds/60)) мин",
                    "+" + bytes(row.delta), "chart.line.uptrend.xyaxis")
                HStack {
                    if row.current.bundle != "com.apple.finder" {
                        Act("Перезапустить", "arrow.clockwise") { restart = row.current }
                    }
                    Act("Процессы", "cpu") { h.page = .load }
                    Button("Игнорировать до выхода") { p.ignored.insert(row.id) }
                }
                ListLine()
            }
            if !p.ignored.isEmpty { Button("Показать скрытые приложения") { p.ignored = [] } }
            Hint(
                "Сравниваем основной процесс приложения в пределах двух часов. Нужно не менее четырёх замеров за 15 минут, рост от 256 МиБ и более 25 % с увеличением в большинстве интервалов. Кэш тоже занимает память, поэтому рост не доказывает утечку."
            )
            if let sample = h.log.samples.last, let apps = sample.apps, !apps.isEmpty {
                ListLine()
                Text("Последний замер • " + stamp(sample.date)).font(.headline)
                ForEach(apps.prefix(8), id: \.bundle) { app in
                    RowInfo(app.name, "", bytes(app.memory), "app")
                }
            }
        }.alert(
            "Перезапустить приложение?",
            isPresented: Binding(get: { restart != nil }, set: { if !$0 { restart = nil } }), presenting: restart
        ) { item in
            Button("Отмена", role: .cancel) {}
            Button("Перезапустить") { h.restart(item) }
        } message: { item in
            Text(
                "Сохраните изменения в «\(item.name)». MacSense запросит обычный выход и откроет приложение снова, только если оно завершилось."
            )
        }
    }
    var updates: some View {
        Paper("Что изменилось после обновления", "arrow.triangle.2.circlepath") {
            if p.updates.isEmpty {
                Hint(
                    "Для сравнения нужны замеры одного приложения в двух версиях. Откройте его до и после обновления и дайте MacSense собрать историю."
                )
            }
            ForEach(p.updates) { entry in
                RowInfo(
                    entry.name + " • " + entry.from + " → " + entry.to, "Новая версия замечена " + stamp(entry.date),
                    "", "app")
                if entry.old.count >= 3 && entry.new.count >= 3 {
                    RowInfo(
                        "Медиана CPU", "",
                        num(Diary.median(entry.old.map(\.cpu)) ?? 0) + " % → "
                            + num(Diary.median(entry.new.map(\.cpu)) ?? 0) + " %")
                    RowInfo(
                        "Медиана памяти", "",
                        bytes(Int64(Diary.median(entry.old.map { Double($0.memory) }) ?? 0)) + " → "
                            + bytes(Int64(Diary.median(entry.new.map { Double($0.memory) }) ?? 0)))
                }
                Hint("Замеров до обновления \(entry.old.count), после \(entry.new.count).")
                ListLine()
            }
            Hint(
                "Нужны три замера с каждой стороны. Сопоставляются до 36 наблюдений основного процесса до и после смены версии. Разная нагрузка или задачи тоже меняют результат."
            )
            Act("Журнал изменений", "clock") { h.page = .history }
        }
    }
    var desktops: some View {
        Paper("При подключении монитора", "display.2") {
            if let desk = p.scenario ?? ScreenMatch.best(h.log.desks, h.display),
                h.log.desks.contains(where: { $0.id == desk.id })
            {
                RowInfo(
                    "Подходит профиль «\(desk.name)»",
                    "Экранов \(desk.screens.count) • окон \(desk.windows.count) • программ \(desk.apps.count)", "",
                    "desktopcomputer")
                let names = desk.apps.map {
                    NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.deletingPathExtension()
                        .lastPathComponent ?? $0
                }
                Text(names.joined(separator: ", ")).textSelection(.enabled)
                Act("Применить профиль", "play", true) { proposed = desk }
            } else {
                Hint(
                    "Подключите внешний дисплей и сохраните профиль в «Рабочем месте». При повторном подключении MacSense предложит вернуть раскладку, звук и программы."
                )
            }
            Act("Рабочее место", "desktopcomputer") { h.page = .desk }
            Hint(
                "Нужны те же экраны и разрешения. Полноэкранные окна, закрытые документы и Spaces не восстанавливаются. Настройки меняются только с вашего подтверждения."
            )
        }.alert(
            "Применить профиль?", isPresented: Binding(get: { proposed != nil }, set: { if !$0 { proposed = nil } }),
            presenting: proposed
        ) { desk in
            Button("Отмена", role: .cancel) {}
            Button("Применить") { h.runProfile(desk) }
        } message: { desk in
            Text(
                "Профиль «\(desk.name)» изменит расположение экранов, доступные аудиомаршруты и окна. MacSense откроет отсутствующие приложения из показанного списка."
            )
        }
    }
    var economy: some View {
        Paper("Как продлить работу от батареи", "leaf") {
            let power = h.live.battery
            RowInfo(
                power?.state ?? "Нет данных о батарее",
                ProcessInfo.processInfo.isLowPowerModeEnabled
                    ? "Режим энергосбережения включён" : "Энергосбережение macOS выключено",
                power.map { "\($0.percent) %" } ?? dash, "bolt")
            if let top = h.live.tasks.first, top.cpu > 10 {
                RowInfo(
                    "Проверьте нагрузку", top.name + " использует " + num(top.cpu, 0) + " % одного ядра.", "", "cpu")
            }
            if !h.blockers.isEmpty {
                RowInfo("Могут задерживать сон", h.blockers.prefix(4).joined(separator: ", "), "", "moon")
            }
            if h.floating || p.quick {
                Hint("Закройте плавающую панель и выключите частые замеры в фоне, чтобы снизить активность MacSense.")
            }
            Hint(
                "Снизьте яркость экрана до комфортной и проверьте настройки энергосбережения. Сравните расход при похожих задачах."
            )
            HStack {
                Act("Настройки батареи", "gearshape") { openSettings("com.apple.Battery-Settings.extension") }
                Act("Сравнить расход", "bolt") { h.page = .energy }
                Act("Процессы", "cpu") { h.page = .load }
            }
        }
    }
}
struct RecorderPanel: View {
    @ObservedObject var h: Hub
    @ObservedObject var p: PilotHistory
    @State private var offset = 0.0
    var body: some View {
        let frames = p.current
        let index = max(0, frames.count - 1 - Int(offset))
        let frame = frames.indices.contains(index) ? frames[index] : nil
        Paper("Последние 10 минут", "waveform.path.ecg") {
            HStack {
                Status(p.frozen == nil ? (h.log.collect ? "Обновляется" : "Пауза") : "Зафиксировано", h.log.collect)
                Spacer()
                if p.frozen != nil {
                    Act("К текущим данным", "play") {
                        p.frozen = nil; offset = 0
                    }
                } else {
                    Act("Зафиксировать сбой", "pin", true) {
                        p.freeze(); offset = 0
                    }.disabled(frames.isEmpty)
                }
            }
            if let frame {
                ActivityPlot(points: frames.map(\.sample), key: \.cpu, maxY: 100)
                if frames.count > 1 {
                    Slider(
                        value: Binding(
                            get: { Double(max(0, frames.count - 1)) - min(offset, Double(max(0, frames.count - 1))) },
                            set: { new in
                                if p.frozen == nil { p.freeze() }
                                offset = max(0, Double(frames.count - 1) - new)
                            }), in: 0...Double(frames.count - 1), step: 1
                    ).accessibilityLabel("Замер во времени")
                }
                HStack {
                    Text(stamp(frame.id, "HH:mm:ss")).font(.headline).monospacedDigit()
                    Spacer()
                    Text("CPU " + (frame.sample.cpu.map { num($0) + " %" } ?? dash))
                    Text("•  Память " + (frame.sample.ram.map { num($0) + " ГБ" } ?? dash))
                }
                ForEach(frame.leaders.prefix(5)) { row in
                    RowInfo(row.name, "", num(row.cpu) + " % CPU   •   " + bytes(row.memory), "app")
                }
            }
            if h.log.collect {
                Toggle(
                    "Каждые 5 секунд и при скрытом окне",
                    isOn: Binding(
                        get: { p.quick },
                        set: {
                            p.quick = $0; h.schedule()
                        }))
            } else {
                Act("Настройки истории", "hand.raised") { h.page = .privacy }
            }
            Hint(
                "В памяти хранятся показатели и пять самых активных процессов. Экран и нажатия клавиш не записываются. В фоне интервал обычно около минуты. При зависании системы в замерах возможны пропуски."
            )
        }
    }
}
