import AppKit
import Metal
import QuartzCore

struct DisplayRamp {
    let red: [Float]
    let green: [Float]
    let blue: [Float]
    var valid: Bool {
        guard red.count > 1, green.count == red.count, blue.count == red.count else { return false }
        return [red, green, blue].allSatisfy { channel in
            guard let peak = channel.last, peak > 0.15 else { return false }
            return channel.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.002 }
        }
    }
    static func read(_ screen: UInt32) -> Self? {
        let n = CGDisplayGammaTableCapacity(screen)
        guard n > 1, n <= 65536 else { return nil }
        var r = [Float](repeating: 0, count: Int(n)), g = r, b = r, used: UInt32 = 0
        guard CGGetDisplayTransferByTable(screen, n, &r, &g, &b, &used) == .success, used > 1, used <= n else {
            return nil
        }
        return Self(
            red: Array(r.prefix(Int(used))), green: Array(g.prefix(Int(used))), blue: Array(b.prefix(Int(used))))
    }
    func write(_ screen: UInt32) -> Bool {
        guard !testing, CGDisplayIsOnline(screen) != 0, red.count > 1, red.count == green.count, red.count == blue.count
        else { return false }
        return CGSetDisplayTransferByTable(screen, UInt32(red.count), red, green, blue) == .success
    }
    func scaled(_ factor: Float) -> Self {
        Self(red: red.map { $0 * factor }, green: green.map { $0 * factor }, blue: blue.map { $0 * factor })
    }
    /// Re-sample the original calibration through a monotonic curve. It keeps both
    /// endpoints, so brighter midtones never mean clipped whites or a raised black level.
    func lifted(_ amount: Double) -> Self {
        guard amount.isFinite, amount > 0, valid else { return self }
        let weight = 0.88 * min(1, amount)
        let end = red.count - 1
        func sample(_ channel: [Float]) -> [Float] {
            var mapped = channel
            for i in 1..<end {
                let x = Double(i) / Double(end)
                let pos = min(Double(end), Double(end) * (x + weight * x * (1 - x)))
                let lo = Int(pos)
                let hi = min(end, lo + 1)
                mapped[i] = channel[lo] + (channel[hi] - channel[lo]) * Float(pos - Double(lo))
            }
            return mapped
        }
        return Self(red: sample(red), green: sample(green), blue: sample(blue))
    }
    func close(to other: Self, tolerance: Float = 0.004) -> Bool {
        func same(_ a: [Float], _ b: [Float]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
        }
        return same(red, other.red) && same(green, other.green) && same(blue, other.blue)
    }
    static func multiplier(requested: Double, available: Double) -> Float {
        guard available.isFinite, requested.isFinite else { return 1 }
        return Float(min(1.6, max(1, min(available, requested))))
    }
}
@MainActor final class EDREmitter {
    let panel: NSPanel
    let layer: CAMetalLayer
    let queue: MTLCommandQueue
    init?(_ screen: NSScreen) {
        guard !testing, let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            return nil
        }
        self.queue = queue
        let box = NSRect(x: screen.frame.midX, y: screen.frame.minY + 3, width: 2, height: 2)
        panel = NSPanel(
            contentRect: box, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.level = .statusBar; panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false; panel.isOpaque = true
        panel.ignoresMouseEvents = true; panel.hasShadow = false; panel.backgroundColor = .black
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let surface = NSView(frame: NSRect(origin: .zero, size: box.size))
        let layer = CAMetalLayer()
        self.layer = layer
        layer.device = device; layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        layer.pixelFormat = .rgba16Float; layer.framebufferOnly = true
        layer.wantsExtendedDynamicRangeContent = true
        layer.contentsScale = screen.backingScaleFactor
        layer.frame = surface.bounds; layer.drawableSize = CGSize(width: 4, height: 4)
        surface.layer = layer; surface.wantsLayer = true; panel.contentView = surface
        panel.setFrame(box, display: true)
        panel.orderFrontRegardless()
    }
    static func encode(_ buffer: MTLCommandBuffer, _ texture: MTLTexture, level: Double) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(level, level, level, 1)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.endEncoding()
        return true
    }
    func draw() -> Bool {
        guard let target = layer.nextDrawable(), let command = queue.makeCommandBuffer(),
            Self.encode(command, target.texture, level: 1.75)
        else { return false }
        command.present(target)
        command.commit()
        return true
    }
    func close() { panel.orderOut(nil); panel.contentView = nil; panel.close() }
}
enum LightEffect: String, CaseIterable, Identifiable {
    case sunshine = "На солнце"
    case hdr = "Усиление HDR"
    case probe = "Проверка HDR"
    var id: Self { self }
    static func allowsHDR(standardAir: Bool, potential: Double, mirrored: Bool) -> Bool {
        !standardAir && !mirrored && potential.isFinite && potential > 1.01
    }
}
@MainActor final class BrightnessSession: ObservableObject {
    let light = NativeLight()
    @Published private(set) var display: UInt32?
    @Published private(set) var resultFor: UInt32?
    @Published private(set) var status = ""
    @Published private(set) var effect: LightEffect = .sunshine
    @Published var intensity = 1.25
    @Published var sunshine = 0.60
    @Published var minutes = 15
    @Published var maximizeLight = true
    @Published private(set) var deadline: Date?
    @Published private(set) var available: Double = 1
    @Published private(set) var confirmed = false
    private var applied: Float = 0
    private var peak: Double = 1
    private var startMode: Int32?
    private var original: DisplayRamp?
    private var written: DisplayRamp?
    private var oldLight: Double?
    private var surface: EDREmitter?
    private var job: Task<Void, Never>?
    private var fails = 0
    private var noReserve = 0
    private var step = 0
    private var token = UUID()
    var active: Bool { display != nil }

