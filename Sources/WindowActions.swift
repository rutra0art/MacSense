import AppKit
import SwiftUI
import Carbon.HIToolbox
import ApplicationServices

enum Snap: Int, CaseIterable, Identifiable {
    case left, right, full, undo
    var id: Int { rawValue }
    var key: Int { [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow][rawValue] }
    var name: String { ["Слева", "Справа", "Развернуть", "Вернуть"][rawValue] }
    var symbol: String {
        [
            "rectangle.lefthalf.filled", "rectangle.righthalf.filled", "arrow.up.left.and.arrow.down.right",
            "arrow.uturn.backward",
        ][rawValue]
    }
    var shortcut: String { ["⌃⌥←", "⌃⌥→", "⌃⌥↑", "⌃⌥↓"][rawValue] }
    func frame(_ box: CGRect) -> CGRect {
        let area = box.insetBy(dx: 6, dy: 6)
        if self == .left || self == .right {
            let w = floor((area.width - 6) / 2)
            return CGRect(x: self == .left ? area.minX : area.maxX - w, y: area.minY, width: w, height: area.height)
        }
        return area
    }
}
@MainActor final class WindowTiler: ObservableObject {
    weak var kit: UtilityKit?
    @Published var note = ""
    @Published var active = false
    private var keys = [EventHotKeyRef]()
    private var handler: EventHandlerRef?
    var previous: (AXUIElement, CGRect)?
    func disable() {
        for ref in keys { UnregisterEventHotKey(ref) }
        keys.removeAll()
        if let handler { RemoveEventHandler(handler); self.handler = nil }
        active = false
    }
    func enable() {
        guard !testing, AXIsProcessTrusted() else { note = "Нужен универсальный доступ."; return }
        disable()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var id = EventHotKeyID()
                let rc = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard rc == noErr, id.signature == 0x4D534E53, let cmd = Snap(rawValue: Int(id.id)) else {
                    return OSStatus(eventNotHandledErr)
                }
                Task { @MainActor in
                    guard let tiler = MacSenseApp.instance?.h.toolkit.tiles, tiler.active else { return }
                    tiler.kit?.rememberFront()
                    tiler.perform(cmd)
                }
                return noErr
            }, 1, &type, nil, &handler)
        guard status == noErr else { note = "Комбинации недоступны."; return }
        for cmd in Snap.allCases {
            var key: EventHotKeyRef?
            let rc = RegisterEventHotKey(
                UInt32(cmd.key), UInt32(controlKey | optionKey),
                EventHotKeyID(signature: 0x4D534E53, id: UInt32(cmd.rawValue)), GetApplicationEventTarget(), 0, &key)
            guard rc == noErr, let key else {
                disable(); note = "Комбинация \(cmd.shortcut) занята. Используйте кнопки."; return
            }
            keys.append(key)
        }
        active = true; note = "Сочетания работают до выключения или выхода из приложения."
    }
    private func move(_ target: AXUIElement, _ frame: CGRect) -> Bool {
        var pos = frame.origin
        var size = frame.size
        guard let p = AXValueCreate(.cgPoint, &pos), let s = AXValueCreate(.cgSize, &size) else { return false }
        let a = AXUIElementSetAttributeValue(target, kAXSizeAttribute as CFString, s)
        let b = AXUIElementSetAttributeValue(target, kAXPositionAttribute as CFString, p)
        return a == .success && b == .success
    }
    func perform(_ action: Snap) {
        guard !testing, AXIsProcessTrusted() else { note = "Разрешите универсальный доступ в настройках."; return }
        if action == .undo {
            guard let (win, old) = previous else { note = "Нет сохранённого положения."; return }
            if move(win, old) {
                previous = nil; note = "Положение восстановлено."
            } else {
                note = "Окно уже недоступно."
            }
            return
        }
        guard let app = kit?.front, !app.isTerminated, let win = Desk.appWindows(app).first,
            let primary = NSScreen.screens.first
        else { note = "Выберите обычное окно нужной программы и вернитесь сюда."; return }
        var origin: CFTypeRef?, dim: CFTypeRef?
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &origin) == .success,
            AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &dim) == .success,
            let origin, let dim, CFGetTypeID(origin) == AXValueGetTypeID(), CFGetTypeID(dim) == AXValueGetTypeID(),
            AXValueGetValue(origin as! AXValue, .cgPoint, &point), AXValueGetValue(dim as! AXValue, .cgSize, &size)
        else { note = "Координаты окна недоступны."; return }
        let frame = CGRect(origin: point, size: size)
        let center = CGPoint(x: frame.midX, y: primary.frame.maxY - frame.midY)
        let display = NSScreen.screens.first { $0.frame.contains(center) } ?? primary
        let box = display.visibleFrame
        let bounds = CGRect(x: box.minX, y: primary.frame.maxY - box.maxY, width: box.width, height: box.height)
        previous = (win, frame)
        note =
            move(win, action.frame(bounds))
            ? "Окно размещено." : "Программа ограничивает изменение окна. Доступна отмена."
    }
}
struct FloatingMeter: View {
    @ObservedObject var h: Hub
    var body: some View {
        VStack(spacing: 9) {
            HStack {
                BrandMark(size: 19)
                Text("MacSense").font(.headline)
                Spacer()
                Button {
                    MacSenseApp.instance?.show()
                } label: {
                    Image(systemName: "arrow.up.right.square")
                }.accessibilityLabel("Открыть")
                Button {
                    MacSenseApp.instance?.toggleMeter()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }.accessibilityLabel("Скрыть панель")
            }.buttonStyle(.plain)
            HStack {
                Label(h.live.cpu.map { num($0, 0) + " %" } ?? dash, systemImage: "cpu")
                Spacer()
                Label(h.live.mem.map { num($0) + " ГБ" } ?? dash, systemImage: "memorychip")
                if let b = h.live.battery { Spacer(); Label("\(b.percent) %", systemImage: "battery.75percent") }
            }.font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
        }.padding(13).frame(width: 268)
            .background {
                RoundedRectangle(cornerRadius: 17).fill(.regularMaterial).glassEffect(
                    .regular, in: .rect(cornerRadius: 17))
            }
    }
}
extension MacSenseApp {
    @objc func configure() { show(); h.overlay = .configure }
    @objc func toggleMeter() {
        guard !testing else { return }
        if let meter, meter.isVisible { meter.orderOut(nil); h.floating = false; h.schedule(); return }
        if meter == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 268, height: 78), styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.isMovableByWindowBackground = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = false; panel.backgroundColor = .clear
            panel.contentView = NSHostingView(rootView: FloatingMeter(h: h))
            if let frame = NSScreen.main?.visibleFrame {
                panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX - 290, y: frame.maxY - 20))
            }
            panel.setFrameAutosaveName("MacSense.Floating")
            meter = panel
        }
        meter?.orderFrontRegardless(); h.floating = true; h.schedule()
    }
    func refreshStatus() {
        guard let b = status?.button else { return }
        var values = [String]()
        if h.gaming.active { values.append("Игра") }
        if h.prefs.menuCPU, let cpu = h.live.cpu { values.append("CPU " + num(cpu, 0) + "%") }
        if h.prefs.menuRAM, let ram = h.live.mem { values.append(num(ram) + " ГБ") }
        if h.prefs.menuBattery, let power = h.live.battery { values.append("⚡︎\(power.percent)%") }
        if h.toolkit.focus.active {
            values.append(h.toolkit.focus.paused != nil ? "Ⅱ" : "◷ \(Int(ceil(h.toolkit.focus.remaining(Date())/60)))м")
        }
        let layout: NSControl.ImagePosition = values.isEmpty ? .imageOnly : .imageLeading
        let text = values.isEmpty ? "" : " " + values.joined(separator: "  ")
        if b.imagePosition != layout { b.imagePosition = layout }
        if b.title != text { b.title = text }
    }
}
