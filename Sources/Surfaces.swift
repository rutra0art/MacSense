import SwiftUI
import AppKit
import CoreSpotlight
import UniformTypeIdentifiers

enum PanelKind: String, Codable, Identifiable, CaseIterable {
    case notch = "Панель у выреза", dock = "Док быстрых действий", system = "Виджет нагрузки", focus = "Виджет фокуса"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .notch: "macbook";
        case .dock: "dock.rectangle";
        case .system: "gauge.with.dots.needle.67percent";
        case .focus: "timer"
        }
    }
    var desktop: Bool { self == .focus || self == .system }
}
@MainActor final class PanelGroup: ObservableObject {
    private var panels = [PanelKind: NSPanel]()
    @Published var open = false
    @Published var message = ""
    @Published var indexing = false
    func restore(_ h: Hub) {
        guard !testing else { return }
        hideAll()
        if h.plus.has(.panels), h.plus.mode != .show { for option in h.plus.panels { present(option, h) } }
    }
    func hideAll() {
        for panel in panels.values { panel.orderOut(nil); panel.contentView = nil }
        panels.removeAll(); open = false
    }
    func toggle(_ key: PanelKind, _ on: Bool, _ h: Hub) {
        guard !testing else { return }
        if on {
            h.plus.panels.insert(key); present(key, h)
        } else {
            h.plus.panels.remove(key); panels.removeValue(forKey: key)?.orderOut(nil)
        }
        h.save()
    }
    func present(_ key: PanelKind, _ h: Hub) {
        guard !testing, h.plus.mode != .show else { return }
        panels[key]?.orderOut(nil)
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.isOpaque = false; panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isMovableByWindowBackground = key != .notch
        panel.level =
            key.desktop ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1) : .floating
        panel.title = key.rawValue
        panel.identifier = NSUserInterfaceItemIdentifier("panel." + String(describing: key))
        panel.contentView = NSHostingView(rootView: OuterPanel(h: h, panels: self, kit: h.toolkit, kind: key))
        panels[key] = panel
        position(key, h)
        panel.orderFrontRegardless()
    }
    func position(_ key: PanelKind, _ h: Hub) {
        guard let panel = panels[key],
            let screen = (key == .notch ? NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) : nil)
                ?? NSScreen.main
        else { return }
        let f = screen.visibleFrame
        let box: NSRect
        switch key {
        case .notch:
            let size = open ? NSSize(width: 348, height: 125) : NSSize(width: 226, height: 34)
            box = NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height, width: size.width, height: size.height)
        case .dock:
            let width = CGFloat(60 + 46 * h.plus.dock.count)
            box = NSRect(x: f.midX - width / 2, y: f.minY + 14, width: width, height: 60)
        case .focus, .system:
            box = NSRect(x: f.minX + 22, y: f.maxY - (key == .system ? 155 : 299), width: 250, height: 128)
        }
        panel.setFrame(box, display: true, animate: false)
    }
    func reposition(_ h: Hub) { for key in panels.keys { position(key, h) } }
    func spotlight(_ h: Hub, on: Bool) {
        guard !testing, !indexing else { return }
        guard CSSearchableIndex.isIndexingAvailable() else { message = "Индекс Spotlight недоступен."; return }
        indexing = true
        let index = CSSearchableIndex.default()
        let done: @Sendable (Error?) -> Void = { [weak h, weak self] error in
            let success = error == nil
            Task { @MainActor in
                guard let self, let h else { return }
                self.indexing = false
                if success {
                    h.plus.spotlight = on; h.save();
                    self.message =
                        on
                        ? "Команды переданы Spotlight. Для появления в поиске может потребоваться время."
                        : "Команды удалены из индекса."
                } else {
                    self.message = "Не удалось обновить индекс Spotlight. Проверьте системные настройки."
                }
            }
        }
        if !on {
            index.deleteSearchableItems(withDomainIdentifiers: ["local.macsense.commands"], completionHandler: done);
            return
        }
        let entries = ShortAction.allCases.map { action in
            let attributes = CSSearchableItemAttributeSet(contentType: .text)
            attributes.title = "MacSense • " + action.title
            attributes.contentDescription = action.title + " в MacSense"
            attributes.keywords = ["MacSense"] + action.words.components(separatedBy: " ")
            let entry = CSSearchableItem(
                uniqueIdentifier: "local.macsense.commands." + action.id, domainIdentifier: "local.macsense.commands",
                attributeSet: attributes)
            entry.expirationDate = .distantFuture
            return entry
        }
        index.indexSearchableItems(entries, completionHandler: done)
    }
    static func route(_ id: String) -> ShortAction? {
        let prefix = "local.macsense.commands."
        guard id.hasPrefix(prefix) else { return nil }
        return ShortAction(rawValue: String(id.dropFirst(prefix.count)))
    }
}
extension MacSenseApp {
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        for action in h.plus.dock {
            let item = menu.addItem(withTitle: action.title, action: #selector(useShortcut(_:)), keyEquivalent: "")
            item.representedObject = action.id; item.target = self
        }
        menu.addItem(withTitle: "Команды MacSense…", action: #selector(search), keyEquivalent: "").target = self
        return menu
    }
    @objc func useShortcut(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let action = ShortAction(rawValue: key) else { return }
        performShort(action)
    }
    func performShort(_ action: ShortAction) {
        if action != .overlay { show() }
        h.execute(action)
    }
    func application(
        _ application: NSApplication, continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard h.plus.spotlight, userActivity.activityType == CSSearchableItemActionType,
            let id = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
            let action = PanelGroup.route(id)
        else { return false }
        Task { @MainActor in self.performShort(action) }
        return true
    }
}
struct OuterPanel: View {
    @ObservedObject var h: Hub
    @ObservedObject var panels: PanelGroup
    @ObservedObject var kit: UtilityKit
    let kind: PanelKind
    @State private var hovered: ShortAction?
    @Environment(\.colorScheme) var scheme
    var ink: Color { scheme == .dark ? .cyan : h.prefs.tint.solid }
    var cpu: String { h.live.cpu.map { num($0, 0) + " %" } ?? dash }
    var memory: String { h.live.mem.map { num($0) + " ГБ" } ?? dash }
    var charge: String { h.live.battery.map { String($0.percent) + " %" } ?? dash }
    var body: some View {
        Group {
            if kind == .notch {
                VStack(spacing: 10) {
                    Button {
                        panels.open.toggle(); panels.position(.notch, h)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "waveform.path.ecg").foregroundStyle(.cyan)
                            Text("CPU " + cpu); Text(charge == dash ? memory : charge)
                            Image(systemName: panels.open ? "chevron.up" : "chevron.down").font(.caption)
                        }.font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().frame(
                            maxWidth: .infinity
                        ).contentShape(Rectangle())
                    }.accessibilityLabel("Показатели MacSense")
                    if panels.open {
                        HStack {
                            Label(memory, systemImage: "memorychip"); Spacer(); Text(h.live.thermalText)
                        }
                        HStack {
                            Button("Фокус") { MacSenseApp.instance?.performShort(.timer) }; Spacer()
                            Button("Сводка") { MacSenseApp.instance?.performShort(.report) }; Spacer()
                            Button("Скрыть") { panels.toggle(.notch, false, h) }
                        }.fontWeight(.semibold).foregroundStyle(.cyan)
                    }
                }.padding(.horizontal, 18).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(.white).background(
                        .black, in: UnevenRoundedRectangle(bottomLeadingRadius: 18, bottomTrailingRadius: 18))
            } else if kind == .dock {
                HStack(spacing: 6) {
                    ForEach(h.plus.dock) { action in
                        Button {
                            MacSenseApp.instance?.performShort(action)
                        } label: {
                            Image(systemName: action.icon).font(.system(size: 18, weight: .medium)).frame(
                                width: 40, height: 40
                            )
                            .foregroundStyle(hovered == action ? Color.white : ink)
                            .background(
                                hovered == action ? h.prefs.tint.solid : h.prefs.tint.solid.opacity(0.10),
                                in: .rect(cornerRadius: 13))
                        }.help(action.title).accessibilityLabel(action.title).onHover { hovered = $0 ? action : nil }
                    }
                    Button {
                        MacSenseApp.instance?.search()
                    } label: {
                        Image(systemName: "magnifyingglass").frame(width: 36, height: 40)
                    }.help("Все команды")
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(
                    .regularMaterial, in: .rect(cornerRadius: 21))
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(kind == .system ? "MacSense" : "Фокус").font(.headline); Spacer()
                        Button {
                            panels.toggle(kind, false, h)
                        } label: {
                            Image(systemName: "xmark.circle")
                        }.help("Скрыть виджет")
                    }
                    if kind == .system {
                        Button {
                            MacSenseApp.instance?.performShort(.report)
                        } label: {
                            VStack(alignment: .leading, spacing: 9) {
                                HStack {
                                    Text("CPU  " + cpu); Spacer(); Text(memory)
                                }.monospacedDigit().font(.body.bold())
                                ProgressView(value: min(1, max(0, (h.live.cpu ?? 0) / 100))).progressViewStyle(.linear)
                                Text(h.live.thermalText).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        TimelineView(.periodic(from: Date(), by: 1)) { time in
                            Text(kit.focus.active ? kit.focus.clock(time.date) : "\(kit.workMinutes):00").font(
                                .system(size: 27, weight: .semibold, design: .rounded)
                            ).monospacedDigit()
                        }
                        Button(kit.focus.active ? "Открыть таймер" : "Начать фокус") {
                            MacSenseApp.instance?.performShort(.timer)
                        }.foregroundStyle(ink)
                    }
                }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity).background(
                    .regularMaterial, in: .rect(cornerRadius: 20))
            }
        }.buttonStyle(.plain)
    }
}