    nonisolated static func shouldReturnLight(previous: Double?, actual: Double?) -> Bool {
        guard let previous, let actual, previous.isFinite, actual.isFinite else { return false }
        return previous >= 0.01 && previous < 0.999 && actual >= 0.999 && actual <= 1
    }
    func request(_ id: UInt32, mode: LightEffect = .hdr) {
        guard !testing, !active else { return }
        resultFor = id
        guard let screen = NSScreen.screens.first(where: { $0.msDisplayID == id }),
            CGDisplayIsInMirrorSet(id) == 0, let current = CGDisplayCopyDisplayMode(id), CGDisplayIsAsleep(id) == 0
        else { status = "Дисплей недоступен. Проверьте подключение и дублирование экранов."; return }
        let potential = Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
        if mode == .hdr
            && !LightEffect.allowsHDR(standardAir: ScreenData.standardAir(id), potential: potential, mirrored: false)
        {
            status = "Усиление выше штатного максимума недоступно. Для осветления полутонов выберите «На солнце»."
            return
        }
        guard ProcessInfo.processInfo.thermalState.rawValue < 2 else { status = "Подождите, пока Mac остынет."; return }
        if mode != .probe {
            guard let table = DisplayRamp.read(id), table.valid else {
                status =
                    "Не удалось сохранить цветовую таблицу. Отключите другие программы коррекции экрана и повторите.";
                return
            }
            original = table
        }
        if mode != .sunshine {
            guard potential > 1.01, let emitter = EDREmitter(screen) else {
                original = nil; status = "Для этого экрана macOS не предоставила режим EDR."; return
            }
            surface = emitter
        }
        display = id; startMode = current.ioDisplayModeID
        effect = mode; confirmed = false; applied = mode == .hdr ? 1 : 0
        written = nil; fails = 0; noReserve = 0; step = 0; peak = 1
        available = screen.maximumExtendedDynamicRangeColorComponentValue
        let isProbe = mode == .probe
        let seconds = isProbe ? 8 : 60 * min(60, max(1, minutes))
        deadline = Date().addingTimeInterval(TimeInterval(seconds))
        status = mode == .sunshine ? "Настраиваем и проверяем полутона…" : "Проверяем фактический запас HDR…"
        if mode == .sunshine, maximizeLight, CGDisplayIsBuiltin(id) != 0, let previous = light.value(id),
            previous >= 0.01, previous < 0.999, light.apply(1, id)
        {
            oldLight = previous
        }
        let session = UUID()
        token = session
        job = Task { [weak self] in
            let limit = ContinuousClock.now.advanced(by: .seconds(seconds))
            while !Task.isCancelled {
                guard let self, self.token == session, self.display == id else { return }
                if ContinuousClock.now >= limit {
                    if isProbe { self.finishProbe(id) } else { self.stop("Время режима истекло.") }
                    return
                }
                guard let screen = NSScreen.screens.first(where: { $0.msDisplayID == id }), CGDisplayIsAsleep(id) == 0,
                    CGDisplayIsInMirrorSet(id) == 0, CGDisplayCopyDisplayMode(id)?.ioDisplayModeID == self.startMode
                else { self.stop("Режим дисплея изменился."); return }
                guard ProcessInfo.processInfo.thermalState.rawValue < 2 else {
                    self.stop("Режим остановлен из-за нагрева."); return
                }
                self.step += 1
                if mode == .sunshine { self.sunStep(id) } else { self.hdrStep(id, screen: screen) }
                if self.display == nil { return }
                let delay = mode == .sunshine ? (self.step <= 10 ? 90 : 220) : 300
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            }
        }
    }
    private func sunStep(_ id: UInt32) {
        if let actual = light.value(id), oldLight != nil, step > 10, actual < 0.999 {
            // The user, a sensor, or macOS changed the light. Do not overwrite that choice on exit.
            oldLight = nil
        }
        let target = Float(max(0.1, min(1, sunshine)))
        let next = min(target, applied + 0.12)
        guard let base = original else { stop("Нет сохранённого профиля."); return }
        if abs(applied - next) > 0.001 {
            guard replace(with: base.lifted(Double(next)), id: id) else { return }
            applied = next
            if abs(target - next) < 0.001 {
                confirmed = true
                status = "Полутона осветлены. Уровень белого сохранён."
            }
        } else if step % 5 == 0 {
            verifyCurrent(id)
        }
    }
    private func finishProbe(_ id: UInt32) {
        let maxText = num(peak, 2) + "×"
        let note: String
        if peak <= 1.015 {
            note = "При текущих настройках дополнительной яркости нет."
        } else if ScreenData.standardAir(id) {
            note = "Запас для HDR-видео не увеличивает максимальную яркость подсветки этого MacBook Air."
        } else {
            note = "Запас доступен для HDR. Достигнутый уровень зависит от экрана."
        }
        stop("За 8 секунд максимальный запас EDR составил " + maxText + ". " + note)
    }
    private func hdrStep(_ id: UInt32, screen: NSScreen) {
        guard surface?.draw() == true else {
            fails += 1
            if fails >= 4 { stop("Не удалось вывести HDR на выбранный дисплей.") }
            return
        }
        fails = 0
        let current = Double(screen.maximumExtendedDynamicRangeColorComponentValue)
        if current.isFinite, current >= 1 { peak = max(peak, current) }
        if abs(available - current) > 0.001 { available = current }
        guard effect == .hdr else { return }
        let limit = DisplayRamp.multiplier(requested: intensity, available: current)
        let factor = limit > 1.015 ? min(limit, applied + 0.065) : 1
        if factor <= 1 {
            noReserve += 1
            if noReserve >= 27 {
                stop("macOS не выделила дополнительную яркость. Можно использовать режим «На солнце»."); return
            }
        } else {
            noReserve = 0
        }
        guard abs(applied - factor) > 0.009 || (factor <= 1 && applied > 1) else {
            if step % 4 == 0 { verifyCurrent(id) }
            return
        }
        guard let base = original, replace(with: base.scaled(factor), id: id) else { return }
        applied = factor; confirmed = factor > 1.01
        status =
            confirmed
            ? "Применён коэффициент " + num(Double(factor), 2) + "×. Яркость в нитах зависит от дисплея."
            : "Ожидание доступного запаса HDR…"
    }
    private func verifyCurrent(_ id: UInt32) {
        guard let written else { return }
        guard let now = DisplayRamp.read(id) else { stop("Потерян доступ к цветовой таблице."); return }
        if !now.close(to: written) {
            self.written = nil; stop("Цветовая таблица изменилась вне MacSense. Режим остановлен.")
        }
    }
    private func replace(with next: DisplayRamp, id: UInt32) -> Bool {
        guard let base = original, let prior = DisplayRamp.read(id) else {
            stop("Не удалось прочитать цветовую таблицу."); return false
        }
        guard prior.close(to: written ?? base) else {
            written = nil; stop("Цветовая таблица изменилась вне MacSense. Режим остановлен."); return false
        }
        guard next.write(id) else { stop("macOS отклонила изменение яркости."); return false }
        guard let actual = DisplayRamp.read(id), next.close(to: actual, tolerance: 0.012),
            next.close(to: base) || !actual.close(to: base)
        else {
            let reset = restoreTable(base, id: id)
            written = nil
            stop(
                reset
                    ? "Дисплей ограничил усиление. Возвращены исходные значения."
                    : "Проверьте цветовой профиль в настройках дисплея.")
            return false
        }
        written = actual
        return true
    }
    private func restoreTable(_ table: DisplayRamp, id: UInt32) -> Bool {
        guard table.write(id), let restored = DisplayRamp.read(id) else { return false }
        return table.close(to: restored)
    }
    func stop(_ message: String = "Режим выключен.") {
        guard let display else { return }
        job?.cancel(); job = nil
        var result = message
        if let written, let original, CGDisplayIsOnline(display) != 0 {
            if let current = DisplayRamp.read(display), !current.close(to: written) {
                result = "Цветовой профиль изменён вне MacSense. Оставлены текущие настройки."
            } else if !restoreTable(original, id: display) {
                result = "Не удалось вернуть профиль. Проверьте настройки дисплея macOS."
            }
        }
        if let oldLight, Self.shouldReturnLight(previous: oldLight, actual: light.value(display)),
            !light.apply(oldLight, display)
        {
            result += " Верните прежнюю подсветку вручную."
        }
        surface?.close(); surface = nil
        self.display = nil; startMode = nil; original = nil; written = nil; applied = 0; deadline = nil
        oldLight = nil; confirmed = false
        status = result
    }
}
