import AppKit
import Foundation
import SwiftUI

@MainActor func selfTest(_ app: MacSenseApp) async {
    guard let dir = ProcessInfo.processInfo.environment["MS_QA"] else { exit(2) }
    let base = URL(fileURLWithPath: dir)
    var lines = [String]()
    func expect(_ b: Bool, _ what: String) {
        let s = (b ? "PASS " : "FAIL ") + what
        lines.append(s)
        print(s)
        fflush(stdout)
    }
    let h = app.h
    let a = Peripheral(id: "1", name: "Camera", detail: "High Speed", icon: "")
    let b = Peripheral(id: "2", name: "Camera", detail: "SuperSpeed", icon: "")
    expect(usbChanges([a], [b]) == ["Camera · High Speed → SuperSpeed"], "USB mode comparison")
    expect(missingDevices(["Hub", "USB", "USB"], ["USB", "Hub"]) == ["USB"], "USB including duplicates")
    let logText = """
        2026-12-30 20:53:07 +0300 Sleep               Entering Sleep state due to 'Idle Sleep':TCPKeepAlive=active Using Batt (Charge:32%) 3 secs
        2026-12-30 20:53:10 +0300 DarkWake            DarkWake from Deep Idle [CDNP] : due to rtc/SleepService Using BATT (Charge:31%) 19 secs
        2026-12-30 21:23:22 +0300 Wake                Wake from Deep Idle [CDNVA] : due to lid SMC Using BATT (Charge:30%) 1 secs
        """
    let evs = SleepEvent.parse(logText, since: .distantPast)
    expect(evs.count == 3 && evs.first?.charge == 30 && evs.last?.reason == "Бездействие", "sleep log")
    var history = Diary()
    for i in 0...24 {
        var p = Sample(Live())
        p.cpu = Double(i)
        p.date = Date().addingTimeInterval(Double(i - 24) * 3600 * 3)
        p.free = 200 - Double(i)
        history.samples.append(p)
    }
    expect(
        history.cpuBase == 12 && (history.forecast ?? 0) > 15 && (history.forecast ?? 100) < 30, "forecast and baseline"
    )
    var short = Diary()
    short.samples = Array(history.samples.suffix(4))
    expect(short.forecast == nil && short.cpuBase == nil, "no estimates on short history")
    var attempts = [
        Attempt(group: "A", status: 0), Attempt(group: "A", status: 1), Attempt(group: "A", status: 3),
        Attempt(group: "B", status: 0),
    ]
    expect(Attempt.summary(attempts, "A").contains("50 %"), "unverified results excluded")
    attempts.removeAll()
    do {
        let d = base.appendingPathComponent("fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let f = d.appendingPathComponent("archive.zip")
        try Data("test".utf8).write(to: f)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: f.path)
        let candidate = Found.scan(folder: d, cutoff: Date().addingTimeInterval(-30 * day), minMB: 100)
        expect(candidate.0.count == 1 && FileManager.default.fileExists(atPath: f.path), "file review read-only")
    } catch { expect(false, "file fixtures") }
    h.start()
    for _ in 0..<420 {
        if !h.loading && !h.readingSleep { break }
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    expect(!h.loading && h.lastCheck != nil, "manual refresh")
    expect(h.netOK != nil, "local network monitor")
    expect(h.live.battery.map { (0...100).contains($0.percent) } ?? true, "battery reader")
    expect((0...100).contains(h.live.cpu ?? -1), "live CPU sample")
    expect((h.live.mem ?? 0) > 0, "live memory sample")
    expect((h.live.disk?.0 ?? 0) > 0, "live free disk sample")
    expect(!h.live.tasks.isEmpty, "process list")
    expect(h.live.usb != nil && !h.display.isEmpty, "USB and display discovery")
    expect(h.sleep != nil, "sleep system data")
    print(
        "available battery \(h.live.battery != nil) · health \(h.capacity != nil) · sleep rows \(h.sleep?.count ?? 0) · input \(h.input != nil) · output \(h.outputRoute != nil)"
    )
    h.update(true)
    while h.loading { try? await Task.sleep(nanoseconds: 100_000_000) }
    h.flush()
    let h2 = Hub()
    expect(h2.log.samples.count == 1 && h2.fileMessage.isEmpty, "journal round trip and sample deduplication")
    verifyV2(h, base, expect)
    verifyV3(h, base, expect)
    await verifyV4(h, base, expect)
    let localQA = FileManager.default.temporaryDirectory.appendingPathComponent(
        "MacSense-V5-" + UUID().uuidString, isDirectory: true
    ).standardizedFileURL.resolvingSymlinksInPath()
    await verifyV5(h, localQA, expect)
    await verifyV6(h, localQA, expect)
    await verifyV7(h, localQA, expect)
    await verifyHardware8(h, localQA, expect)
    await verifyMedia8(h, localQA, expect)
    await verifyControls8(h, localQA, expect)
    await verifyUpdates8(h, localQA, expect)
    await verifyV8(h, localQA, expect)
    verifyGaming(h, expect)
    h.cleanup.reset()
    h.cleanup.kind = .smart
    let v = app.host!
    let w = app.window!
    w.setContentSize(NSSize(width: 1120, height: 770))
    w.appearance = NSAppearance(named: .aqua)
    if ProcessInfo.processInfo.environment["MS_RENDER"] != nil {
        for p in Page.allCases + [Page.overview] {
            if p == .screen { h.screens.refresh() }
            h.page = p
            let last = lines.filter { $0.hasPrefix("PASS render ") }.count
            if last == Page.allCases.count {
                w.appearance = NSAppearance(named: .darkAqua)
                w.setContentSize(NSSize(width: 995, height: 685))
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            v.layoutSubtreeIfNeeded()
            v.displayIfNeeded()
            guard let image = v.bitmapImageRepForCachingDisplay(in: v.bounds) else {
                expect(false, "render")
                continue
            }
            v.cacheDisplay(in: v.bounds, to: image)
            let data = image.representation(using: .png, properties: [:])
            try? data?.write(to: base.appendingPathComponent("view\(last).png"))
            expect((data?.count ?? 0) > 9000, "render \(p.rawValue)")
        }
    }
    if ProcessInfo.processInfo.environment["MS_RENDER"] != nil {
        await renderExtras(h, base, localQA, expect)
        let detail = NSHostingView(rootView: Guide(h: h))
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 652, height: 510), styleMask: [.titled], backing: .buffered,
            defer: false)
        sheet.contentView = detail
        sheet.setContentSize(detail.fittingSize)
        detail.layoutSubtreeIfNeeded()
        if let img = detail.bitmapImageRepForCachingDisplay(in: detail.bounds) {
            detail.cacheDisplay(in: detail.bounds, to: img)
            let data = img.representation(using: .png, properties: [:])
            try? data?.write(to: base.appendingPathComponent("guide.png"))
            expect((data?.count ?? 0) > 9000, "guide view")
        } else {
            expect(false, "guide view")
        }
    }
    try? FileManager.default.removeItem(at: localQA)
    h.log.notes.append(.init(icon: "lock", text: "privateNote123"))
    h.log.attempts = [Attempt(group: "A", status: 0)]
    let txt = h.report()
    expect(
        !txt.contains("privateNote123") && txt.contains("A · 1 из 1") && txt.contains("Сводка"),
        "redacted report and A/B results")
    h.timer?.invalidate()
    h.network.cancel()
    h.reset()
    h.flush()
    expect(Hub().log.samples.isEmpty, "clear local history")
    let fail = lines.contains { $0.hasPrefix("FAIL ") }
    print(fail ? "FAILED" : "ALL TESTS PASSED")
    fflush(stdout)
    exit(fail ? 1 : 0)
}

