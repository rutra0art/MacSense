import AppKit
import PDFKit
import CryptoKit
import SwiftUI

@MainActor func verifyV7(_ h: Hub, _ temp: URL, _ expect: (Bool, String) -> Void) async {
    guard testing else { return }
    let start = Date()
    let hour = Calendar.current.dateInterval(of: .hour, for: start)?.start ?? start
    var book = TrackBook()
    book.append(
        ["Test": UsageTotals(seconds: 120, energy: 1, download: 4000)], battery: 220,
        at: hour.addingTimeInterval(-33 * day))
    book.append(
        ["Test": UsageTotals(seconds: 15, energy: 3, download: 200)], battery: 40, at: hour.addingTimeInterval(-1000))
    book.append(["Test": UsageTotals(seconds: 20, energy: 2, download: 400)], battery: 50, at: hour)
    book.append(["Test": UsageTotals(seconds: 7, energy: 1, upload: 20)], battery: 10, at: hour.addingTimeInterval(31))
    let combined = book.summary(since: hour.addingTimeInterval(-day))
    expect(
        book.periods.count == 2 && combined.values["Test"]?.energy == 6 && combined.onBattery == 100,
        "battery usage and expiration across hours")
    expect(
        combined.values["Test"]?.seconds == 42 && combined.values["Test"]?.traffic == 620
            && book.summary(since: hour).values["Test"]?.traffic == 420, "app time and network windows")
    book.recordHealth("89 %", cycles: 100, at: hour)
    book.recordHealth("88%", cycles: 101, at: hour)
    expect(book.health.count == 1 && book.health.first?.health == 88, "one capacity reading per day")
    book.speeds = [SpeedPoint(reading: SpeedReading(down: 75, up: 21))]
    var log = Diary()
    log.tracking = book
    let decoded = try? JSONDecoder().decode(Diary.self, from: JSONEncoder().encode(log))
    expect(
        decoded?.tracking?.speeds.first?.reading.down == 75 && decoded?.tracking?.periods.last?.onBattery == 60,
        "history survives encoding")
    let prior = TrafficMark(name: "Program", token: 50, value: FlowSample(received: 100, sent: 80))
    let after = TrafficMark(name: "Program", token: 50, value: FlowSample(received: 250, sent: 105))
    let replaced = TrafficMark(name: "Program", token: 55, value: FlowSample(received: 250, sent: 105))
    expect(
        TrafficMark.differences([1: prior, 2: prior], [1: after, 2: replaced])["Program"]?.traffic == 175,
        "network PID reuse ignored")
    expect(TrafficMark.differences([1: after], [1: prior]).isEmpty, "counter reset excluded")
    expect(PingPoint.parse("64 bytes from test: icmp_seq=0 ttl=58 time=17.22 ms")?.delay == 17.22, "read ping latency")
    expect(
        PingPoint.parse("1 packets transmitted, 0 packets received, 100.0% packet loss") != nil
            && PingPoint.parse("ping unavailable") == nil, "loss distinct from tool error")
    let pings = [1, 4, 0, 0, 3, 0].map { PingPoint(delay: $0 == 0 ? nil : Double($0)) }
    expect(PingPoint.unstable(pings) && !PingPoint.unstable(Array(pings.prefix(5))), "sustained network warning")
    var a = Sample(Live()), b = a
    a.ac = true; a.charging = true; a.battery = 51; b.ac = true; b.charging = true; b.battery = 56;
    b.date = a.date.addingTimeInterval(300)
    expect(ChargeHistory.rates([a, b]).first?.value == 60, "charge rate in percentage points")
    b.discontinuity = true
    expect(ChargeHistory.rates([a, b]).isEmpty, "ignore charge discontinuities")
    expect(
        SearchHit.results("распаковать", notes: []).contains { $0.more == .archive }, "search routes to archive tool")
    expect(SearchHit.results("Touch ID", notes: []).contains { $0.more == .vault }, "search routes to vault")
    h.openExtra(.traffic)
    expect(h.page == .network && h.extra == .traffic, "advanced section routing")
    h.page = .overview
    expect(h.extra == nil, "reset destination on navigation")
    h.awake.begin(); h.latency.start(h); h.vault.unlock()
    expect(
        h.awake.end == nil && !h.latency.running && !h.vault.unlocked,
        "self tests cannot modify sleep, ping hosts or request biometrics")
    if ProcessInfo.processInfo.environment["MS_LOCAL7"] != nil {
        let gpu = GPUReading.utilization()
        let flows = await Task.detached { TrafficMark.measure(ProcessSample.read()) }.value
        print("LOCAL GPU available \(gpu != nil), process network counters \(flows.count)")
        expect(gpu.map { (0...100).contains($0) } == true && !flows.isEmpty, "M4 GPU and network counters")
    }
    do {
        let root = temp.appendingPathComponent("V7", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try verifyPrograms(root, expect)
        try verifyVault(root, expect)
        try verifyArchives(root, expect)
        try verifyDocuments(root, expect)
    } catch { print("V7 test error \(error.localizedDescription)"); expect(false, "V7 operation on temporary files") }
}
private func verifyPrograms(_ root: URL, _ expect: (Bool, String) -> Void) throws {
    let fm = FileManager.default
    let apps = root.appendingPathComponent("Applications", isDirectory: true)
    let target = apps.appendingPathComponent("Example.app", isDirectory: true)
    let contents = target.appendingPathComponent("Contents", isDirectory: true)
    try fm.createDirectory(at: contents, withIntermediateDirectories: true)
    let bundle = "org.invalid.MacSenseDemoV7"
    let info = ["CFBundleIdentifier": bundle, "CFBundleShortVersionString": "1.0"]
    try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
    let data = root.appendingPathComponent("Library/Caches/" + bundle)
    try fm.createDirectory(at: data, withIntermediateDirectories: true)
    try Data(repeating: 1, count: 7000).write(to: data.appendingPathComponent("sample"))
    let list = InstalledProgram.scan(roots: [apps], home: root)
    guard let item = list.first else { expect(false, "inventory captured mock app"); return }
    expect(
        list.count == 1 && item.data.count == 1 && item.total > item.main.size && item.version == "1.0",
        "app bundle, version and exact matching app data")
    expect(
        InstalledProgram.paths("../../invalid", home: root).isEmpty
            && InstalledProgram.paths("com.apple.mail", home: root).isEmpty, "protected program identifiers")
    var seen = [String]()
    let selected = Set(item.data.map(\.id))
    expect(
        item.send(selected, roots: [apps], home: root, running: [bundle]) { _ in } == 0,
        "running applications protected")
    expect(item.send(["/tmp/other"], roots: [apps], home: root, running: []) { _ in } == 0, "reject extra removal path")
    expect(
        item.send(selected, roots: [apps], home: root, running: []) { seen.append($0.path) } == 2
            && seen.first == target.path, "app before explicitly chosen data, mocked trash")
    expect(item.send([], roots: [apps], home: root, running: []) { _ in } == 1, "data retained by default")
    try Data([1]).write(to: data.appendingPathComponent("changed"))
    expect(
        item.send(selected, roots: [apps], home: root, running: []) { _ in } == 0,
        "changed data directory prevents deletion")
    let audit = MacSweep.scan(
        roots: [root], policy: DiskPolicy(home: root), compare: false,
        together: SweepOptions(minimum: 1, days: 10, twinsMB: 1))
    let atlas = audit.atlas
    let blocks = atlas.children(atlas.roots.first)
    expect(
        atlas.roots.first?.size == audit.total && blocks.count == 2 && blocks.reduce(0) { $0 + $1.size } == audit.total,
        "disk atlas accurate child sums")
    let tiles = DiskAtlas.tiles(blocks, CGRect(x: 0, y: 0, width: 400, height: 100))
    expect(
        tiles.count == 2 && abs(tiles.reduce(CGFloat.zero) { $0 + $1.width * $1.height } - 40000) < 0.01,
        "proportional map covers area")
}
private func verifyVault(_ root: URL, _ expect: (Bool, String) -> Void) throws {
    let file = root.appendingPathComponent("Тест 7.txt")
    let sample = Data("MacSense encrypted fixture".utf8)
    try sample.write(to: file)
    let managed = root.appendingPathComponent("TestSafe", isDirectory: true)
    try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
    let key = SymmetricKey(size: .bits256)
    let added = try SafeStore.store(file, folder: managed, key: key)
    let raw = try Data(contentsOf: added.url)
    expect(
        raw.range(of: sample) == nil && raw.range(of: Data(added.name.utf8)) == nil, "encrypted content and file name")
    expect(try SafeStore.read(added.url, key: key, body: false).0 == added, "read only encrypted metadata")
    let output = try SafeStore.export(added, folder: root, key: key)
    expect(try Data(contentsOf: output.url.appendingPathComponent(added.name)) == sample, "decrypt to new folder")
    expect(
        (try? SafeStore.read(added.url, key: SymmetricKey(size: .bits256), body: true)) == nil,
        "unrelated key cannot open stored copy")
    let sent = try LocalDelivery.copy([file], to: root)
    expect(
        try Data(contentsOf: sent.url.appendingPathComponent(added.name)) == sample,
        "copy for network folder preserves source")
    expect(try Data(contentsOf: file) == sample, "vault and transfer keep original")
}

private func verifyArchives(_ root: URL, _ expect: (Bool, String) -> Void) throws {
    let txt = root.appendingPathComponent("sample.txt")
    let bytes = Data("MacSense sample\n".utf8)
    try bytes.write(to: txt)
    for (ext, format) in [("zip", "zip"), ("7z", "7zip"), ("rar", "rar")] {
        let file = root.appendingPathComponent("Sample." + ext)
        if ext == "rar" {
            // Stored RAR4 fixture containing just sample.txt.
            let fixture =
                "UmFyIRoHAM+QcwAADQAAAAAAAAC+mXQAgCoAEAAAABAAAAADIe8+mQAAAAAUMAoApIEAAHNhbXBsZS50eHRNYWNTZW5zZSBzYW1wbGUKBLB7AAAHAA=="
            try Data(base64Encoded: fixture)?.write(to: file)
        } else {
            guard
                runCommand(
                    "/usr/bin/tar", ["-c", "--format", format, "-f", file.path, "-C", root.path, txt.lastPathComponent])
                    != nil
            else { expect(false, "create " + ext + " archive"); continue }
        }
        let extracted = try Unpack.extract(file, to: root)
        expect(
            try Data(contentsOf: extracted.url.appendingPathComponent(txt.lastPathComponent)) == bytes,
            "extract " + ext + " with identical bytes")
    }
    expect(
        ["/absolute", "../../other", "path/../sub", "a\\b", "D:f"].allSatisfy { Unpack.components($0) == nil },
        "reject unsafe archive paths")
    let link = root.appendingPathComponent("AliasToFile")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: txt)
    let zip = root.appendingPathComponent("links.zip")
    guard
        runCommand("/usr/bin/tar", ["-c", "--format", "zip", "-f", zip.path, "-C", root.path, link.lastPathComponent])
            != nil
    else { expect(false, "create link archive"); return }
    expect((try? Unpack.extract(zip, to: root)) == nil, "reject archive symlinks")
}
private func verifyDocuments(_ root: URL, _ expect: (Bool, String) -> Void) throws {
    let first = root.appendingPathComponent("First.pdf")
    let second = root.appendingPathComponent("Second.pdf")
    for url in [first, second] {
        var box = CGRect(x: 0, y: 0, width: 400, height: 280)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { expect(false, "PDF fixture"); return }
        ctx.beginPDFPage(nil); ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1); ctx.fill(box);
        ctx.endPDFPage(); ctx.closePDF()
    }
    let merged = try PDFJob.merge.perform([first, second], pages: "", to: root)
    let result = merged.url.appendingPathComponent("Общий документ.pdf")
    expect(PDFDocument(url: result)?.pageCount == 2, "PDF merge page count")
    let split = try PDFJob.split.perform([result], pages: "2,1-2", to: root)
    let files = try FileManager.default.contentsOfDirectory(at: split.url, includingPropertiesForKeys: nil)
    expect(files.filter { PDFDocument(url: $0)?.pageCount == 1 }.count == 2, "PDF split page ranges without repeats")
    expect(
        (try? PDFJob.indices("5-1", total: 5)) == nil && (try? PDFJob.indices("0", total: 2)) == nil,
        "reject out of range PDF slices")
    let compressed = try PDFJob.compress.perform([result], pages: "", to: root)
    expect(
        PDFDocument(url: compressed.url.appendingPathComponent("Для экрана.pdf"))?.pageCount == 2
            && PDFDocument(url: first)?.pageCount == 1, "PDF screen copy verified, source intact")
}
