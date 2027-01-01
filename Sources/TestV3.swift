import AppKit
import PDFKit
import SwiftUI

@MainActor func verifyV3(_ h: Hub, _ base: URL, _ expect: (Bool, String) -> Void) {
    guard testing else { return }
    let now = Date()
    func metric(_ index: Int, _ megabytes: Int, _ version: String = "1", _ pid: Int32 = 234) -> Sample {
        var row = Sample(Live())
        row.date = now.addingTimeInterval(Double(index - 10) * 300)
        row.apps = [
            AppReading(
                bundle: "example.local.sample", name: "Test", pid: pid, version: version,
                memory: Int64(megabytes) * 1048576, cpu: Double(index + 1), launch: nil)
        ]
        return row
    }
    let increasing = [metric(0, 200), metric(1, 300), metric(2, 450), metric(3, 700)]
    expect(Growth.find(increasing).first?.delta == 500 * 1048576, "growth with continuous measurements")
    expect(Growth.find(Array(increasing.prefix(3))).isEmpty, "insufficient growth data")
    expect(Growth.find(increasing + [metric(4, 900, "1", 999)]).isEmpty, "restart breaks memory series")
    expect(Growth.find(increasing + [metric(8, 900)]).isEmpty, "sleep gap breaks memory series")
    expect(
        Growth.find([metric(0, 400), metric(1, 390), metric(2, 380), metric(3, 1000)]).isEmpty,
        "one spike is not sustained growth")
    let versions = VersionChange.find(increasing + [metric(4, 600, "2"), metric(5, 500, "2"), metric(6, 400, "2")])
    expect(
        versions.count == 1 && versions.first?.old.count == 4 && versions.first?.new.count == 3,
        "window around version update")
    let nights = NightLog.sessions([
        SleepEvent(date: now, kind: "Wake", cause: "", charge: 72),
        SleepEvent(date: now.addingTimeInterval(-24000), kind: "Sleep", cause: "", charge: 80),
        SleepEvent(date: now.addingTimeInterval(-4000), kind: "DarkWake", cause: "", charge: 73),
    ])
    expect(nights.first?.loss == 8 && nights.first?.background.count == 1, "overnight drain with dark wake")
    expect(
        NightLog.sessions([SleepEvent(date: now, kind: "Sleep", cause: "", charge: nil)]).isEmpty,
        "incomplete sleep excluded")
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(secondsFromGMT: 0)!
    let midnight = Date(timeIntervalSince1970: 86400)
    func moment(_ hour: Int) -> Date { midnight.addingTimeInterval(Double(hour) * 3600) }
    func event(_ hour: Int, _ kind: String) -> SleepEvent {
        SleepEvent(date: moment(hour), kind: kind, cause: "", charge: nil)
    }
    let spells = [
        event(-12, "Sleep"), event(-5, "Wake"), event(2, "Sleep"), event(6, "Wake"), event(10, "Sleep"),
        event(16, "Wake"),
    ]
    let report = NightLog.overnight(spells, now: moment(17), calendar: utc)
    expect(report.count == 1 && report.first?.elapsed == 14400, "exclude longer daytime sleep from last night")
    expect(NightLog.overnight(spells, now: moment(5), calendar: utc).isEmpty, "night must finish before the report")
    expect(NightLog.overnight(spells, now: moment(23), calendar: utc).isEmpty, "new night resets the report")
    let across = NightLog.overnight([event(-3, "Sleep"), event(10, "Wake")], now: moment(11), calendar: utc)
    expect(across.first?.elapsed == 13 * 3600, "preserve the full sleep episode across night boundaries")
    let track = PilotHistory()
    for i in 0...135 {
        var row = Sample(Live()); row.date = now.addingTimeInterval(Double(i - 135) * 5); track.ingest(row, [])
    }
    expect(track.frames.count == 121 && track.frames.last?.id == now, "bounded ten-minute recorder")
    track.freeze()
    var after = Sample(Live()); after.date = now.addingTimeInterval(5)
    track.ingest(after, [])
    expect(track.current.last?.id == now && track.frames.last?.id == after.date, "frozen incident stays independent")
    track.clearBuffer()
    expect(track.current.isEmpty && track.marked == nil, "clear recorder")
    var timer = FocusPhase()
    timer.begin(minutes: 25, rest: false, now: now)
    timer.pause(now.addingTimeInterval(300))
    timer.resume(now.addingTimeInterval(450))
    expect(timer.clock(now.addingTimeInterval(510)) == "19:00", "pause and resume focus")
    expect(timer.remaining(now.addingTimeInterval(5000)) == 0, "timer stops at zero")
    let initial = NetworkCounters(time: 1, rates: ["en0": (10, 30)])
    let final = NetworkCounters(time: 3, rates: ["en0": (1_000_010, 500_030)])
    let traffic = final.speed(since: initial)
    expect(traffic?.down == 4 && traffic?.up == 2, "network diffs in megabits per second")
    expect(NetworkCounters(time: 4, rates: ["en0": (1, 2)]).speed(since: initial) == nil, "reset interface counters")
    expect(RadioSignal(rssi: -53, noise: -93, rate: 300, channel: 36).quality == "Сильный", "Wi-Fi signal")
    expect(
        !Clip.allowed("Example", types: ["org.nspasteboard.ConcealedType"], owner: ""), "concealed clipboard exclusion")
    expect(!Clip.allowed("Example", types: [], owner: "com.example.passwordmanager"), "clipboard source exclusion")
    expect(!Clip.allowed("123456", types: [], owner: ""), "short code exclusion")
    expect(Clip.allowed("Пример заметки", types: [], owner: "") && !h.toolkit.clipOn, "clipboard starts disabled")
    let main = SavedScreen(number: 1, name: "A", x: 0, y: 0, w: 1440, h: 900)
    let extra = SavedScreen(number: 2, name: "B", x: 1440, y: 0, w: 1440, h: 900)
    let desk = Desk(name: "Test", screens: [main, extra], windows: [], apps: [], usb: [])
    expect(
        ScreenMatch.best([desk], [extra, main])?.id == desk.id && ScreenMatch.best([desk], [main]) == nil,
        "profile matches same monitor set only")
    let bounds = CGRect(x: -1400, y: 35, width: 1400, height: 840)
    let left = Snap.left.frame(bounds), right = Snap.right.frame(bounds)
    expect(
        bounds.contains(left) && bounds.contains(right) && !left.intersects(right), "window geometry on second screen")
    let prefs = h.prefs
    h.prefs.disabled.insert(.focus)
    h.jump(.focus)
    expect(h.overlay?.id == "configure", "disabled module opens preferences")
    h.overlay = nil
    h.prefs = prefs
    let changed = h.reorder("macsense:stats", .timeline)
    expect(
        changed && h.prefs.order.first != .stats && Set(h.prefs.order).count == Tile.allCases.count, "widget reorder")
    expect(!h.reorder("untrusted", .timeline), "reject text drops")
    h.prefs = prefs
    h.jump(.recorder)
    expect(h.page == .pilot && h.pilotTab == .recorder, "pilot route")
    expect(SearchHit.results("конвертер", notes: []).first?.feature == .convert, "search routes to conversion")
    expect(
        h.answer("Почему греется Mac?").1 == .load && h.answer("Как прошла ночь?").1 == .energy,
        "offline assistant routes")
    h.ask("Что с батареей?", withModel: false)
    expect(h.pilot.messages.count == 2 && !h.pilot.busy, "offline local conversation")
    h.pilot.clearChat()
    h.page = .overview
    do {
        let root = base.appendingPathComponent("v3-fixtures", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let first = root.appendingPathComponent("test.txt"), second = root.appendingPathComponent("second.txt")
        let data = Data("Привет MacSense".utf8)
        try data.write(to: first); try data.write(to: second)
        let plan = try RenameEngine.plan([first, second], prefix: "Demo-", find: "", replace: "", number: true)
        expect(
            plan.count == 2 && plan.first?.new.lastPathComponent == "Demo-001-test.txt",
            "batch rename preview and extension")
        try RenameEngine.apply(plan)
        expect(
            fm.fileExists(atPath: plan[0].new.path) && !fm.fileExists(atPath: first.path), "batch rename in fixtures")
        try RenameEngine.apply(plan.reversed().map(\.reversed))
        expect((try Data(contentsOf: first)) == data, "undo preserves bytes")
        var protected = false
        do { _ = try RenameEngine.plan([first], prefix: "", find: "test", replace: "second", number: false) } catch {
            protected = true
        }
        expect(protected, "name conflict blocked")
        protected = false
        do { _ = try RenameEngine.plan([first], prefix: "../", find: "", replace: "", number: false) } catch {
            protected = true
        }
        expect(protected, "invalid destination blocked")
        let sub = root.appendingPathComponent("Sub", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: false)
        let before = try FolderPoint.scan(root)
        try data.write(to: sub.appendingPathComponent("other.txt"))
        let later = try FolderPoint.scan(root)
        expect(
            FolderWatch.changes(before.roots, later.roots).first?.bytes == Int64(data.count)
                && later.total - before.total == Int64(data.count), "folder and file growth")
        let redundant = URL(fileURLWithPath: base.path + "//v3-fixtures/", isDirectory: true)
        let alternate = try FolderPoint.scan(redundant)
        expect(
            alternate.files == later.files && alternate.files["Sub/other.txt"] == Int64(data.count),
            "folder with alternate path spelling")
        let linked = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: linked, withDestinationURL: sub)
        let withLink = try FolderPoint.scan(root)
        expect(withLink.files == later.files, "folder scan ignores symbolic links")
        var rejectedLink = false
        do { _ = try FolderPoint.scan(linked) } catch { rejectedLink = true }
        expect(rejectedLink, "folder replaced by a symbolic link is rejected")
        var watch = FolderWatch(folder: root)
        for i in 0...35 {
            watch.add(
                FolderPoint(date: now.addingTimeInterval(Double(i - 35) * day), files: ["a": Int64(i)], skipped: 0))
        }
        expect(
            watch.before(30)?.total == 5 && watch.before(7)?.total == 28 && watch.before(1)?.total == 34
                && watch.points.count <= 33, "daily, weekly and monthly history pruning")
        let out = root.appendingPathComponent("export", isDirectory: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: false)
        let pdf = try Converter.convert(first, kind: .pdf, folder: out)[0]
        expect(PDFDocument(url: pdf)?.pageCount == 1, "text to PDF")
        let text = try Converter.convert(pdf, kind: .txt, folder: out)[0]
        let extracted = try String(contentsOf: text, encoding: .utf8)
        expect(extracted.contains("MacSense") && extracted.contains("Привет"), "PDF text round trip with Cyrillic")
        let png = try Converter.convert(pdf, kind: .png, folder: out)[0]
        let jpg = try Converter.convert(png, kind: .jpg, folder: out)[0]
        expect(NSImage(contentsOf: jpg) != nil, "PDF to PNG to JPEG")
        let rtf = try Converter.convert(first, kind: .rtf, folder: out)[0]
        expect(FileStamp(rtf) != nil, "RTF output")
        protected = false
        do { _ = try Converter.convert(first, kind: .pdf, folder: out) } catch { protected = true }
        expect(protected && (try? Data(contentsOf: first)) == data, "converter refuses overwrites")
        try fm.copyItem(at: png, to: root.appendingPathComponent("Снимок экрана 07.png"))
        try fm.copyItem(at: png, to: root.appendingPathComponent("Sample.png"))
        expect(
            Shot.list(root, all: false).count == 1 && Shot.list(root, all: true).count == 2,
            "screenshot language and filters")
        try Data("changed".utf8).write(to: first)
        protected = false
        do { try RenameEngine.apply(plan) } catch { protected = true }
        expect(protected && fm.fileExists(atPath: second.path), "skip modified files before renaming")
        let legacy = try JSONEncoder().encode(Diary())
        let old = try JSONDecoder().decode(Diary.self, from: legacy)
        expect(old.settings == nil, "old diary without modules")
        h.save(); h.flush()
        let cached = Hub()
        expect(cached.prefs == prefs, "module preferences persisted")
    } catch { print("V3 fixture error", error); expect(false, "v3 file fixtures") }
}
