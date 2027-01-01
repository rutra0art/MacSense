import SwiftUI
import Carbon.HIToolbox
import ApplicationServices

enum LayoutRepair8 {
    static let english = "qwertyuiop[]asdfghjkl;'zxcvbnm,." + "QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>"
    static let russian = "йцукенгшщзхъфывапролджэячсмитьбю" + "ЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЯЧСМИТЬБЮ"
    static func fix(_ text: String, toRU: Bool? = nil) -> String {
        let en = Set(english.filter(\.isLetter)), ru = Set(russian)
        let score = text.reduce(0) { $0 + (en.contains($1) ? 1 : ru.contains($1) ? -1 : 0) }
        let forward = toRU ?? (score >= 0)
        let map =
            forward
            ? Dictionary(uniqueKeysWithValues: zip(english, russian))
            : Dictionary(uniqueKeysWithValues: zip(russian, english))
        return String(text.map { map[$0] ?? $0 })
    }
    @MainActor static func selected() -> String {
        guard !testing, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
            let app = NSWorkspace.shared.frontmostApplication
        else { return "Проверьте универсальный доступ и поле ввода." }
        let target = AXUIElementCreateApplication(app.processIdentifier)
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, kAXFocusedUIElementAttribute as CFString, &object) == .success,
            let object, CFGetTypeID(object) == AXUIElementGetTypeID()
        else { return "Выделите фрагмент в редакторе." }
        let element = object as! AXUIElement
        func value(_ attribute: String) -> String? {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
            return raw as? String
        }
        let attr = kAXSelectedTextAttribute as String
        var writable = DarwinBoolean(false)
        guard let role = value(kAXRoleAttribute), [kAXTextFieldRole, kAXTextAreaRole].contains(role),
            value(kAXSubroleAttribute) != kAXSecureTextFieldSubrole,
            AXUIElementIsAttributeSettable(element, attr as CFString, &writable) == .success, writable.boolValue,
            let text = value(attr), !text.isEmpty, text.utf8.count <= 100_000
        else { return "Нет доступного выделения. Вставьте текст вручную в раздел «Клавиатура»." }
        let fixed = fix(text)
        guard text != fixed, !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication == app,
            value(attr) == text,
            AXUIElementSetAttributeValue(element, attr as CFString, fixed as CFString) == .success
        else { return "Заменить выделение не удалось." }
        return "Выделение исправлено."
    }
}
enum Action8: Int, CaseIterable, Identifiable {
    case fix, overview, load, files, tools
    var id: Int { rawValue }
    var name: String { ["Исправить выделение", "Обзор", "Нагрузка", "Хранилище", "Утилиты"][rawValue] }
}
struct Shortcut8: Identifiable {
    var id: Action8
    var mods: Int
    var key: Int
    var label: String { (Keys8.modifiers[mods] ?? "") + (Keys8.codes[key] ?? "—") }
}
@MainActor final class Keys8: ObservableObject {
    nonisolated static let codes = Dictionary(
        uniqueKeysWithValues: zip(
            [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6],
            Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init)))
    nonisolated static let modifiers = [
        controlKey | optionKey: "⌃⌥", cmdKey | shiftKey: "⇧⌘", cmdKey | optionKey: "⌥⌘",
        controlKey | optionKey | cmdKey: "⌃⌥⌘",
    ]
    static let special = [
        115: "Home", 119: "End", 116: "Page Up", 121: "Page Down", 123: "←", 124: "→", 125: "↓", 126: "↑", 122: "F1",
        120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11",
        111: "F12",
    ]
    @Published var note = ""
    @Published var active = [Shortcut8]()
    @Published var pairs = [Int: Int]()
    private var refs = [Action8: EventHotKeyRef]()
    private var handler: EventHandlerRef?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    func add(_ value: Shortcut8) {
        guard !testing, Self.codes[value.key] != nil, Self.modifiers[value.mods] != nil else { return }
        guard value.id != .fix || AXIsProcessTrusted() else {
            note = "Для замены выделенного текста нужен универсальный доступ."; return
        }
        guard refs[value.id] == nil else { note = "У действия уже есть сочетание. Сначала уберите его."; return }
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, _ in
                    var key = EventHotKeyID()
                    let result = GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                        MemoryLayout<EventHotKeyID>.size, nil, &key)
                    guard result == noErr, key.signature == 0x4D533038, let action = Action8(rawValue: Int(key.id))
                    else { return OSStatus(eventNotHandledErr) }
                    Task { @MainActor in
                        guard let app = MacSenseApp.instance, app.h.keys8.refs[action] != nil else { return }
                        if action == .fix {
                            let outcome = LayoutRepair8.selected(); app.h.keys8.note = outcome
                            if outcome != "Выделение исправлено." { NSSound.beep() }
                        } else {
                            app.h.page =
                                action == .load
                                ? .load : action == .files ? .files : action == .tools ? .workshop : .overview
                            app.show()
                        }
                    }
                    return noErr
                }, 1, &kind, nil, &handler)
            guard status == noErr else { note = "Не удалось подключить сочетания."; return }
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(value.key), UInt32(value.mods), EventHotKeyID(signature: 0x4D533038, id: UInt32(value.id.rawValue)),
            GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { note = "Сочетание занято или недоступно."; return }
        refs[value.id] = ref; active.append(value); note = "Сочетание работает до выхода из MacSense."
    }
    func remove(_ action: Action8) {
        if let ref = refs.removeValue(forKey: action) { UnregisterEventHotKey(ref) }
        active.removeAll { $0.id == action }; note = ""
    }
    func remap(_ from: Int, _ to: Int) {
        guard !testing, from != to, Self.special[from] != nil, Self.special[to] != nil, AXIsProcessTrusted() else {
            note = "Проверьте универсальный доступ и выбранные клавиши."; return
        }
        if tap == nil {
            let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
            let t = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                callback: { _, type, event, _ in
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        Task { @MainActor in MacSenseApp.instance?.h.keys8.disableMap() }
                    } else if (type == .keyDown || type == .keyUp) && !IsSecureEventInputEnabled() {
                        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
                        let key = MainActor.assumeIsolated { MacSenseApp.instance?.h.keys8.pairs[code] }
                        if let key { event.setIntegerValueField(.keyboardEventKeycode, value: Int64(key)) }
                    }
                    return Unmanaged.passUnretained(event)
                }, userInfo: nil)
            guard let t, let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0) else {
                note = "macOS не разрешила переназначение. Проверьте права приложения."; return
            }
            tap = t; source = src; CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
        }
        pairs[from] = to; note = "Переназначение действует до выхода."
    }
    func disableMap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil; tap = nil; pairs = [:]; note = ""
    }
    func stop() {
        for item in active { remove(item.id) }
        if let handler { RemoveEventHandler(handler); self.handler = nil }
        disableMap()
    }
}
struct KeyboardPanel8: View {
    @ObservedObject var h: Hub
    @ObservedObject var keys: Keys8
    @State private var input = ""
    @State private var direction = 0
    @State private var combo = Shortcut8(id: .fix, mods: controlKey | optionKey, key: 15)
    @State private var from = 115
    @State private var to = 123
    func menu(_ label: String, _ items: [Int: String], _ binding: Binding<Int>) -> some View {
        Picker(label, selection: binding) {
            ForEach(items.keys.sorted { (items[$0] ?? "") < (items[$1] ?? "") }, id: \.self) { key in
                Text(items[key] ?? "").tag(key)
            }
        }.fixedSize()
    }
    var body: some View {
        Paper("Исправление раскладки", "character.cursor.ibeam") {
            Picker("Направление", selection: $direction) {
                Text("Авто").tag(0); Text("EN → РУ").tag(1); Text("РУ → EN").tag(2)
            }.pickerStyle(.segmented)
            TextField("Например, ghbdtn", text: $input, axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
            let fixed = LayoutRepair8.fix(input, toRU: direction == 0 ? nil : direction == 1)
            HStack {
                Text(fixed.isEmpty ? "Здесь появится исправленный текст" : fixed).textSelection(.enabled).lineLimit(5)
                Spacer()
                Button("Скопировать") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(fixed, forType: .string)
                }.disabled(input.isEmpty)
                Button("Очистить") { input = "" }.disabled(input.isEmpty)
            }
        }
        Paper("Свои сочетания", "command") {
            Hint(
                "Для исправления выделите текст в редакторе и нажмите назначенные клавиши. Работает в доступных для редактирования полях. Ввод не записывается."
            )
            HStack {
                Picker("Действие", selection: $combo.id) { ForEach(Action8.allCases) { Text($0.name).tag($0) } }
                    .labelsHidden()
                menu("", Keys8.modifiers, $combo.mods); menu("", Keys8.codes, $combo.key)
                Act("Назначить", "plus", true) { keys.add(combo) }
            }
            ForEach(keys.active) { item in
                HStack {
                    RowInfo(item.id.name, "", item.label); Button("Убрать") { keys.remove(item.id) }
                }
            }
            if !keys.note.isEmpty { Text(keys.note).foregroundStyle(Color.accentMS) }
            Button("Универсальный доступ") { openSettings("com.apple.preference.security?Privacy_Accessibility") }
        }
        Paper("Переназначение клавиш", "keyboard") {
            Hint(
                "Меняет клавиши навигации и F1–F12 в системе до выхода из MacSense. Для F-клавиш может понадобиться Fn. В режиме защищённого ввода замены приостановлены."
            )
            HStack {
                menu("С", Keys8.special, $from); menu("на", Keys8.special, $to); Spacer()
                Button("Применить") { keys.remap(from, to) }.disabled(from == to)
                Button("Отключить все") { keys.disableMap() }.disabled(keys.pairs.isEmpty)
            }
            ForEach(keys.pairs.keys.sorted(), id: \.self) { code in
                HStack {
                    Text((Keys8.special[code] ?? dash) + " → " + (Keys8.special[keys.pairs[code] ?? -1] ?? dash));
                    Spacer()
                    Button("Убрать") {
                        keys.pairs[code] = nil; if keys.pairs.isEmpty { keys.disableMap() }
                    }
                }
            }
        }
    }
}
