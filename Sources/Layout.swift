import AppKit
import Charts
import SwiftUI

extension Color {
    static let pine = Color(red: 0.18, green: 0.30, blue: 0.77)
    static let accentMS = Color(
        nsColor: NSColor(
            name: nil,
            dynamicProvider: { a in
                a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(red: 0.56, green: 0.73, blue: 1.0, alpha: 1)
                    : NSColor(red: 0.15, green: 0.31, blue: 0.78, alpha: 1)
            }))
    static let paperMS = Color(
        nsColor: NSColor(
            name: nil,
            dynamicProvider: { a in
                a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(white: 0.105, alpha: 1) : NSColor(red: 0.950, green: 0.961, blue: 0.983, alpha: 1)
            }))
    static let surface = Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(red: 0.132, green: 0.143, blue: 0.168, alpha: 1) : .white
        })
    static let healthy = Color(
        nsColor: NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(red: 0.27, green: 0.86, blue: 0.65, alpha: 1)
                : NSColor(red: 0.03, green: 0.51, blue: 0.39, alpha: 1)
        })
    static let mintMS = Color(red: 0.57, green: 0.95, blue: 0.79)
    static let amberMS = Color(red: 0.94, green: 0.56, blue: 0.14)
}
struct ActionStyle: ButtonStyle {
    var strong = false
    var critical = false
    func makeBody(configuration: Configuration) -> some View {
        let color: Color = critical ? .red : .accentMS
        return configuration.label.font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            .foregroundStyle(strong ? Color.white : color).padding(.horizontal, 13).frame(height: 33)
            .background(
                Capsule().fill(strong ? (critical ? Color.red : .pine) : color.opacity(0.10))
            )
            .opacity(configuration.isPressed ? 0.62 : 1).contentShape(Rectangle())
    }
}
struct Act: View {
    let title: String
    let symbol: String
    var strong: Bool
    var danger: Bool
    let action: () -> Void
    @Environment(\.isEnabled) var enabled
    init(
        _ title: String, _ symbol: String = "", _ strong: Bool = false, danger: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.symbol = symbol
        self.strong = strong
        self.danger = danger
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if !symbol.isEmpty { Image(systemName: symbol) }
                Text(title)
            }
        }
        .buttonStyle(ActionStyle(strong: strong, critical: danger)).opacity(enabled ? 1 : 0.48)
    }
}
struct Paper<Content: View>: View {
    var title: String
    var symbol: String
    let content: Content
    init(_ title: String = "", _ symbol: String = "", @ViewBuilder _ inner: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.content = inner()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if !title.isEmpty {
                HStack(spacing: 9) {
                    if !symbol.isEmpty { Image(systemName: symbol).foregroundStyle(Color.accentMS).frame(width: 19) }
                    Text(title).font(.system(size: 16, weight: .semibold))
                }
            }
            content
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(.primary.opacity(0.065), lineWidth: 1))
    }
}
struct Hint: View {
    let s: String
    init(_ s: String) { self.s = s }
    var body: some View {
        Text(s).font(.system(size: 12.7)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .lineSpacing(2).textSelection(.enabled)
    }
}
struct Status: View {
    var t: String
    var good: Bool?
    init(_ t: String, _ good: Bool? = nil) {
        self.t = t
        self.good = good
    }
    var body: some View {
        let color: Color = good == nil ? .secondary : good == true ? .accentMS : .amberMS
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(t).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(color).padding(.horizontal, 9).padding(.vertical, 5).background(
            color.opacity(0.10), in: Capsule())
    }
}
struct RowInfo: View {
    var name: String
    var sub: String
    var value: String
    var icon: String
    init(_ name: String, _ sub: String = "", _ value: String = "", _ icon: String = "") {
        self.name = name
        self.sub = sub
        self.value = value
        self.icon = icon
    }
    var body: some View {
        HStack(spacing: 11) {
            if !icon.isEmpty {
                Image(systemName: icon).foregroundStyle(Color.accentMS).frame(width: 28, height: 28).background(
                    Color.accentMS.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 13.6, weight: .medium)).lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled)
                if !sub.isEmpty { Hint(sub) }
            }
            Spacer(minLength: 6)
            if !value.isEmpty {
                Text(value).monospacedDigit().foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }
        }.frame(minHeight: 22)
    }
}
struct Metric: View {
    let label: String
    let value: String
    let note: String
    let icon: String
    let ratio: Double?
    let heat: String?
    var ink: Color {
        if icon.contains("battery") { return .healthy }; if icon == "memorychip" { return .purple };
        if icon == "internaldrive" { return .orange }; return .accentMS
    }
    init(_ label: String, _ value: String, _ note: String, _ icon: String, _ ratio: Double? = nil, heat: String? = nil)
    {
        self.label = label
        self.value = value
        self.note = note
        self.icon = icon
        self.ratio = ratio
        self.heat = heat
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label).foregroundStyle(.secondary).font(.system(size: 12.5, weight: .medium))
                Spacer()
                Image(systemName: icon).foregroundStyle(ink).font(.system(size: 15, weight: .medium))
            }
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1)
                .minimumScaleFactor(0.65)
            if let r = ratio {
                GeometryReader { p in
                    Capsule().fill(.primary.opacity(0.07)).overlay(alignment: .leading) {
                        Capsule().fill(ink.gradient).frame(width: p.size.width * (r.isFinite ? min(max(0, r), 1) : 0))
                    }
                }.frame(height: 4).padding(.vertical, 3)
            }
            if let heat {
                Label(heat, systemImage: "thermometer.medium").foregroundStyle(ink)
                    .font(.system(size: 12.5, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(
                        0.75)
            }
            Text(note).font(.system(size: 11.9)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(
            Color.surface, in: RoundedRectangle(cornerRadius: 16)
        )
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.primary.opacity(0.065), lineWidth: 1))
    }
}
struct ListLine: View { var body: some View { Divider().opacity(0.55) } }
struct ActivityPlot: View {
    var points: [Sample]
    var key: KeyPath<Sample, Double?>
    var maxY: Double
    @State private var date: Date?
    private var color: Color { key == \.ram ? .purple : .accentMS }
    private var unit: String { key == \.cpu ? " %" : " ГБ" }
    var body: some View {
        let arr = points.filter { $0[keyPath: key] != nil }
        if arr.count > 1 {
            let selected = date.flatMap { d in
                arr.min { abs($0.date.timeIntervalSince(d)) < abs($1.date.timeIntervalSince(d)) }
            }
            let long = (arr.last?.date ?? Date()).timeIntervalSince(arr.first?.date ?? Date()) > day
            Chart {
                ForEach(arr) { p in
                    let y = p[keyPath: key] ?? 0
                    AreaMark(x: .value("Время", p.date), y: .value("Значение", y))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [color.opacity(0.26), color.opacity(0.015)], startPoint: .top, endPoint: .bottom
                            ))
                    LineMark(x: .value("Время", p.date), y: .value("Значение", y)).foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                }
                if let p = selected {
                    RuleMark(x: .value("Время", p.date)).foregroundStyle(.secondary.opacity(0.65))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                if let p = selected ?? arr.last {
                    PointMark(x: .value("Время", p.date), y: .value("Значение", p[keyPath: key] ?? 0))
                        .symbolSize(43).foregroundStyle(color)
                }
            }.chartYScale(domain: 0...maxY)
                .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { v in
                        AxisValueLabel {
                            if let d = v.as(Date.self) { Text(stamp(d, long ? "dd.MM" : "HH:mm:ss")) }
                        }
                    }
                }
                .chartXSelection(value: $date)

                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                            switch phase {
                            case .active(let p):
                                if let plot = proxy.plotFrame {
                                    date = proxy.value(atX: p.x - geo[plot].minX, as: Date.self)
                                }
                            case .ended: date = nil
                            }
                        }
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let p = selected, let y = p[keyPath: key] {
                        Text(stamp(p.date, long ? "dd.MM HH:mm" : "HH:mm:ss") + "   " + num(y) + unit)
                            .font(.system(size: 11, weight: .semibold)).monospacedDigit().padding(.horizontal, 9)
                            .padding(.vertical, 5).background(.regularMaterial, in: Capsule()).allowsHitTesting(false)
                    }
                }.frame(height: 117)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "chart.xyaxis.line").font(.title2).foregroundStyle(color)
                Hint("График появится со второго замера")
            }.frame(maxWidth: .infinity).frame(height: 117).background(
                .primary.opacity(0.022), in: .rect(cornerRadius: 12))
        }
    }
}
struct PulseMark: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let pts: [(CGFloat, CGFloat)] = [
            (0, 0.54), (0.22, 0.54), (0.34, 0.28), (0.46, 0.83), (0.6, 0.10), (0.73, 0.54), (1, 0.54),
        ]
        for (i, v) in pts.enumerated() {
            let pt = CGPoint(x: r.minX + r.width * v.0, y: r.minY + r.height * v.1)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}