@MainActor func verifyV2(_ h: Hub, _ base: URL, _ expect: (Bool, String) -> Void) {
    let saved = WakeInventory(usb: ["Dock", "Mic", "Mic"], screens: ["Main", "Dock"])
    expect(
        saved.missing(usb: ["Dock", "Mic"], screens: ["Main", "Dock"]) == ["Mic"], "late return • repeated USB names")
    expect(
        saved.missing(usb: ["Dock", "Mic", "Mic"], screens: ["Main"]) == ["Dock"], "USB cannot mask a missing screen")
    expect(saved.missing(usb: ["Dock", "Mic", "Mic"], screens: ["Main", "Dock"]).isEmpty, "late return complete")
    let now = Date()
    func group(_ start: TimeInterval, _ drop: Int) -> [Sample] {
        (0..<5).map { index in
            var point = Sample(Live())
            point.date = now.addingTimeInterval(start + Double(index) * 300)
            point.battery = 90 - drop * index
            point.ac = false
            point.busiest = index == 1 ? "SampleB" : "SampleA"
            point.cpu = Double(index * 5)
            point.ram = 8
            return point
        }
    }
    let old = group(-2300, 1), recent = group(0, 2)
    let c = Comparison(old + recent, split: now, span: 3600)
    expect(
        c.powerChange == 100 && c.previous.power.rate == 12 && c.recent.power.rate == 24,
        "battery comparison and exact 20-minute boundary")
    expect(c.previous.count == 5 && c.recent.count == 5 && c.recent.cpu == 10, "non-overlapping event windows")
    expect(
        c.recent.power.ranked.first?.name == "SampleA" && c.recent.power.ranked.first?.count == 3,
        "process association uses discharging intervals")
    var interrupted = recent
    interrupted[2].discontinuity = true
    expect(BatteryPeriod(interrupted).rate == nil, "ignore sleep and history gaps")
    interrupted = recent
    interrupted[1].ac = true
    expect(BatteryPeriod(interrupted).seconds == 600, "exclude AC intervals")
    interrupted = recent
    interrupted[4].date = now.addingTimeInterval(2600)
    expect(BatteryPeriod(interrupted).seconds == 900, "exclude missing measurements")
    expect(Comparison([], split: now, span: day).powerChange == nil, "empty history no diagnosis")
    var diary = Diary()
    diary.notes = [
        Note(date: now.addingTimeInterval(-3601), icon: "power", text: "Older"),
        Note(date: now.addingTimeInterval(-6), icon: "power", text: "Update123"),
        Note(date: now, icon: "bolt", text: "Now"),
    ]
    expect(diary.activities(before: now, within: 3600).map(\.text) == ["Update123"], "strict preceding event order")
    for (q, target) in [
        ("почему греется Mac", Symptom.load), ("Почему быстро садится батарея", .power), ("что после сна", .sleep),
        ("почему нет интернета", .network),
    ] {
        expect(SearchHit.results(q, notes: []).first?.symptom == target, "search • " + q)
    }
    expect(SearchHit.results("дубликаты", notes: []).first?.page == .files, "cleanup search")
    expect(SearchHit.results("update123", notes: diary.notes).first?.event == diary.notes[1].id, "event search")
    expect(SearchHit.results("xyznotfound123", notes: diary.notes).isEmpty, "search empty state")
    let screen = SavedScreen(number: 1, name: "Main", x: 0, y: 0, w: 1920, h: 1080)
    var second = screen; second.number = 2; second.x = 1920
    let win = SavedWindow(bundle: "sample", index: 0, x: 0, y: 0, w: 600, h: 400)
    let before = Desk(
        name: "Before", screens: [screen, second], outUID: "speakers", inUID: "mic", windows: [win], apps: [], usb: [])
    var after = before
    after.outUID = "headphones"
    after.screens[1].x = -1920
    after.windows[0].x = 100
    let plan = Recovery.compare(before, after)
    expect(
        plan.windows == 1 && plan.screens && plan.audio && plan.source.inUID == nil,
        "wake plan changes only affected settings")
    after.screens.removeLast()
    let mismatch = Recovery.compare(before, after)
    expect(!mismatch.screens && mismatch.windows == 0, "skip screen and window restoration on mismatched displays")
    expect(!Recovery.compare(before, before).canApply, "no-op wake plan")
    do {
        let fm = FileManager.default
        let folder = base.appendingPathComponent("duplicates", isDirectory: true).resolvingSymlinksInPath()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let a = folder.appendingPathComponent("kept.bin")
        let b = folder.appendingPathComponent("copy.bin")
        let d = folder.appendingPathComponent("different.bin")
        let data = Data(repeating: 1, count: 1_100_000)
        try data.write(to: a)
        try data.write(to: b)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-3600)], ofItemAtPath: a.path)
        try Data(repeating: 2, count: data.count).write(to: d)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("shortcut"), withDestinationURL: a)
        let ignore = folder.appendingPathComponent("hard.bin")
        try data.write(to: ignore)
        try fm.linkItem(at: ignore, to: folder.appendingPathComponent("hard2.bin"))
        let matches = ScannerEngine.scan(folder: folder, days: 90, size: 1, kind: .twins)
        expect(
            matches.matches == 1 && matches.rows.first?.url.lastPathComponent == b.lastPathComponent
                && matches.rows.first?.keep?.lastPathComponent == a.lastPathComponent,
            "byte-identical duplicates only • keep oldest and skip links")
        expect(
            ScannerEngine.scan(folder: folder, days: 90, size: 10, kind: .twins).matches == 0, "duplicate size limit")
        var proposed = [String]()
        let approved = ScannerEngine.move(matches.rows, in: folder) { proposed.append($0.lastPathComponent) }
        expect(
            approved.count == 1 && proposed == ["copy.bin"] && fm.fileExists(atPath: a.path),
            "review only proposes confirmed copy")
        expect(
            ScannerEngine.move(matches.rows, in: base.appendingPathComponent("other")) { _ in }.isEmpty,
            "no moves outside chosen folder")
        try Data("changed".utf8).write(to: a)
        expect(ScannerEngine.move(matches.rows, in: folder) { _ in }.isEmpty, "changed keeper blocks moving duplicate")
        let large = ScannerEngine.scan(folder: folder, days: 90, size: 1, kind: .large)
        try Data("changed".utf8).write(to: b)
        expect(
            !ScannerEngine.move(large.rows, in: folder) { _ in }.contains(b.path), "changed file excluded after preview"
        )
        let viewOnly = Candidate(url: b, stamp: nil, detail: "")
        expect(!viewOnly.canMove && !viewOnly.safeToMove(in: folder), "unmatched app data is view-only")
        var legacy = Diary()
        legacy.samples = recent
        let encoded = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(Diary.self, from: encoded)
        expect(decoded.samples.first?.discontinuity == nil && decoded.samples.count == 5, "v0.1 journal decoding")
    } catch { print("Fixture failure", error); expect(false, "cleanup fixtures") }
    h.widgetOpen = true; h.schedule()
    expect(h.interval == 5 && h.timer?.isValid == true, "menu refresh cadence")
    h.widgetOpen = false; h.schedule()
    expect(h.interval == 60, "background refresh cadence")
    h.log.collect = false
    h.note("network", "shouldNotPersist")
    expect(h.log.notes.last?.text != "shouldNotPersist", "journal pause")
    h.log.collect = true
    let original = h.graph
    var burst = recent
    for i in burst.indices {
        burst[i].date = now.addingTimeInterval(Double(i - 4) * 5)
        burst[i].cpu = 92
    }
    h.graph = burst
    let beforeNotes = h.log.notes.count
    h.recordIncident(at: now)
    h.recordIncident(at: now.addingTimeInterval(5))
    expect(h.log.notes.count == beforeNotes + 1 && h.sustainedCPU == 92, "sustained load logged once")
    burst[2].cpu = nil; h.graph = burst
    expect(h.sustainedCPU == nil, "missing CPU does not imply a diagnosis")
    h.log.notes.removeLast(h.log.notes.count - beforeNotes)
    h.graph = original
    if let hit = SearchHit.results("дубликаты", notes: []).first {
        h.select(hit)
        expect(h.page == .files && h.cleanup.kind == .twins, "search routes to duplicate scanner")
        h.cleanup.kind = .large
    }
    if let hit = SearchHit.results("почему греется Mac", notes: []).first {
        h.select(hit)
        expect(h.overlay?.id == Symptom.load.rawValue, "search opens diagnostic topic")
        h.overlay = nil
    }
    h.page = .overview
}
@MainActor func renderExtras(_ h: Hub, _ base: URL, _ localQA: URL, _ expect: (Bool, String) -> Void) async {
    func snapshot<V: View>(_ root: V, _ name: String, _ width: CGFloat, _ height: CGFloat, dark: Bool = false) async {
        let v = NSHostingView(rootView: root.background(Color(nsColor: .windowBackgroundColor)))
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered,
            defer: false)
        w.contentView = v
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.setContentSize(NSSize(width: width, height: height))
        try? await Task.sleep(for: .milliseconds(170))
        v.layoutSubtreeIfNeeded()
        guard let img = v.bitmapImageRepForCachingDisplay(in: v.bounds) else {
            expect(false, "snapshot " + name); return
        }
        v.cacheDisplay(in: v.bounds, to: img)
        let data = img.representation(using: .png, properties: [:])
        try? data?.write(to: base.appendingPathComponent(name + ".png"))
        expect((data?.count ?? 0) > 5000 && v.bounds.width <= width + 1, "snapshot " + name)
    }
    let fixtureGame = GameSession()
    let gameExample = GameTarget(path: "/Applications/Example.app", bundle: "org.example.fixture", name: "Example")
    fixtureGame.rows = [GameRow(target: gameExample, pid: 49001, launch: Date(), reason: nil)]
    fixtureGame.memory = GameMemory(
        used: 10.4, wired: 2_900_000_000, compressed: 1_300_000_000, cache: 4_000_000_000, swap: 700_000_000,
        pressure: 1, apps: [gameExample.path: 620_000_000])
    await snapshot(GamingSheet(h: h, game: fixtureGame), "gaming", 680, 610)
    let sampleHelper = PauseIdentity(
        pid: 49002, seconds: 42, micros: 3, executable: gameExample.path + "/Contents/Frameworks/Renderer")
    fixtureGame.processes = [
        BackgroundLine(
            id: sampleHelper.pid, identity: sampleHelper, path: sampleHelper.executable, name: "Example Renderer",
            ram: 162000000, cpu: 4.7),
        BackgroundLine(id: 49003, path: "/usr/libexec/sampleHelper", name: "System Service", ram: 13000000, cpu: 0),
    ]
    await snapshot(GamingSheet(h: h, game: fixtureGame, tab: 1), "gaming-helpers", 680, 610)
    await snapshot(ScrollView { ProcessBrowser(h: h).padding(10) }, "processes", 757, 625)
    await snapshot(ScrollView { AppPowerPanel(h: h).padding(10) }, "energy-apps", 757, 608, dark: true)
    await snapshot(PreferencesView(h: h), "welcome", 640, 552)
    await snapshot(FloatingMeter(h: h), "floating", 268, 78)
    h.ask("Что с памятью?", withModel: false)
    for feature in Feature.allCases {
        h.jump(feature)
        await snapshot(
            MainView(h: h), "module-" + feature.rawValue, 995, 685,
            dark: feature == .growth || feature == .traffic || feature == .focus)
    }
    h.pilot.clearChat()
    for (n, item) in Section4.allCases.enumerated() {
        h.visit(item)
        await snapshot(MainView(h: h), "new-" + item.id, 995, 685, dark: n % 2 == 1)
    }
    for kind in PanelKind.allCases {
        let w: CGFloat = kind == .notch ? 226 : kind == .dock ? 290 : 250
        let height: CGFloat = kind == .notch ? 34 : kind == .dock ? 60 : 128
        await snapshot(
            OuterPanel(h: h, panels: h.bars, kit: h.toolkit, kind: kind), "bar-" + String(describing: kind), w, height,
            dark: true)
    }
    h.bars.open = true
    await snapshot(OuterPanel(h: h, panels: h.bars, kit: h.toolkit, kind: .notch), "bar-expanded", 348, 125, dark: true)
    h.bars.open = false
    h.page = .overview
    await snapshot(QuickSearch(h: h, query: "почему греется Mac"), "search", 600, 456)
    await snapshot(CompactWidget(h: h, open: { _ in }, diagnose: {}), "widget", 336, 346)
    let now = Date()
    var diary = Diary()
    for i in 0..<72 {
        var p = Sample(Live())
        let old = i < 36
        p.date = now.addingTimeInterval((old ? -4 * day : 0) + Double(i % 36 - 36) * 300)
        p.ac = false
        p.cpu = 28 + sin(Double(i) * 0.56) * 7 + Double(i % 7)
        p.ram = 8.6
        p.battery = 95 - (old ? i % 36 / 3 : i % 36 / 2)
        p.busiest = i % 3 == 0 ? "Test A" : "Test B"
        p.free = Double(240 - i) / 2
        diary.samples.append(p)
    }
    diary.notes = [
        Note(date: now.addingTimeInterval(-2400), icon: "power", text: "Новое фоновое приложение"),
        Note(date: now.addingTimeInterval(-1800), icon: "bolt", text: "Смена источника питания"),
    ]
    let old = h.log
    let original = h.live
    h.log = diary
    h.live.battery = Battery(percent: 78, cycles: 88, ac: false, charging: false)
    h.page = .energy
    await snapshot(MainView(h: h), "power", 995, 685, dark: true)
    h.page = .history
    h.selectedEvent = diary.notes.last?.id
    await snapshot(MainView(h: h), "event", 995, 685)
    h.selectedEvent = nil
    h.page = .overview
    await snapshot(MainView(h: h), "warning", 995, 685)
    h.page = .files
    let store = h.cleanup
    for (mode, photo) in [(ScanKind.large, "all-large"), (.twins, "all-twins"), (.leftovers, "all-traces")] {
        store.kind = mode
        await snapshot(MainView(h: h), photo, 995, 685, dark: mode == .twins)
    }
    store.kind = .twins
    let folder = base.appendingPathComponent("duplicates", isDirectory: true)
    let url = folder.appendingPathComponent("copy.bin")
    let keep = folder.appendingPathComponent("kept.bin")
    store.report.rows = [Candidate(url: url, stamp: FileStamp(url), keep: keep, detail: "Совпадение")]
    store.selected.insert(url.path)
    await snapshot(MainView(h: h), "copies", 995, 685)
    await snapshot(ReviewTrash(rows: store.batch) { _ in }, "trash", 570, 430)
    store.reset()
    store.kind = .smart
    try? await Task.sleep(for: .milliseconds(100))
    let fixture = localQA.appendingPathComponent("V5").standardizedFileURL.resolvingSymlinksInPath()
    let demo = MacSweep.scan(
        roots: [fixture], policy: DiskPolicy(home: fixture), compare: false,
        together: SweepOptions(minimum: 500, days: 90, twinsMB: 1))
    store.installResults(demo)
    await snapshot(MainView(h: h), "smart-results", 995, 685, dark: true)
    let reviewRows = demo.entries.filter { store.selected.contains($0.id) }
    expect(
        reviewRows.count >= 4 && reviewRows.contains { $0.browserName == "Google Chrome" },
        "smart review shows safe file classes and browser names")
    await snapshot(ReviewTrash(rows: reviewRows) { _ in }, "smart-review", 570, 520)
    await snapshot(MainView(h: h), "smart-tall", 1160, 1110)
    let originalStats = h.tracker.book
    let originalGraph = h.graph
    let oldPoints = h.latency.points
    var graph = [Sample]()
    for i in 0..<18 {
        var point = Sample(h.live)
        point.date = now.addingTimeInterval(Double(i - 18) * 180)
        point.temperatures = Thermals(cpu: 48 + sin(Double(i)) * 7, memory: 40, battery: 31, drive: 37, gpu: 43)
        point.gpu = 15 + cos(Double(i)) * 11
        point.watts = 22 + sin(Double(i)) * 4; point.charging = true; point.ac = true; point.battery = 44 + i * 2
        graph.append(point)
    }
    h.log.samples = graph; h.graph = graph
    h.tracker.book = TrackBook()
    h.tracker.book.append(
        [
            "Example": UsageTotals(seconds: 1200, energy: 100, download: 5000000, upload: 100000),
            "Sample": UsageTotals(seconds: 450, energy: 45, download: 200000),
        ], battery: 1800, at: now)
    for i in 0..<7 {
        let d = now.addingTimeInterval(Double(i - 6) * day)
        h.tracker.book.recordHealth("94 %", cycles: 100 + i, at: d)
        h.tracker.book.speeds.append(SpeedPoint(date: d, reading: SpeedReading(down: 80 + sin(Double(i)) * 10, up: 60)))
    }
    h.latency.points = []
    for n in 0..<25 {
        let date = now.addingTimeInterval(Double(n - 25) * 5.0)
        let delay: Double? = n == 10 ? nil : 22.0 + sin(Double(n)) * 3.0
        h.latency.points.append(PingPoint(date: date, delay: delay))
    }
    h.programs.entries = InstalledProgram.scan(
        roots: [localQA.appendingPathComponent("V7/Applications", isDirectory: true)],
        home: localQA.appendingPathComponent("V7", isDirectory: true))
    h.optimizationDate = Date()
    for (n, item) in Extra.allCases.enumerated() {
        h.openExtra(item)
        await snapshot(MainView(h: h), "feature7-" + String(n), 995, 720, dark: n % 2 == 1)
    }
    if let app = h.programs.entries.first {
        await snapshot(AppCard8(h: h, list: h.programs, url: app.main.url), "card8", 660, 610)
    }
    h.openExtra(.hardware)
    for (n, item) in HardwareTab8.allCases.enumerated() where n > 0 {
        h.hardware8.tab = item
        await snapshot(MainView(h: h), "hardware8-\(n)", 995, 685, dark: n % 2 == 1)
    }
    h.hardware8.tab = .display
    h.openExtra(.media)
    for (n, item) in Media8Section.allCases.enumerated() where n > 0 {
        h.media8.section = item
        await snapshot(MainView(h: h), "media8-\(n)", 995, 685, dark: n % 2 == 0)
    }
    h.media8.section = .clipboard
    h.openExtra(.extras)
    for (n, item) in TidyKind8.allCases.enumerated() where n > 0 {
        h.tidy8.kind = item
        await snapshot(MainView(h: h), "review8-\(n)", 995, 685, dark: n % 2 == 0)
    }
    h.tidy8.kind = .change
    h.page = .files
    h.tracker.book = originalStats; h.graph = originalGraph; h.log = diary; h.latency.points = oldPoints;
    h.optimizationDate = nil; h.programs.entries = []

    store.kind = .twins
    await snapshot(MainView(h: h), "twin-results", 995, 758)
    store.reset()
    store.kind = .smart
    h.page = .screen
    await snapshot(MainView(h: h), "display-dark", 995, 685, dark: true)
    h.page = .overview
    h.log = old; h.live = original
}
