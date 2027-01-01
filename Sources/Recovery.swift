import AppKit
import ApplicationServices
import SwiftUI

struct WakeInventory {
    let usb: [String]?
    let screens: [String]
    func missing(usb current: [String]?, screens now: [String]) -> [String] {
        let missingUSB = usb.flatMap { saved in current.map { missingDevices(saved, $0) } } ?? []
        return missingUSB + missingDevices(screens, now)
    }
}

struct Recovery {
    var source: Desk
    var audio = false
    var screens = false
    var windows = 0
    var canApply: Bool { audio || screens || windows > 0 }
    var summary: String {
        var items = [String]()
        if audio { items.append("звук") }
        if screens { items.append("расположение экранов") }
        if windows > 0 { items.append("окна (\(windows))") }
        return items.joined(separator: ", ")
    }
    static func compare(_ before: Desk, _ now: Desk) -> Self {
        let matched =
            before.screens.count == now.screens.count
            && before.screens.allSatisfy { screen in
                now.screens.contains {
                    $0.number == screen.number && $0.name == screen.name && $0.w == screen.w && $0.h == screen.h
                }
            }
        let audio =
            (before.inUID != nil && before.inUID != now.inUID) || (before.outUID != nil && before.outUID != now.outUID)
        let screens =
            before.screens.count > 1 && matched
            && before.screens.contains { a in
                now.screens.contains { b in b.number == a.number && (b.x != a.x || b.y != a.y) }
            }
        let changed = before.windows.filter { w in
            now.windows.contains { newer in
                newer.bundle == w.bundle && newer.index == w.index
                    && (abs(newer.x - w.x) > 2 || abs(newer.y - w.y) > 2 || abs(newer.w - w.w) > 2
                        || abs(newer.h - w.h) > 2)
            }
        }
        var plan = before
        plan.windows = matched ? changed : []
        if before.outUID == now.outUID { plan.outUID = nil }
        if before.inUID == now.inUID { plan.inUID = nil }
        return Self(source: plan, audio: audio, screens: screens, windows: plan.windows.count)
    }
    func apply() -> String {
        var lines: [String] = []
        if screens { lines.append(source.restoreScreens()) }
        if audio { lines.append(source.restoreAudio()) }
        if windows > 0 { lines.append(source.restoreWindows()) }
        return lines.joined(separator: " ")
    }
}
@MainActor extension Hub {
    var captureWindows: Bool { UserDefaults.standard.bool(forKey: "wakeWindows") && AXIsProcessTrusted() && !testing }
    func captureDesk(_ name: String, windows: Bool) -> Desk {
        Desk.capture(name, live.usb?.map(\.name) ?? [], withWindows: windows)
    }
    func prepareSleep() {
        vault.lock(); tracker.pause(); power.clearInterval()
        screens.pauseForSleep()
        wakeTask?.cancel()
        unresolvedWake = nil
        usbLoss = []
        checkingWake = false
        skipInterval = true
        media.stop()
        beforeSleep = (usbDevices() ?? live.usb)?.map(\.name)
        sleepDesk = captureDesk("Перед сном", windows: captureWindows)
        screenBefore = sleepDesk?.screens.map(\.name)
        recovery = nil; undoRecovery = nil; recoveryMessage = ""
        note("moon", "Mac перешёл в сон")
        save()
    }
    func didWake() {
        wakeTask?.cancel()
        rules.fire(.wake, self)
        awakeUntil = Date().addingTimeInterval(13)
        ticks = nil
        graph.removeAll()
        media.stop()
        afterSleep = "Ждём повторного подключения устройств…"
        wakeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self else { return }
            self.checkingWake = true
            self.check()
        }
    }
    func assessWake() {
        guard let before = sleepDesk else { return }
        let current = captureDesk("После сна", windows: !before.windows.isEmpty && captureWindows)
        let diff = Recovery.compare(before, current)
        if diff.canApply {
            recovery = diff
            note("arrow.uturn.backward", "После сна изменились настройки • " + diff.summary)
            if usbLoss.isEmpty { notify("Рабочее место изменилось", "Проверьте доступные действия в MacSense.") }
        }
    }
    func restore(_ undo: Bool) {
        guard !testing, let original = undo ? undoRecovery : recovery else { return }
        let now = captureDesk("До восстановления", windows: original.windows > 0 && captureWindows)
        var plan = Recovery.compare(original.source, now)
        plan.screens = plan.screens && original.screens
        guard plan.canApply else {
            if !undo { recovery = nil }
            recoveryMessage = "Изменений для восстановления не найдено. Проверьте подключения и разрешения."
            return
        }
        recoveryMessage = plan.apply()
        routes()
        let after = captureDesk("После восстановления", windows: plan.windows > 0 && captureWindows)
        let rollback = Recovery.compare(now, after)
        if !undo { undoRecovery = rollback.canApply ? rollback : nil } else { undoRecovery = nil }
        assessCurrent(after)
        note("arrow.uturn.backward", undo ? "Запрошена отмена восстановления" : "Запрошено восстановление после сна")
        save()
    }
    func assessCurrent(_ current: Desk) {
        guard let before = sleepDesk else { return }
        let diff = Recovery.compare(before, current)
        recovery = diff.canApply ? diff : nil
    }
    func forgetWindowSnapshot() {
        sleepDesk?.windows = []
        recovery?.windows = 0
        recovery?.source.windows = []
        undoRecovery?.windows = 0
        undoRecovery?.source.windows = []
    }
}
struct RecoveryControls: View {
    @ObservedObject var h: Hub
    @State private var confirm = false
    @State private var undo = false
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let plan = h.recovery, plan.canApply {
                Label("После сна изменились настройки", systemImage: "sunrise.fill").font(.headline)
                Text("Можно вернуть прежние настройки • " + plan.summary)
            }
            if !h.recoveryMessage.isEmpty { Hint(h.recoveryMessage) }
            HStack {
                if h.recovery?.canApply == true {
                    Act("Восстановить", "arrow.uturn.backward", true) {
                        undo = false; confirm = true
                    }
                    .accessibilityIdentifier("wake.restore")
                }
                if h.undoRecovery?.canApply == true {
                    Act("Вернуть как было", "arrow.uturn.forward") {
                        undo = true; confirm = true
                    }
                }
            }
        }.alert(undo ? "Отменить восстановление?" : "Вернуть настройки до сна?", isPresented: $confirm) {
            Button("Отмена", role: .cancel) {}
            Button("Применить") { h.restore(undo) }
        } message: {
            Text(
                "Изменятся только доступные параметры • " + ((undo ? h.undoRecovery : h.recovery)?.summary ?? "")
                    + ". Положение экранов действует до конца сеанса. Окна совпадают по приложению и порядку.")
        }
    }
}
