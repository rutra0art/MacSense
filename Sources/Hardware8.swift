import AppKit
import SwiftUI
import IOKit.ps

enum HardwareTab8: String, CaseIterable {
    case display = "Экран", storage = "Диск", power = "Зарядка и кабель", stress = "CPU и GPU", month = "За месяц"
}

struct PowerLink8: Sendable {
    let date = Date()
    var wattage: Double?
    var voltage: Double?
    var current: Double?
    var name: String?
    var ac = false
    var charging = false
    var batteryWatts: Double?
    var input: Double?
    var cable: String?

    static func parse(_ raw: [String: Any], adapter: [String: Any] = [:]) -> Self {
        var value = Self()
        guard raw["ExternalConnected"] as? Bool == true else { return value }
        value.ac = true
        value.charging = raw["IsCharging"] as? Bool == true
        let details = (raw["AdapterDetails"] as? [String: Any] ?? [:]).merging(adapter) { _, reported in reported }
        func number(_ entry: Any?, _ range: ClosedRange<Double>) -> Double? {
            guard let x = (entry as? NSNumber)?.doubleValue, range.contains(x) else { return nil }
            return x
        }
        func label(_ candidate: Any?) -> String? {
            guard let text = candidate as? String, !text.isEmpty else { return nil }
            return String(text.prefix(72))
        }
        value.wattage = number(details["Watts"], 1...500)
        value.voltage = number(details["Voltage"], 3000...50000).map { $0 / 1000 }
        value.current = number(details["Current"], 100...10000).map { $0 / 1000 }
        value.name = label(details["Name"]) ?? label(details["Description"])
        value.cable = label(details["CableName"]) ?? label(details["CableType"])
        if let mA = (raw["InstantAmperage"] as? NSNumber)?.int32Value, abs(Double(mA)) < 60_000,
            let mV = number(raw["Voltage"], 1...30000)
        {
            value.batteryWatts = Double(mA) * mV / 1_000_000
        }
        let telemetry = raw["PowerTelemetryData"] as? [String: Any]
        value.input = number(telemetry?["SystemPowerIn"], 1...500_000).map { $0 / 1000 }
        return value
    }

    static func read() -> Self? {
        guard let raw = services("AppleSmartBattery")?.first else { return nil }
        let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
        return parse(raw, adapter: adapter ?? [:])
    }
}

enum ScreenPattern8: String, CaseIterable {
    case white = "Белый", black = "Чёрный", red = "Красный", green = "Зелёный", blue = "Синий"
    case gray = "Серый", ramp = "Градиент"

    var tone: NSColor {
        switch self {
        case .black: .black
        case .white: .white
        case .green: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        case .red: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        case .blue: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        case .gray, .ramp: NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        }
    }

    func step(_ forward: Bool) -> Self {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 0
        return all[(index + (forward ? 1 : all.count - 1)) % all.count]
    }
}

@MainActor private final class PatternView8: NSView {
    var pattern = ScreenPattern8.white { didSet { needsDisplay = true } }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        pattern.tone.setFill()
        bounds.fill()
        if pattern == .ramp {
            NSGradient(starting: .black, ending: .white)?.draw(in: bounds, angle: 0)
        }
    }
}

@MainActor private final class PatternWindow8: NSWindow {
    let picture = PatternView8()
    var dismissed: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func resignKey() {
        super.resignKey()
        dismissed?()
    }
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            if event.isARepeat { return }
            if event.modifierFlags.contains(.command) { dismissed?(); return }
            switch event.keyCode {
            case 49, 124: picture.pattern = picture.pattern.step(true)
            case 123: picture.pattern = picture.pattern.step(false)
            default: dismissed?()
            }
        case .leftMouseDown: picture.pattern = picture.pattern.step(true)
        case .rightMouseDown: dismissed?()
        default: super.sendEvent(event)
        }
    }
}

@MainActor final class Hardware8: ObservableObject {
    @Published var tab = HardwareTab8.display
    @Published var pattern = ScreenPattern8.white
    @Published var screenID: CGDirectDisplayID?
    @Published private(set) var presenting = false
    @Published private(set) var running: Bench8?
    @Published private(set) var progress = 0.0
    @Published private(set) var stage = ""
    @Published private(set) var results = [Bench8: BenchResult8]()
    @Published private(set) var failure: String?
    @Published private(set) var failureTab: HardwareTab8?
    @Published var link: PowerLink8?
    @Published var reference: PowerLink8?
    private var window: PatternWindow8?
    private var expiry: Task<Void, Never>?
    private var worker: Task<BenchResult8, Error>?
    private var ticket: UUID?
    var busy: Bool { presenting || running != nil }

    func show(_ screen: NSScreen) {
        guard !testing, !busy else { return }
        let panel = PatternWindow8(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        panel.setFrame(screen.frame, display: false)
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .ignoresCycle]
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        panel.isOpaque = true
        panel.hasShadow = false
        panel.picture.pattern = pattern
        panel.contentView = panel.picture
        panel.dismissed = { [weak self] in self?.closePattern() }
        window = panel
        presenting = true
        panel.makeKeyAndOrderFront(nil)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            self?.closePattern()
        }
    }

    func closePattern() {
        expiry?.cancel()
        expiry = nil
        guard let window else { return }
        self.window = nil
        window.dismissed = nil
        pattern = window.picture.pattern
        window.orderOut(nil)
        presenting = false
    }

    func start(_ kind: Bench8) {
        guard !testing, !busy else { return }
        failure = nil
        failureTab = nil
        stage = "Подготовка…"
        progress = 0
        running = kind
        let id = UUID()
        ticket = id
        let notify: BenchRunner8.Update = { [weak self] amount, message in
            Task { @MainActor [weak self] in
                guard let self, self.ticket == id, worker?.isCancelled == false else { return }
                self.progress = amount
                self.stage = message
            }
        }
        let job = Task.detached(priority: .userInitiated) { try BenchRunner8.run(kind, update: notify) }
        worker = job
        Task { [weak self] in
            let outcome = await job.result
            guard let self, ticket == id else { return }
            self.worker = nil
            ticket = nil
            running = nil
            if job.isCancelled {
                failure = "Проверка отменена."
            } else {
                switch outcome {
                case .success(let value): results[kind] = value
                case .failure(let error): failure = error.localizedDescription
                }
            }
            if failure != nil { failureTab = kind == .storage ? .storage : .stress }
        }
    }

    func stop() {
        closePattern()
        if let worker {
            worker.cancel()
            stage = "Остановка…"
        }
    }
}