struct PanelOptions: View {
    @ObservedObject var h: Hub
    @ObservedObject var panels: PanelGroup
    init(h: Hub) { self.h = h; panels = h.bars }
    var body: some View {
        Paper("Быстрый доступ", "rectangle.3.group") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                ForEach(PanelKind.allCases) { key in
                    HStack {
                        Image(systemName: key.icon).foregroundStyle(h.prefs.tint.solid).frame(width: 24)
                        Text(key.rawValue).fontWeight(.medium)
                        Spacer()
                        Toggle(
                            key.rawValue,
                            isOn: Binding(get: { h.plus.panels.contains(key) }, set: { panels.toggle(key, $0, h) })
                        ).labelsHidden().toggleStyle(.switch)
                    }.padding(12).background(.primary.opacity(0.04), in: .rect(cornerRadius: 12))
                }
            }.disabled(h.plus.mode == .show)
            Hint(
                h.plus.mode == .show
                    ? "Панели скрыты до завершения презентации."
                    : "Нажмите на верхнюю панель, чтобы развернуть её. Панель располагается под строкой меню. Виджеты доступны на рабочем столе, пока открыт MacSense."
            )
            HStack {
                Button("Вернуть на исходные позиции") { panels.reposition(h) }
                Button("Открыть команды ⌘K") { h.overlay = .search }
            }
        }
        Paper("Команды в доке", "dock.rectangle") {
            Hint("Команды также доступны через правую кнопку мыши на значке MacSense в Dock.")
            LazyVGrid(
                columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                alignment: .leading, spacing: 9
            ) {
                ForEach(ShortAction.allCases) { item in
                    Toggle(
                        item.title,
                        isOn: Binding(
                            get: { h.plus.dock.contains(item) },
                            set: { on in
                                h.plus.dock.removeAll { $0 == item }
                                if on { h.plus.dock.append(item) }
                                panels.position(.dock, h); h.save()
                            }))
                }
            }
        }
        Paper("Spotlight", "magnifyingglass") {
            Toggle(
                "Добавить команды MacSense в Spotlight",
                isOn: Binding(get: { h.plus.spotlight }, set: { panels.spotlight(h, on: $0) })
            ).disabled(panels.indexing)
            Hint(
                "В индекс попадут только названия и ключевые слова восьми команд. Для поиска нажмите ⌘Пробел и введите MacSense."
            )
            if !panels.message.isEmpty { Text(panels.message).font(.callout) }
        }
    }
}
