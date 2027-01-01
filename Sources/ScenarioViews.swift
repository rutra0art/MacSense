import SwiftUI
import AppKit
import ServiceManagement

struct ModesView: View {
    @ObservedObject var h: Hub
    @ObservedObject var r: ScenarioCenter
    @State private var mode = WorkMode.work
    @State private var ask = false
    @State private var restore = false
    var body: some View {
        if let plan = r.proposed, h.log.desks.contains(where: { $0.id == plan.id }) {
            Paper("Предложен профиль «\(plan.name)»", "display.2") {
                Text("Экраны \(plan.screens.count)  •  Окна \(plan.windows.count)  •  Программы \(plan.apps.count)")
                Text(plan.apps.joined(separator: " • ")).font(.caption).textSelection(.enabled)
                HStack {
                    Act("Восстановить", "arrow.clockwise", true) { restore = true }
                    Button("Пропустить") { r.proposed = nil }
                }
            }.alert("Применить профиль «\(plan.name)»?", isPresented: $restore) {
                Button("Отмена", role: .cancel) {}
                Button("Применить") {
                    h.runProfile(plan); r.proposed = nil
                }
            } message: {
                Text(
                    "Попробуем вернуть экраны, окна, звук и запустить отсутствующие приложения. Сохраните документы перед продолжением."
                )
            }
        }
        Paper("Режим MacSense", "circle.grid.2x2") {
            HStack {
                ForEach(WorkMode.allCases) { item in
                    Button {
                        mode = item
                    } label: {
                        VStack(spacing: 8) {
                            Image(systemName: item.icon).font(.title2); Text(item.rawValue).fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(
                            mode == item ? h.prefs.tint.solid.opacity(0.16) : .primary.opacity(0.04),
                            in: .rect(cornerRadius: 13)
                        )
                        .foregroundStyle(mode == item ? h.prefs.tint.solid : Color.primary)
                    }.buttonStyle(.plain)
                }
            }
            Text(mode.info).fixedSize(horizontal: false, vertical: true)
            Picker(
                "Предложить профиль",
                selection: Binding(
                    get: { h.plus.profiles[mode.rawValue] },
                    set: { id in
                        h.plus.profiles[mode.rawValue] = id; h.save()
                    })
            ) {
                Text("Без профиля").tag(UUID?.none)
                ForEach(h.log.desks) { Text($0.name).tag(Optional($0.id)) }
            }.frame(maxWidth: 430)
            HStack {
                Act("Включить", "play.fill", true) { ask = true }
                if let current = h.plus.mode {
                    Text("Сейчас • " + current.rawValue); Button("Завершить режим") { r.activate(nil, h) }
                }
            }
            Hint(
                "Режим меняет только MacSense. После завершения режима таймер можно остановить в «Утилитах». Выключенная запись буфера останется выключенной."
            )
        }.alert("Включить режим «\(mode.rawValue)»?", isPresented: $ask) {
            Button("Отмена", role: .cancel) {}
            Button("Включить") { r.activate(mode, h) }
        } message: {
            Text(mode.info)
        }
        Paper("После входа в систему", "arrow.clockwise") {
            if !h.log.desks.isEmpty {
                Picker(
                    "При запуске предлагать",
                    selection: Binding(
                        get: { h.plus.atLogin },
                        set: {
                            h.plus.atLogin = $0; h.save()
                        })
                ) {
                    Text("Не предлагать").tag(UUID?.none)
                    ForEach(h.log.desks) { Text($0.name).tag(Optional($0.id)) }
                }.frame(maxWidth: 440)
            }
            Hint(
                "Сохраните профиль рабочего места. Для предложения после перезагрузки включите запуск при входе и выберите профиль. Перед восстановлением MacSense покажет список программ."
            )
            HStack {
                Act("Профили", "desktopcomputer") { h.page = .desk }
                Button(r.login ? "Убрать из входа" : "Запускать при входе") { r.toggleLogin() }
                Button("Объекты входа") { SMAppService.openSystemSettingsLoginItems() }
            }
            if !r.last.isEmpty { Text(r.last).font(.callout) }
        }
    }
}
struct ScenarioView: View {
    @ObservedObject var h: Hub
    @ObservedObject var r: ScenarioCenter
    @State private var event = When4.ac
    @State private var action = Then4.timer
    @State private var uid = ""
    @State private var message = ""
    @State private var desk: UUID?
    @State private var show = false
    @State private var rule: Scenario?
    var ready: Bool {
        if event == .audio && action != .sound { return false }
        switch action {
        case .workspace: return desk != nil && h.prefs.has(.workspace)
        case .sound: return r.audio.contains { $0.uid == uid }
        case .notify: return !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: return true
        }
    }
    var body: some View {
        Paper("Новое правило", "plus.circle") {
            HStack {
                Picker("Если", selection: $event) { ForEach(When4.allCases) { Text($0.rawValue).tag($0) } }
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Picker("То", selection: $action) { ForEach(Then4.allCases) { Text($0.rawValue).tag($0) } }.disabled(
                    event == .audio)
            }.onChange(of: event) { if event == .audio { action = .sound } }
            if action == .sound {
                HStack {
                    Picker("Выход звука", selection: $uid) {
                        Text("Выберите устройство").tag("")
                        ForEach(r.audio) { Text($0.name).tag($0.uid) }
                    }
                    Button("Обновить") { r.audio = Routes4.outputs() }
                }.onAppear { if !testing { r.audio = Routes4.outputs() } }
                Hint(
                    "При совпадении условия MacSense изменит системный выход звука без повторного запроса. Для выбора устройство должно быть подключено."
                )
            }
            if action == .workspace {
                Picker("Профиль", selection: $desk) {
                    Text("Выберите профиль").tag(UUID?.none)
                    ForEach(h.log.desks) { Text($0.name).tag(Optional($0.id)) }
                }
                if h.log.desks.isEmpty || !h.prefs.has(.workspace) {
                    Hint("Создайте профиль рабочего места и включите модуль «Сценарии мониторов».")
                }
            }
            if action == .notify { TextField("Текст уведомления", text: $message).textFieldStyle(.roundedBorder) }
            if action == .organize || event == .download {
                Hint(
                    "Для этого правила включите наблюдение в «Загрузках» на время сеанса. Разбор подготовит план для первых 500 файлов. Перемещение нужно подтвердить."
                )
            }
            HStack {
                Act("Сохранить и включить", "plus", true) {
                    let name =
                        action == .sound
                        ? r.audio.first { $0.uid == uid }?.name
                        : action == .workspace ? h.log.desks.first { $0.id == desk }?.name : nil
                    rule = Scenario(
                        trigger: event, action: action,
                        uid: action == .sound ? uid : action == .workspace ? desk?.uuidString : nil,
                        label: name ?? (action == .notify ? String(message.prefix(180)) : ""))
                    show = true
                }.disabled(!ready || h.plus.ruleList.count >= 24)
                if r.canRevert { Button("Вернуть прежний звук") { r.undoSound(h) } }
            }
            Hint(
                "Сохранённые правила выполняются, пока открыт MacSense. Условия проверяются при обновлении показателей. Одно правило срабатывает не чаще раза в 20 секунд."
            )
            if !r.last.isEmpty { Text(r.last).font(.callout) }
        }.alert("Разрешить автоматическое действие?", isPresented: $show, presenting: rule) { item in
            Button("Отмена", role: .cancel) {}
            Button("Включить") {
                h.plus.ruleList.append(item); h.save()
            }
        } message: { item in
            Text(item.title + " " + item.label + "\nПравило останется включённым при следующих запусках.")
        }
        Paper("Мои правила", "bolt.horizontal") {
            if h.plus.ruleList.isEmpty {
                Hint("Нет активных правил. Можно, например, включать наушники при их подключении.")
            }
            ForEach(h.plus.ruleList) { row in
                HStack {
                    Toggle(
                        row.title,
                        isOn: Binding(
                            get: { h.plus.ruleList.first(where: { $0.id == row.id })?.enabled ?? false },
                            set: { on in
                                if let index = h.plus.ruleList.firstIndex(where: { $0.id == row.id }) {
                                    h.plus.ruleList[index].enabled = on; h.save()
                                }
                            }))
                    Spacer()
                    Text(row.label).lineLimit(1).foregroundStyle(.secondary)
                    Button("Удалить") {
                        h.plus.ruleList.removeAll { $0.id == row.id }; h.save()
                    }
                }
            }
        }
    }
}
