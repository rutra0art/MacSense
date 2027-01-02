import AppKit
import SwiftUI
import UserNotifications

@main @MainActor
final class MacSenseApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSPopoverDelegate,
    UNUserNotificationCenterDelegate
{
    static var instance: MacSenseApp?
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--game-rescue" { PauseRescue.run(); return }
        let app = NSApplication.shared
        if !testing, let bundle = Bundle.main.bundleIdentifier,
            let old = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first(where: {
                $0.processIdentifier != getpid() && !$0.isTerminated
            })
        {
            if old.bundleURL?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL {
                old.activate(options: [.activateAllWindows])
                NSWorkspace.shared.openApplication(
                    at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
                return
            }
            app.setActivationPolicy(.regular)
            app.activate(ignoringOtherApps: true)
            let prompt = NSAlert()
            prompt.messageText = "Другая копия MacSense уже работает"
            prompt.informativeText =
                "Чтобы открыть версию 0.9.2, нужно завершить предыдущую копию. Журнал и профили останутся на этом Mac."
            prompt.addButton(withTitle: "Завершить и открыть 0.9.2")
            prompt.addButton(withTitle: "Отмена")
            guard prompt.runModal() == .alertFirstButtonReturn, old.terminate() else { return }
            let deadline = Date().addingTimeInterval(6)
            while !old.isTerminated && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
            guard old.isTerminated else {
                let info = NSAlert()
                info.messageText = "Предыдущая копия ещё работает"
                info.informativeText = "Завершите её через ⌘Q и откройте MacSense 0.9.2 снова."
                info.runModal()
                return
            }
        }
        let delegate = MacSenseApp()
        instance = delegate
        app.delegate = delegate
        app.setActivationPolicy(testing ? .accessory : .regular)
        app.run()
    }
    let h = Hub()
    var window: NSWindow!
    var status: NSStatusItem?
    var meter: NSPanel?
    private let compact = NSPopover()
    private let quickMenu = NSMenu()
    @objc func search() {
        show()
        h.overlay = .search
    }
    @objc func toggleWidget() {
        guard let button = status?.button else { return }
        if compact.isShown { compact.performClose(nil); return }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            quickMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 4), in: button)
            return
        }
        let view = CompactWidget(
            h: h,
            open: { [weak self] page in
                self?.h.page = page
                self?.show()
            },
            diagnose: { [weak self] in
                guard let self else { return }
                self.show()
                self.h.overlay = .guide(self.h.primarySymptom)
            })
        let vc = NSHostingController(rootView: view)
        compact.behavior = .transient
        compact.delegate = self
        compact.contentViewController = vc
        compact.contentSize = vc.view.fittingSize
        h.widgetOpen = true
        h.schedule()
        compact.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
    func popoverDidClose(_ notification: Notification) {
        h.widgetOpen = false
        h.schedule()
        compact.contentViewController = nil
    }
    func windowDidChangeOcclusionState(_ notification: Notification) { h.schedule() }
    func windowDidDeminiaturize(_ notification: Notification) { h.schedule() }
    var host: NSHostingView<MainView>!
    func applicationDidFinishLaunching(_ notification: Notification) {
        let rect = NSRect(x: 0, y: 0, width: 1152, height: 788)
        let w = NSWindow(
            contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
            defer: false)
        window = w
        w.isReleasedWhenClosed = false
        w.title = "MacSense"
        w.identifier = NSUserInterfaceItemIdentifier("MacSense.Main")
        w.delegate = self
        let view = NSHostingView(rootView: MainView(h: h))
        view.frame = rect
        host = view
        w.contentView = view
        w.contentMinSize = NSSize(width: 995, height: 685)
        w.setContentSize(rect.size)
        w.center()
        if testing {
            Task { @MainActor in await selfTest(self) }
            return
        }
        setupMenu()
        if !h.prefs.welcomed { h.overlay = .configure }
        w.setFrameAutosaveName("MacSense.Window")
        if let frame = NSScreen.main?.visibleFrame, w.frame.height > frame.height {
            w.setFrame(
                NSRect(
                    x: frame.minX + max(0, (frame.width - w.frame.width) / 2), y: frame.minY,
                    width: min(w.frame.width, frame.width), height: frame.height), display: false)
        }
        UNUserNotificationCenter.current().delegate = self
        h.start()
        if ProcessInfo.processInfo.arguments.contains("--show-display") {
            h.page = .screen
        } else if ProcessInfo.processInfo.arguments.contains("--scan-storage") {
            h.page = .files
            h.cleanup.fullScan(printSummary: true)
        }
        show()
    }
    @objc func show() {
        if compact.isShown { compact.performClose(nil) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc func check() {
        h.check()
        h.page = .overview
        show()
    }
    @objc func openPage(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String, let page = Page(rawValue: name) {
            h.page = page
            show()
        }
    }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func windowWillClose(_ notification: Notification) { h.vault.lock(); h.media.stop(); h.screens.pauseForSleep() }
    func windowDidMiniaturize(_ notification: Notification) { h.media.stop() }
    func applicationDidHide(_ notification: Notification) { h.vault.lock(); h.media.stop() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !testing
            && (h.vault.busy || h.bench.active != nil || h.programs.moving || h.finder.busy || h.filesLab.busy
                || h.hardware8.running != nil || h.media8.busy || h.cleanup.moving
                || (h.finder.photoBusy && h.finder.scan == nil))
        {
            show()
            h.toast("Завершается операция с файлами. Повторите выход после её окончания.")
            return .terminateCancel
        }
        if !testing && !h.media8.confirmReplace() { return .terminateCancel }
        if !testing && (h.studio.recording || h.studio.processing) {
            let alert = NSAlert()
            alert.messageText = "Дождаться завершения видео?"
            alert.informativeText = "При выходе запись или сжатие прервётся. Незавершённое видео может не сохраниться."
            alert.addButton(withTitle: "Продолжить работу")
            alert.addButton(withTitle: "Прервать и выйти")
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        h.gaming.shutdown()
        h.stop()
        if !testing {
            h.save()
            h.flush()
            h.releases8.finish()
        }
    }
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) { completionHandler([.banner]) }
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            self.h.page = .overview
            self.show()
        }
        completionHandler()
    }
    func setupMenu() {
        let main = NSMenu()
        func menu(_ t: String) -> NSMenu {
            let el = NSMenuItem()
            main.addItem(el)
            let sub = NSMenu(title: t)
            el.submenu = sub
            return sub
        }
        let app = menu("MacSense")
        app.addItem(
            withTitle: "О MacSense", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        app.addItem(withTitle: "Настройки…", action: #selector(configure), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Скрыть MacSense", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Завершить MacSense", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = menu("Файл")
        file.addItem(withTitle: "Команды и поиск…", action: #selector(search), keyEquivalent: "k").target = self
        file.addItem(withTitle: "Открыть окно", action: #selector(show), keyEquivalent: "o").target = self
        file.addItem(withTitle: "Проверить Mac", action: #selector(check), keyEquivalent: "r").target = self
        file.addItem(withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = menu("Правка")
        for (t, a, k) in [
            ("Отменить", "undo:", "z"), ("Вырезать", "cut:", "x"), ("Скопировать", "copy:", "c"),
            ("Вставить", "paste:", "v"), ("Выделить всё", "selectAll:", "a"),
        ] { edit.addItem(withTitle: t, action: NSSelectorFromString(a), keyEquivalent: k) }
        let nav = menu("Разделы")
        for (i, p) in Page.allCases.enumerated() {
            let row = nav.addItem(
                withTitle: p.rawValue, action: #selector(openPage(_:)), keyEquivalent: i < 9 ? String(i + 1) : "")
            row.representedObject = p.rawValue
            row.target = self
        }
        NSApp.mainMenu = main
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status = item
        let image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "MacSense")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "MacSense"
        quickMenu.delegate = self
        item.button?.target = self
        item.button?.action = #selector(toggleWidget)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.setAccessibilityIdentifier("macsense.status")
        menuNeedsUpdate(quickMenu)
    }
    @objc func toggleGaming() { h.gaming.toggle(h) }
    @objc func stopBrightness() { h.screens.boost.stop() }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let cpu = h.live.cpu.map { num($0, 0) + " %" } ?? dash
        let disk = h.live.disk.map { num($0.0, 0) + " ГБ" } ?? dash
        menu.addItem(withTitle: "CPU  \(cpu)    ·    Свободно  \(disk)", action: nil, keyEquivalent: "")
        if let b = h.live.battery {
            menu.addItem(withTitle: "\(b.state)   \(b.percent) %", action: nil, keyEquivalent: "")
        }
        if let w = h.warnings.first { menu.addItem(withTitle: w.title, action: nil, keyEquivalent: "") }
        menu.addItem(.separator())
        menu.addItem(withTitle: h.gaming.button, action: #selector(toggleGaming), keyEquivalent: "").target = self
        if h.screens.boost.active {
            menu.addItem(withTitle: "Остановить режим яркости", action: #selector(stopBrightness), keyEquivalent: "")
                .target = self
        }
        menu.addItem(withTitle: "Открыть MacSense", action: #selector(show), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Проверить Mac", action: #selector(check), keyEquivalent: "").target = self
        menu.addItem(
            withTitle: h.floating ? "Скрыть мини-монитор" : "Плавающий монитор", action: #selector(toggleMeter),
            keyEquivalent: ""
        ).target = self
        for p in [Page.center, .screen, .files, .pilot, .workshop, .devices, .meet, .energy, .history] {
            let item = menu.addItem(withTitle: p.rawValue, action: #selector(openPage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = p.rawValue
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Завершить MacSense", action: #selector(quit), keyEquivalent: "q").target = self
    }
}