struct BrandMark: View {
    var size: CGFloat
    var body: some View {
        PulseMark().stroke(.white, style: StrokeStyle(lineWidth: size * 0.075, lineCap: .round, lineJoin: .round))
            .frame(width: size * 0.70, height: size * 0.62).frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.22, green: 0.57, blue: 1), .pine], startPoint: .topLeading,
                    endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: size * 0.29)
            )
            .shadow(color: Color.pine.opacity(0.17), radius: 4, y: 2)
    }
}
struct Sidebar: View {
    @ObservedObject var h: Hub
    func group(_ label: String, _ pages: [Page]) -> some View {
        let active = Set(h.warnings.map(\.page))
        return VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.leading, 12).padding(.bottom, 5)
            ForEach(pages) { page in
                let selected = h.page == page
                Button {
                    h.page = page
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: page.icon).symbolVariant(selected ? .fill : .none).font(
                            .system(size: 14, weight: .medium)
                        )
                        .frame(width: 20).foregroundStyle(selected ? Color.white : Color.accentMS)
                        Text(page.rawValue).font(.system(size: 13.6, weight: selected ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.82)
                        Spacer(minLength: 0)
                        if active.contains(page) { Circle().fill(.orange).frame(width: 7, height: 7) }
                    }.foregroundStyle(selected ? Color.white : Color.primary)
                        .padding(.horizontal, 11).frame(height: 32)
                        .background(selected ? h.prefs.tint.solid : .clear, in: .rect(cornerRadius: 11))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("sidebar." + String(describing: page))
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                BrandMark(size: 34)
                Text("MacSense").font(.system(size: 20, weight: .bold, design: .rounded))
            }.padding(.horizontal, 17).padding(.top, 18).padding(.bottom, 16)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 13) {
                    group("Мониторинг", [.overview, .center, .pilot, .load, .energy, .screen, .devices, .network])
                    group("Инструменты", [.workshop, .meet, .desk, .files, .startup])
                    group("Данные", [.history, .privacy])
                }.padding(.horizontal, 10).padding(.bottom, 9)
            }
            Divider().padding(.horizontal, 14)
            HStack(spacing: 9) {
                Image(systemName: "laptopcomputer").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(h.machine.isEmpty ? "Этот Mac" : h.machine).lineLimit(1).font(
                        .system(size: 12.5, weight: .semibold))
                    let v = ProcessInfo.processInfo.operatingSystemVersion
                    Text("macOS \(v.majorVersion).\(v.minorVersion) • \(Int(h.ram.rounded())) ГБ")
                        .foregroundStyle(.secondary).font(.caption).lineLimit(1)
                }
            }.padding(.horizontal, 17).padding(.vertical, 17)
        }.frame(width: 206)
            .background {
                RoundedRectangle(cornerRadius: 22).fill(Color.surface.opacity(0.30)).glassEffect(
                    .regular, in: .rect(cornerRadius: 22))
            }
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(.primary.opacity(0.05)).allowsHitTesting(false))
            .padding(.vertical, 12).padding(.leading, 12)
    }
}
struct MainView: View {
    @ObservedObject var h: Hub
    @AppStorage("appearance") var appearance = "system"
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(h: h)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 11) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(h.page.rawValue).font(.system(size: 26, weight: .bold, design: .rounded))
                            .accessibilityAddTraits(.isHeader)
                        Text(h.page.subtitle).font(.system(size: 12.7)).foregroundStyle(.secondary).lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 2)
                    Button {
                        h.overlay = .configure
                    } label: {
                        Image(systemName: "slider.horizontal.3").frame(width: 26, height: 28)
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.accentMS).accessibilityLabel("Настроить MacSense").help(
                        "Модули и оформление")
                    Button {
                        h.overlay = .search
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                            Text("Поиск").font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.85)
                            Spacer()
                            Text("⌘K").font(.caption.weight(.medium))
                        }.foregroundStyle(.secondary).padding(.horizontal, 13).frame(width: 161, height: 35)
                            .background(Color.surface, in: Capsule()).overlay(Capsule().stroke(.primary.opacity(0.08)))
                            .contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityIdentifier("search.open")
                    Button {
                        h.check()
                    } label: {
                        Label("Проверить Mac", systemImage: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 15).frame(height: 35)
                            .background(h.prefs.tint.solid.gradient, in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain).disabled(h.loading && h.lastCheck == nil)
                        .accessibilityIdentifier("check")
                    Button {
                        h.export()
                    } label: {
                        Image(systemName: "square.and.arrow.up").foregroundStyle(Color.accentMS).frame(
                            width: 18, height: 20)
                    }
                    .buttonStyle(.glass).controlSize(.large).help("Сохранить сводку TXT").accessibilityLabel(
                        "Экспорт отчёта")
                }.padding(.horizontal, 23).padding(.vertical, 19)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            if !h.fileMessage.isEmpty { Hint(h.fileMessage) }
                            if !h.savedAlert.isEmpty {
                                HStack {
                                    Text(h.savedAlert); Spacer(); Button("Закрыть") { h.savedAlert = "" }
                                }
                            }
                            if !h.notice.isEmpty {
                                HStack {
                                    Hint(h.notice); Spacer(); Button("Скрыть") { h.notice = "" }
                                }
                            }
                            ExtraStrip(h: h)
                            if let extra = h.extra { ExtraPage(h: h, item: extra).id(extra) } else { content }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 23).padding(.top, 2)
                            .padding(.bottom, 28).id("top")
                    }.id(h.page.rawValue + (h.extra?.id ?? ""))
                        .onChange(of: h.selectedEvent) {
                            if h.selectedEvent != nil { proxy.scrollTo("top", anchor: .top) }
                        }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(minWidth: 995, minHeight: 685)
            .background(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    Color.paperMS
                    LinearGradient(
                        colors: [Color.accentMS.opacity(0.105), Color.clear], startPoint: .leading, endPoint: .trailing
                    ).frame(width: 328)
                }
            }
            .tint(h.prefs.tint.solid).onChange(of: h.page) { _, page in
                h.schedule()
                if page != .meet { h.media.stop() }
                if page == .pilot || page == .energy { h.refreshBlockers() }
                h.routes()
                if page == .load { h.update() }

            }
            .onChange(of: h.extra) { h.schedule() }
            .onChange(of: h.toolTab) { h.schedule() }
            .onChange(of: h.appCard?.id) { h.schedule() }
            .background { GamingPresenter(h: h, game: h.gaming) }
            .sheet(item: $h.appCard) { card in AppCard8(h: h, list: h.programs, url: card.url) }
            .sheet(item: $h.overlay) { item in
                switch item {
                case .configure: PreferencesView(h: h)
                case .search: QuickSearch(h: h)
                case .guide(let s): Guide(h: h, selected: s)
                }
            }
            .onChange(of: appearance, initial: true) {
                if !testing {
                    NSApp.appearance =
                        appearance == "system" ? nil : NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
                }
            }
    }
    @ViewBuilder var content: some View {
        switch h.page {
        case .center: Center4(h: h)
        case .pilot: PilotPage(h: h, p: h.pilot)
        case .workshop: Workshop(h: h)
        case .overview: Overview(h: h)
        case .load: LoadPanel(h: h)
        case .energy: Energy(h: h)
        case .screen: DisplayPage(panel: h.screens, visible: h.mainVisible)
        case .devices: Devices(h: h)
        case .network: Internet(h: h)
        case .meet: Call(h: h, media: h.media)
        case .desk: Workplace(h: h)
        case .files: Storage(h: h)
        case .startup: Startup(h: h)
        case .privacy: Privacy(h: h)
        case .history: History(h: h)
        }
    }
}
