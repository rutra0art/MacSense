@preconcurrency import AVFoundation
import AppKit
import ApplicationServices
import CoreAudio
import FoundationModels
import Network
import SwiftUI

func openSettings(_ suffix: String) {
    if let url = URL(string: "x-apple.systempreferences:" + suffix), NSWorkspace.shared.open(url) { return }
    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
}
struct SoundRoute: Identifiable, Hashable {
    var id: AudioDeviceID
    var name: String
    var uid: String
    static var system: AudioObjectID { AudioObjectID(kAudioObjectSystemObject) }
    static func property(_ id: AudioObjectID, _ prop: AudioObjectPropertySelector, _ base: inout UInt32) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: prop, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &base) == noErr
    }
    static func string(_ id: AudioObjectID, _ prop: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: prop, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var s: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: s))
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &s) == noErr else { return nil }
        return s?.takeRetainedValue() as String?
    }
    static func info(_ id: UInt32) -> Self? {
        guard id != 0, let name = string(id, kAudioObjectPropertyName),
            let uid = string(id, kAudioDevicePropertyDeviceUID)
        else { return nil }
        return Self(id: id, name: name, uid: uid)
    }
    static func current(_ input: Bool) -> Self? {
        var id: UInt32 = 0
        guard
            property(
                system, input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
                &id)
        else { return nil }
        return info(id)
    }
    static func set(uid: String, input: Bool) -> Bool {
        if current(input)?.uid == uid { return true }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [UInt32](repeating: 0, count: Int(size) / 4)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr,
            var id = ids.first(where: { info($0)?.uid == uid })
        else { return false }
        addr.mSelector = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        return AudioObjectSetPropertyData(system, &addr, 0, nil, 4, &id) == noErr
    }
}
@MainActor final class MediaTest: ObservableObject {
    @Published var preview: AVCaptureSession?
    @Published var level: Double = 0
    @Published var mic = false
    @Published var error = ""
    @Published var starting = false
    private var engine: AVAudioEngine?
    private var generation = 0
    private let queue = DispatchQueue(label: "local.macsense.preview", qos: .userInitiated)
    func request(_ kind: AVMediaType) {
        guard !starting else { return }
        let n = generation
        error = ""
        starting = true
        Task { [weak self] in
            let yes = await AVCaptureDevice.requestAccess(for: kind)
            guard let self, self.generation == n else { return }
            self.starting = false
            guard yes else {
                self.error = "Доступ закрыт. Проверьте раздел «Приватность»."
                return
            }
            if kind == .video { self.camera() } else { self.microphone() }
        }
    }
    private func camera() {
        let n = generation
        starting = true
        queue.async { [weak self] in
            guard let self else { return }
            let session = AVCaptureSession()
            guard let cam = AVCaptureDevice.default(for: .video), let inp = try? AVCaptureDeviceInput(device: cam),
                session.canAddInput(inp)
            else {
                DispatchQueue.main.async {
                    if self.generation == n {
                        self.error = "Камера занята или не найдена."
                        self.starting = false
                    }
                }
                return
            }
            session.addInput(inp)
            session.startRunning()
            DispatchQueue.main.async {
                if self.generation != n {
                    self.queue.async { session.stopRunning() }
                    return
                }
                self.starting = false
                if session.isRunning { self.preview = session } else { self.error = "Не удалось начать просмотр." }
            }
        }
    }
    private func microphone() {
        let n = generation
        guard SoundRoute.current(true) != nil else {
            error = "Микрофон не найден."
            return
        }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            error = "Микрофон недоступен."
            return
        }
        node.installTap(onBus: 0, bufferSize: 2048, format: nil) { @Sendable [weak self] buffer, _ in
            guard let a = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += a[i] * a[i] }
            let db = 10 * log10(Double(sum) / Double(buffer.frameLength) + 1e-10)
            DispatchQueue.main.async { [weak self] in
                if let self, self.generation == n, self.mic { self.level = max(0, min(1, (db + 60) / 60)) }
            }
        }
        do {
            try engine.start()
            self.engine = engine
            mic = true
        } catch {
            node.removeTap(onBus: 0)
            self.error = "Не удалось открыть вход звука."
        }
    }
    func stopMic() {
        if let e = engine {
            e.inputNode.removeTap(onBus: 0)
            e.stop()
        }
        engine = nil
        mic = false
        level = 0
    }
    func stopVideo() {
        if let s = preview { queue.async { s.stopRunning() } }
        preview = nil
    }
    func stop() {
        generation += 1
        starting = false
        stopMic()
        stopVideo()
    }
}
struct Preview: NSViewRepresentable {
    let capture: AVCaptureSession
    final class Box: NSView {
        let video = AVCaptureVideoPreviewLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(video)
            video.videoGravity = .resizeAspectFill
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            video.frame = bounds
        }
    }
    func makeNSView(context: Context) -> Box {
        let b = Box(frame: .zero)
        b.video.session = capture
        return b
    }
    func updateNSView(_ v: Box, context: Context) { if v.video.session !== capture { v.video.session = capture } }
}
struct PingResult: Identifiable {
    var id: String
    var ms: Int?
    var info: String
    static func check(_ server: String) async -> Self {
        guard let u = URL(string: "https://" + server + "/") else {
            return .init(id: server, ms: nil, info: "Ошибка адреса")
        }
        let conf = URLSessionConfiguration.ephemeral
        conf.timeoutIntervalForResource = 8
        conf.timeoutIntervalForRequest = 6
        let session = URLSession(configuration: conf)
        defer { session.invalidateAndCancel() }
        var r = URLRequest(url: u)
        r.httpMethod = "HEAD"
        r.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let (_, res) = try await session.data(for: r)
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let status = (res as? HTTPURLResponse)?.statusCode ?? 0
            return Self(id: server, ms: ms, info: "HTTP \(status)")
        } catch {
            let code = (error as NSError).code
            let msg =
                [
                    NSURLErrorTimedOut: "Истекло время", NSURLErrorNotConnectedToInternet: "Нет подключения",
                    NSURLErrorCannotFindHost: "Имя не найдено", NSURLErrorDNSLookupFailed: "Ошибка DNS",
                    NSURLErrorSecureConnectionFailed: "Ошибка TLS",
                ][code] ?? "Код \(code)"
            return Self(id: server, ms: nil, info: msg)
        }
    }
}
struct SavedScreen: Codable {
    var number: UInt32
    var name: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    static func screens() -> [Self] {
        NSScreen.screens.compactMap { s in
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 else { return nil }
            let f = CGDisplayBounds(id)
            return Self(number: id, name: s.localizedName, x: f.minX, y: f.minY, w: f.width, h: f.height)
        }
    }
}
struct SavedWindow: Codable {
    var bundle: String
    var index: Int
    var x: Double
    var y: Double
    var w: Double
    var h: Double
}
struct Desk: Codable, Identifiable {
    var id = UUID()
    var name: String
    var screens: [SavedScreen]
    var outUID: String?
    var inUID: String?
    var windows: [SavedWindow]
    var apps: [String]
    var usb: [String]
    var date = Date()
    static func activeApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.processIdentifier != getpid()
                && !$0.isHidden
        }
    }
    static func appWindows(_ a: NSRunningApplication) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(a.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var data: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &data) == .success else { return [] }
        return (data as? [AXUIElement] ?? []).filter { w in
            var role: CFTypeRef?
            return AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &role) == .success
                && role as? String == kAXStandardWindowSubrole
        }
    }
    static func capture(_ name: String, _ usb: [String], withWindows: Bool) -> Self {
        let a = activeApps()
        var wins = [SavedWindow]()
        if withWindows && AXIsProcessTrusted() {
            for app in a {
                guard let bundle = app.bundleIdentifier else { continue }
                for (idx, el) in appWindows(app).enumerated() {
                    var p: CFTypeRef?
                    var s: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &p) == .success,
                        AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &s) == .success, let p, let s,
                        CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
                    else { continue }
                    var pt = CGPoint.zero
                    var size = CGSize.zero
                    guard AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &size)
                    else { continue }
                    wins.append(
                        SavedWindow(bundle: bundle, index: idx, x: pt.x, y: pt.y, w: size.width, h: size.height))
                }
            }
        }
        return Desk(
            name: name, screens: SavedScreen.screens(), outUID: SoundRoute.current(false)?.uid,
            inUID: SoundRoute.current(true)?.uid, windows: wins, apps: a.compactMap { $0.bundleIdentifier }.sorted(),
            usb: usb)
    }
    func restoreAudio() -> String {
        let ok = [
            outUID.map { SoundRoute.set(uid: $0, input: false) }, inUID.map { SoundRoute.set(uid: $0, input: true) },
        ].compactMap { $0 }
        return "Выбрано аудиоустройств: \(ok.filter{$0}.count) из \(ok.count). Отсутствующие пропущены."
    }
    func restoreWindows() -> String {
        guard AXIsProcessTrusted() else { return "Разрешите универсальный доступ и повторите." }
        let existing = SavedScreen.screens()
        var ok = 0
        let apps = Self.activeApps()
        for app in apps {
            let matches = windows.filter { $0.bundle == app.bundleIdentifier }
            if matches.isEmpty { continue }
            let list = Self.appWindows(app)
            for w in matches {
                guard list.indices.contains(w.index),
                    existing.contains(where: {
                        CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h).contains(
                            CGPoint(x: w.x + w.w / 2, y: w.y + 12))
                    })
                else { continue }
                var p = CGPoint(x: w.x, y: w.y)
                var s = CGSize(width: w.w, height: w.h)
                guard let value = AXValueCreate(.cgPoint, &p), let sz = AXValueCreate(.cgSize, &s) else { continue }
                let el = list[w.index]
                let pos = AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, value)
                let size = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, sz)
                if pos == .success && size == .success { ok += 1 }
            }
        }
        return "Окна перемещены: \(ok) из \(windows.count). Закрытые и недоступные окна пропущены."
    }
    func restoreScreens() -> String {
        let current = SavedScreen.screens()
        guard screens.count > 1, screens.count == current.count,
            screens.allSatisfy({ d in
                current.contains(where: { $0.number == d.number && $0.name == d.name && $0.w == d.w && $0.h == d.h })
                    && CGDisplayMirrorsDisplay(d.number) == kCGNullDirectDisplay
                    && CGDisplayIsInMirrorSet(d.number) == 0
            })
        else { return "Нужны те же экраны, разрешения и расширенный режим." }
        var cfg: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cfg) == .success, let cfg else {
            return "Не удалось открыть настройки экранов."
        }
        for s in screens {
            if CGConfigureDisplayOrigin(cfg, s.number, Int32(s.x), Int32(s.y)) != .success {
                CGCancelDisplayConfiguration(cfg)
                return "Настройка отменена."
            }
        }
        return CGCompleteDisplayConfiguration(cfg, .forSession) == .success
            ? "Расположение восстановлено для этого сеанса." : "Система отклонила изменения."
    }
}

enum Assistant {
    static var ready: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }
    static func status() -> String {
        switch SystemLanguageModel.default.availability {
        case .available:
            return SystemLanguageModel.default.supportsLocale(Locale(identifier: "ru"))
                ? "Модель Apple готова" : "Модель Apple · ответ на английском"
        case .unavailable(.appleIntelligenceNotEnabled): return "Apple Intelligence выключен"
        case .unavailable(.modelNotReady): return "Модель Apple ещё не загружена"
        default: return "Локальная модель Apple недоступна"
        }
    }
    static func interpret(_ readings: String) async throws -> String {
        let model = SystemLanguageModel.default
        let language = model.supportsLocale(Locale(identifier: "ru")) ? "Russian" : "English"
        let session = LanguageModelSession(
            model: model,
            instructions:
                "You help a Mac owner understand measurements. Respond in \(language) with at most three short plain sentences. Only use given values. Avoid claims of causality and diagnoses of hardware failure. Suggest one safe observation. Never give commands, changes, deletion or repair instructions."
        )
        let response = try await session.respond(
            to: "Explain these current readings. Unknown means missing data. " + readings)
        return response.content
    }
}
