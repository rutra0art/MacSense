import AppKit
import SwiftUI

struct Divider8Layout {
    var enabled = false
    var expanded = false
    var width: CGFloat = 320
    static let openWidth: CGFloat = 21
    static let range: ClosedRange<CGFloat> = 60...1800

    static func suggestedWidth(screen: CGFloat, rightArea: CGFloat?, markerEdge: CGFloat?) -> CGFloat {
        // macOS 27 can drop a status item that is itself too wide. Leave space for the system overflow button.
        let usable = rightArea.flatMap { $0 > 0 ? $0 : nil } ?? (screen * 0.65)
        let estimate = markerEdge.map { $0 - (screen - usable) - 48 } ?? (usable * 0.58)
        return min(range.upperBound, max(range.lowerBound, estimate.rounded(.down)))
    }

    mutating func toggle() {
        guard enabled else { return }
        expanded.toggle()
    }

    var length: CGFloat { enabled && expanded ? width : Self.openWidth }
}

@MainActor final class Controls8: NSObject, ObservableObject {
    @Published private(set) var snapshot: Mixer8Snapshot?
    @Published private(set) var notice = ""
    @Published private(set) var connecting: String?
    @Published private(set) var levels = [String: Int]()
    @Published private(set) var layout = Divider8Layout()
    private var sessions = [String: Mixer8Session]()
    private var previousLevels = [String: Int]()
    private var lastTicks = [String: (value: UInt64, time: ContinuousClock.Instant)]()
    private var visible = false
    private var monitor: Task<Void, Never>?
    private var launch: Task<Void, Never>?
    private var marker: NSStatusItem?
    private var arrow: NSStatusItem?
    private var widthChosen = false
    var busy: Bool { connecting != nil }
    var adaptive: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 }

    func display(_ value: Bool) {
        visible = value
        refresh()
    }

    func refresh() {
        monitor?.cancel()
        guard !testing, visible || !sessions.isEmpty else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                let latest = await Task.detached(priority: .utility) { Mixer8Snapshot.read() }.value
                guard !Task.isCancelled, let self else { return }
                self.accept(latest)
                if !self.visible && self.sessions.isEmpty { return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func accept(_ latest: Mixer8Snapshot) {
        if snapshot != latest { snapshot = latest }
        for (id, session) in sessions {
            let ticks = session.signal.ticks.load(ordering: .relaxed)
            if ticks != lastTicks[id]?.value { lastTicks[id] = (ticks, .now) }
            let idle = lastTicks[id]?.time.duration(to: .now) ?? .zero
            let reason: String
            if latest.output != session.route || !latest.apps.contains(session.app) {
                reason = "Изменился выход или поток приложения."
            } else if session.signal.invalid.load(ordering: .relaxed) || idle > .seconds(4) {
                reason = "Соединение с аудиоустройством прервалось."
            } else {
                continue
            }
            disconnect(id)
            notice = "\(reason) Для «\(session.app.name)» восстановлена обычная громкость."
        }
    }

    func connect(_ app: Mixer8App) {
        guard !testing, !busy, sessions[app.id] == nil, let output = snapshot?.output else { return }
        connecting = app.id
        notice = ""
        launch = Task { [weak self] in
            do {
                let stream = try await Mixer8Session.start(app, route: output)
                guard !Task.isCancelled, let self else { return }
                self.sessions[app.id] = stream
                self.levels[app.id] = 100
            } catch {
                guard !Task.isCancelled else { return }
                self?.notice = error.localizedDescription
            }
            self?.connecting = nil
            self?.refresh()
        }
    }

    func set(_ id: String, _ percent: Int) {
        guard let session = sessions[id] else { return }
        let value = min(100, max(0, percent))
        if value > 0 { previousLevels[id] = value }
        session.signal.set(Double(value))
        levels[id] = value
    }

    func mute(_ id: String) {
        set(id, levels[id] == 0 ? (previousLevels[id] ?? 100) : 0)
    }

    func disconnect(_ id: String) {
        sessions.removeValue(forKey: id)
        lastTicks.removeValue(forKey: id)
        previousLevels.removeValue(forKey: id)
        levels.removeValue(forKey: id)
        notice = ""
    }

    func cancelConnection() {
        launch?.cancel()
        launch = nil
        connecting = nil
    }

    func resetAudio() {
        cancelConnection()
        for id in Array(sessions.keys) { disconnect(id) }
        notice = ""
    }

    func enableDivider() {
        guard !testing, !layout.enabled else { return }
        let bar = NSStatusBar.system
        let arrow = bar.statusItem(withLength: NSStatusItem.squareLength)
        arrow.autosaveName = "MacSense.Controls8.Arrow"
        arrow.button?.target = self
        arrow.button?.action = #selector(toggleDivider)
        arrow.isVisible = true
        let marker = bar.statusItem(withLength: Divider8Layout.openWidth)
        marker.autosaveName = "MacSense.Controls8.Divider"
        marker.button?.target = self
        marker.button?.action = #selector(toggleDivider)
        marker.isVisible = true
        self.arrow = arrow
        self.marker = marker
        layout.enabled = true
        layout.width = adaptive ? suggestedWidth() : 10000
        drawDivider()
    }

    private func suggestedWidth() -> CGFloat {
        guard let screen = marker?.button?.window?.screen ?? NSScreen.main else { return 320 }
        let area = screen.auxiliaryTopRightArea
        var edge: CGFloat?
        if let frame = marker?.button?.window?.frame, frame.width < 70, frame.maxX > screen.frame.midX {
            edge = frame.maxX - screen.frame.minX
        }
        return Divider8Layout.suggestedWidth(screen: screen.frame.width, rightArea: area?.width, markerEdge: edge)
    }

    @objc func toggleDivider() {
        guard layout.enabled else { return }
        if adaptive && !layout.expanded && !widthChosen { layout.width = suggestedWidth() }
        layout.toggle()
        drawDivider()
    }

    func setWidth(_ new: CGFloat) {
        let limits = Divider8Layout.range
        guard layout.enabled, adaptive, limits.contains(new) else { return }
        widthChosen = true
        layout.width = new
        marker?.length = layout.length
    }

    private func drawDivider() {
        let folded = layout.expanded
        let label = folded ? "Вернуть значки в строку меню" : "Свернуть значки слева от разделителя"
        let image = NSImage(
            systemSymbolName: folded ? "chevron.left" : "chevron.right", accessibilityDescription: label)
        image?.isTemplate = true
        arrow?.button?.image = image
        arrow?.button?.toolTip = label
        marker?.button?.title = folded ? "" : "│"
        marker?.button?.toolTip = folded ? label : "Переместите разделитель, удерживая ⌘"
        marker?.length = layout.length
    }

    func removeDivider() {
        guard layout.enabled else { return }
        if let marker {
            marker.length = Divider8Layout.openWidth
            NSStatusBar.system.removeStatusItem(marker)
        }
        if let arrow { NSStatusBar.system.removeStatusItem(arrow) }
        marker = nil
        arrow = nil
        widthChosen = false
        layout = Divider8Layout()
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        visible = false
        resetAudio()
        removeDivider()
    }
}

struct Controls8Panel: View {
    @ObservedObject var h: Hub
    @ObservedObject var lab: Controls8

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            mixer
            menuBar
        }.onChange(of: h.mainVisible, initial: true) { lab.display(h.mainVisible) }
            .onDisappear { lab.display(false) }
    }

    private var mixer: some View {
        Paper("Громкость приложений", "slider.horizontal.3") {
            HStack {
                Label(lab.snapshot?.output?.name ?? "Выход звука", systemImage: "hifispeaker.2")
                    .lineLimit(1).font(.headline)
                Spacer()
                if lab.busy || !lab.levels.isEmpty {
                    Act("Сбросить всё", "arrow.uturn.backward") { lab.resetAudio() }
                }
                Act("Обновить", "arrow.clockwise") { lab.refresh() }
            }
            if let snapshot = lab.snapshot {
                if let issue = snapshot.issue {
                    Hint(issue)
                    Act("Настройки звука", "gearshape") { openSettings("com.apple.Sound-Settings.extension") }
                } else {
                    if snapshot.apps.isEmpty {
                        RowInfo(
                            "Включите музыку или видео",
                            "Здесь появятся приложения, чей аудиопоток MacSense сможет определить.", "", "music.note"
                        )
                    } else {
                        ForEach(snapshot.apps) { app in
                            ListLine()
                            source(app)
                        }
                    }
                    Hint(
                        "«Подключить» запрашивает у macOS доступ к системному звуку. Обрабатывается только звук выбранного приложения. Экран и микрофон не используются, аудио не сохраняется."
                    )
                    Hint(
                        "100 % — исходная громкость. При остановке потока, смене выхода или выходе из MacSense регулировка сбрасывается."
                    )
                }
            } else {
                ProgressView().controlSize(.small)
            }
            if !lab.notice.isEmpty {
                Hint(lab.notice)
                Act("Настройки доступа", "lock.shield") { openSettings("com.apple.settings.PrivacySecurity.extension") }
            }
        }
    }

    private func source(_ app: Mixer8App) -> some View {
        HStack(spacing: 10) {
            AppBadge8(h: h, url: app.url, size: 31)
            Text(app.name).font(.headline).lineLimit(1).truncationMode(.middle).help(app.url.path)
            Spacer(minLength: 4)
            if let level = lab.levels[app.id] {
                Button {
                    lab.mute(app.id)
                } label: {
                    Image(systemName: level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 20)
                }.buttonStyle(.plain).accessibilityLabel(level == 0 ? "Вернуть звук" : "Выключить звук")
                Slider(
                    value: Binding(
                        get: { Double(lab.levels[app.id] ?? 100) },
                        set: { lab.set(app.id, Int($0.rounded())) }), in: 0...100, step: 1
                )
                .frame(minWidth: 85, idealWidth: 165, maxWidth: 250)
                .accessibilityLabel("Громкость \(app.name)").accessibilityValue("\(level) %")
                Text("\(level) %").monospacedDigit().frame(width: 52, alignment: .trailing)
                Act("Сбросить") { lab.disconnect(app.id) }
            } else if lab.connecting == app.id {
                ProgressView().controlSize(.small)
                Act("Отменить") { lab.cancelConnection() }
            } else {
                Act("Подключить", "slider.horizontal.3") { lab.connect(app) }.disabled(lab.busy)
            }
        }
    }

    private var menuBar: some View {
        Paper("Значки в строке меню", "menubar.rectangle") {
            Hint(
                "Удерживая ⌘, перетащите редко используемые значки влево от черты │. Оставьте стрелку справа. Нажмите на неё, чтобы свернуть или вернуть значки."
            )
            if lab.layout.enabled {
                HStack {
                    Act(
                        lab.layout.expanded ? "Вернуть значки" : "Свернуть слева",
                        lab.layout.expanded ? "chevron.left" : "chevron.right", true
                    ) { lab.toggleDivider() }
                    Act("Убрать разделитель", "xmark") { lab.removeDivider() }
                }
                if lab.adaptive {
                    HStack {
                        Text("Ширина разделителя")
                        Slider(
                            value: Binding(get: { lab.layout.width }, set: { lab.setWidth($0) }),
                            in: Divider8Layout.range, step: 5)
                        Text("\(Int(lab.layout.width)) пт").monospacedDigit().frame(width: 72)
                    }
                    Hint(
                        "На macOS 27 значки переходят в системное меню по мере заполнения строки. Если они остаются на месте, отрегулируйте ширину. Слишком широкий разделитель macOS может убрать."
                    )
                }
            } else {
                Act("Добавить разделитель", "plus", true) { lab.enableDivider() }
            }
            Hint(
                "Разделитель работает до выхода из MacSense. Постоянную видимость значков можно изменить в настройках macOS."
            )
            Button("Настройки строки меню…") { openSettings("com.apple.ControlCenter-Settings.extension") }
        }
    }
}
