import AppKit
import SwiftUI
import IOKit.graphics
import CoreGraphics

struct PanelMode: Identifiable, Equatable {
    let id: Int32
    let width: Int
    let height: Int
    let pixelsX: Int
    let pixelsY: Int
    let hz: Double
    let native: Bool
    let standard: Bool
    var dimensions: String { "\(width) × \(height)" }
    var physical: String { "\(pixelsX) × \(pixelsY)" }
    var retina: Bool { pixelsX > width }
    var rate: String {
        if hz <= 0 { return "Авто" }
        return (abs(hz.rounded() - hz) < 0.001 ? num(hz, 0) : num(hz, 2)) + " Гц"
    }
    var key: String { dimensions + "•" + physical }
    var label: String { dimensions + " • " + (retina ? "HiDPI" : "1:1") + (native ? " • матрица" : "") }
    init(_ source: CGDisplayMode) {
        id = source.ioDisplayModeID
        width = source.width; height = source.height
        pixelsX = source.pixelWidth; pixelsY = source.pixelHeight
        hz = source.refreshRate
        standard = source.ioFlags & UInt32(kDisplayModeDefaultFlag) != 0
        native = source.ioFlags & UInt32(kDisplayModeNativeFlag) != 0
    }
    static func choices(_ display: UInt32) -> [CGDisplayMode] {
        let all =
            CGDisplayCopyAllDisplayModes(
                display, [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary)
            as? [CGDisplayMode] ?? []
        let plain = CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode] ?? []
        var ids = Set<Int32>()
        let list = (all + plain).filter { mode in
            mode.isUsableForDesktopGUI() && mode.width > 0 && mode.height > 0
                && mode.ioFlags & UInt32(kDisplayModeInterlacedFlag | kDisplayModeStretchedFlag) == 0
                && ids.insert(mode.ioDisplayModeID).inserted
        }
        return list.sorted { a, b in
            if (a.width < a.pixelWidth) != (b.width < b.pixelWidth) { return a.width < a.pixelWidth }
            if a.width != b.width { return a.width < b.width }
            if a.height != b.height { return a.height < b.height }
            return a.refreshRate < b.refreshRate
        }
    }
}
extension NSScreen {
    var msDisplayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 }
}
struct ScreenData: Identifiable {
    let id: UInt32
    let name: String
    let builtIn: Bool
    let main: Bool
    let mirrored: Bool
    let scale: Double
    let hertz: Int
    let gamut: String
    let potential: Double
    let size: CGSize
    let mode: PanelMode
    let choices: [PanelMode]
    let rotation: Double
    var native: PanelMode? { choices.filter(\.native).max { $0.pixelsX * $0.pixelsY < $1.pixelsX * $1.pixelsY } }
    var inches: Double? {
        guard size.width > 0, size.height > 0 else { return nil }
        return hypot(size.width, size.height) / 25.4
    }
    var ppi: String {
        guard let native, let inches, inches > 0 else { return dash }
        return num(hypot(Double(native.pixelsX), Double(native.pixelsY)) / inches, 0) + " ppi"
    }
    var rates: [PanelMode] {
        var seen = Set<String>()
        return choices.filter { seen.insert($0.key).inserted }
    }
    var title: String { builtIn ? "Встроенный дисплей" : name }
    var type: String {
        (main ? "Основной" : "Дополнительный") + (mirrored ? " • Дублирование" : "") + (mode.retina ? " • HiDPI" : "")
    }
    static func standardAir(_ id: UInt32) -> Bool {
        CGDisplayIsBuiltin(id) != 0 && ["Mac16,12", "Mac16,13"].contains(sysName("hw.model"))
    }
    var air: Bool { Self.standardAir(id) }
    @MainActor init?(_ screen: NSScreen) {
        guard let number = screen.msDisplayID, let active = CGDisplayCopyDisplayMode(number) else { return nil }
        id = number; name = screen.localizedName; mode = PanelMode(active)
        builtIn = CGDisplayIsBuiltin(number) != 0; main = CGDisplayIsMain(number) != 0
        mirrored = CGDisplayIsInMirrorSet(number) != 0
        scale = screen.backingScaleFactor; hertz = screen.maximumFramesPerSecond
        gamut = screen.colorSpace?.localizedName ?? dash
        potential = screen.maximumPotentialExtendedDynamicRangeColorComponentValue
        size = CGDisplayScreenSize(number); rotation = CGDisplayRotation(number)
        var list = PanelMode.choices(number).map(PanelMode.init)
        if !list.contains(where: { $0.id == active.ioDisplayModeID }) { list.insert(PanelMode(active), at: 0) }
        choices = list
    }
}
// Optional native brightness on displays for which macOS exports both accessors.
// Do not guess brightness or write if the getter fails.
@MainActor final class NativeLight {
    typealias Read = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    typealias Write = @convention(c) (UInt32, Float) -> Int32
    private let read: Read?
    private let write: Write?
    init() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        if let library = dlopen(path, RTLD_LOCAL | RTLD_LAZY), let get = dlsym(library, "DisplayServicesGetBrightness"),
            let set = dlsym(library, "DisplayServicesSetBrightness")
        {
            read = unsafeBitCast(get, to: Read.self)
            write = unsafeBitCast(set, to: Write.self)
        } else {
            read = nil; write = nil
        }
    }
    func value(_ id: UInt32) -> Double? {
        var current: Float = 0
        guard CGDisplayIsOnline(id) != 0, read?(id, &current) == 0, current.isFinite, (0...1).contains(current) else {
            return nil
        }
        return Double(current)
    }
    func apply(_ amount: Double, _ id: UInt32) -> Bool {
        guard !testing, amount.isFinite, value(id) != nil else { return false }
        return write?(id, Float(min(1, max(0.01, amount)))) == 0
    }
}
@MainActor final class DisplayDesk: ObservableObject {
    struct Approval: Identifiable {
        let id = UUID()
        let number: UInt32
        let previous: CGDisplayMode
        let applied: Int32
        let name: String
        let deadline: Date
    }
    let boost = BrightnessSession()
    var light: NativeLight { boost.light }
    @Published var screens: [ScreenData] = []
    @Published var selected: UInt32 = 0
    @Published var brightness: Double?
    @Published var modeID: Int32 = -1
    @Published var approval: Approval?
    @Published var feedback = ""
    @Published var headroom: Double = 1
    var pending: Task<Void, Never>?
    private var tokens = [NSObjectProtocol]()
    var current: ScreenData? { screens.first { $0.id == selected } }
    var target: PanelMode? { current?.choices.first { $0.id == modeID } }
    static func systemSettings() { if !testing { openSettings("com.apple.Displays-Settings.extension") } }
    func attach() {
        guard !testing else { return }
        let center = NSWorkspace.shared.notificationCenter
        for key in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            tokens.append(
                center.addObserver(forName: key, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.pauseForSleep() }
                })
        }
    }
    func select(_ id: UInt32) {
        guard approval == nil else { return }
        if selected != id { boost.stop(); feedback = ""; selected = id; modeID = -1 }
        refresh(reset: true)
    }
    func sample() {
        guard let screen = NSScreen.screens.first(where: { $0.msDisplayID == selected }) else { return }
        let available = Double(screen.maximumExtendedDynamicRangeColorComponentValue)
        if abs(headroom - available) > 0.001 { headroom = available }
        let now = light.value(selected)
        if brightness != now { brightness = now }
    }
    func setLight(_ value: Double) {
        if light.apply(value, selected) {
            brightness = value; feedback = ""
        } else {
            feedback = "macOS не приняла яркость. Проверьте системные настройки дисплея."; sample()
        }
    }
    func refresh(reset: Bool = false) {
        let prior = current?.mode.id
        screens = NSScreen.screens.compactMap(ScreenData.init)
        if let act = boost.display, !screens.contains(where: { $0.id == act }) { boost.stop("Дисплей отключён.") }
        if let prompt = approval, !screens.contains(where: { $0.id == prompt.number }) { finish(false) }
        if current == nil { selected = screens.first(where: { $0.builtIn })?.id ?? screens.first?.id ?? 0; modeID = -1 }
        if reset || target == nil || prior != current?.mode.id { modeID = current?.mode.id ?? -1 }
        sample()
    }
    func respondToDisplays() {
        guard !screens.isEmpty else { return }
        refresh()
    }
    func chooseSize(_ key: String) {
        guard let data = current else { return }
        let list = data.choices.filter { $0.key == key }
        let hz = target?.hz ?? data.mode.hz
        if let pick = list.min(by: { abs($0.hz - hz) < abs($1.hz - hz) }) { modeID = pick.id }
    }
    static func setMode(_ display: UInt32, _ mode: CGDisplayMode) -> Bool {
        guard !testing, CGDisplayIsOnline(display) != 0, CGDisplayIsInMirrorSet(display) == 0,
            mode.isUsableForDesktopGUI()
        else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        guard CGConfigureDisplayWithDisplayMode(config, display, mode, nil) == .success else {
            CGCancelDisplayConfiguration(config); return false
        }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }
    func applyMode() {
        guard !testing, approval == nil, let data = current, !data.mirrored,
            let prev = CGDisplayCopyDisplayMode(selected), prev.ioDisplayModeID == data.mode.id,
            let next = PanelMode.choices(selected).first(where: { $0.ioDisplayModeID == modeID }),
            next.ioDisplayModeID != prev.ioDisplayModeID
        else { feedback = "Конфигурация изменилась. Выберите режим снова."; refresh(reset: true); return }
        boost.stop()
        guard Self.setMode(selected, next) else {
            feedback = "macOS отклонила смену режима."; refresh(reset: true); return
        }
        let card = Approval(
            number: selected, previous: prev, applied: next.ioDisplayModeID,
            name: PanelMode(next).label + " • " + PanelMode(next).rate, deadline: Date().addingTimeInterval(15))
        approval = card
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            if self?.approval?.id == card.id { self?.finish(false) }
        }
        refresh(reset: true)
    }
    func finish(_ keep: Bool) {
        guard let card = approval else { return }
        pending?.cancel(); pending = nil; approval = nil
        if let active = CGDisplayCopyDisplayMode(card.number), active.ioDisplayModeID == card.applied {
            if keep {
                feedback = "Режим подтверждён до конца сеанса."
            } else {
                feedback =
                    Self.setMode(card.number, card.previous)
                    ? "Прежний режим восстановлен." : "Не удалось вернуть режим. Откройте настройки дисплеев macOS."
            }
        } else {
            feedback = "Конфигурация изменилась вне MacSense. Проверьте режим экрана."
        }
        refresh(reset: true)
    }
    func pauseForSleep() { boost.stop(); finish(false) }
    func shutdown() {
        pauseForSleep()
        for token in tokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        tokens = []
    }
}
