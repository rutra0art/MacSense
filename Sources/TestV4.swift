import AppKit
import PDFKit
@preconcurrency import AVFoundation

func shortClip(_ file: URL) async throws {
    let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
    let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
    let rx = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
    try writer.start()
    writer.startSession(atSourceTime: .zero)
    for index in 0..<18 {
        var pixel = try CVMutablePixelBuffer(
            .init(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA), size: .init(width: 640, height: 360)))
        pixel.accessUnsafeMutableRawPlaneBytes { planes in
            guard let base = planes.first?.bytes.baseAddress, let stride = planes.first?.properties.bytesPerRow else {
                return
            }
            for row in 0..<360 {
                let line = base.advanced(by: row * stride).assumingMemoryBound(to: UInt32.self)
                for x in 0..<640 { line[x] = UInt32(0xff2856ad) + (UInt32((row + x + index * 3) % 48) << 16) }
            }
        }
        try await rx.append(CVReadOnlyPixelBuffer(pixel), with: CMTime(value: Int64(index), timescale: 18))
    }
    rx.finish()
    await writer.finishWriting()
    if let err = writer.error { throw err }
}
@MainActor private func imageWithText(_ file: URL) throws {
    guard
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1340, pixelsHigh: 335, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
        let ctx = NSGraphicsContext(bitmapImageRep: bitmap)
    else { throw LabFailure("graphics") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    NSColor.white.setFill(); NSBezierPath(rect: NSRect(x: 0, y: 0, width: 1340, height: 335)).fill()
    ("MacSense 2026" as NSString).draw(
        at: NSPoint(x: 80, y: 112),
        withAttributes: [.font: NSFont.systemFont(ofSize: 102, weight: .bold), .foregroundColor: NSColor.black])
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])?.write(to: file)
}
@MainActor func verifyV4(_ h: Hub, _ base: URL, _ expect: (Bool, String) -> Void) async {
    guard testing else { return }
    let now = Date()
    let oldLog = h.log
    let oldPrefs = h.plus
    defer { h.plus = oldPrefs; h.log = oldLog; h.page = .overview; h.finder.clear(); h.save() }
    expect(h.log.records?.count == 1, "incident snapshot for sustained load")
    expect(Ticks(busy: 80, idle: 20).load(Ticks(busy: 80, idle: 20)) == nil, "CPU duplicate ticks rejected")
    var points = [Sample]()
    for i in 0...12 {
        var sample = Sample(Live())
        sample.date = now.addingTimeInterval(Double(i - 12) * 300)
        sample.cpu = 10; sample.ac = false; sample.battery = 90 - i
        sample.apps = [
            AppReading(
                bundle: "test", name: "Sample", pid: 1, version: "2", memory: i == 12 ? 720000000 : 290000000, cpu: 16,
                launch: nil)
        ]
        points.append(sample)
    }
    expect(PersonalStats.hours(points, level: 60, cpu: 12, now: now) == 5, "battery forecast with comparable workload")
    expect(PersonalStats.hours(points, level: 60, cpu: 70, now: now) == nil, "exclude unrelated workload")
    var plugged = points; for idx in plugged.indices { plugged[idx].ac = true }
    expect(PersonalStats.hours(plugged, level: 60, cpu: 10, now: now) == nil, "exclude connected charger")
    expect(
        Moment.compact(points, at: now).count == 1 && Moment.compact(points, at: now).first?.apps == nil,
        "short incident context excludes app inventory")
    var book = Diary(); book.samples = points
    expect(
        PersonalStats.highlights(book, now: now).contains { $0.title.contains("Sample") },
        "memory versus personal median")
    for n in [2000, 300] {
        book.notes.append(
            Note(date: now.addingTimeInterval(-Double(n)), icon: "cable.connector", text: "Подключено · Test USB"))
        book.notes.append(Note(date: now.addingTimeInterval(-Double(n) + 50), icon: "speaker.wave.2", text: "Выход"))
    }
    expect(
        PersonalStats.highlights(book, now: now).contains { $0.title.contains("Test USB") },
        "repeat USB then audio changes")
    expect(PersonalStats.connections(now, notes: book.notes).count == 2, "nearby events only")
    expect(PersonalStats.connections(now.addingTimeInterval(-3000), notes: book.notes).isEmpty, "no events from future")
    let report = "{\"app_name\":\"Sample\"}\n{\"exception\":{\"type\":\"EXC_BAD_ACCESS\"}}"
    expect(
        CrashDigest.parse(report, file: base.appendingPathComponent("file.ips"), fallback: now)?.detail.contains(
            "памяти") == true, "IPS crash interpretation")
    expect(
        CrashDigest.parse("{}", file: base.appendingPathComponent("stats.ips"), fallback: now) == nil,
        "ignore non-crash IPS reports")
    expect(
        CrashDigest.parse("Process: Test", file: base.appendingPathComponent("x.hang"), fallback: now)?.code == "HANG",
        "hang fallback")
    let related = [
        CrashDigest(
            name: "Demo", date: now, code: "SIGABRT", detail: "", file: base.appendingPathComponent("1.ips"),
            bundle: "app.test"),
        CrashDigest(
            name: "Demo", date: now.addingTimeInterval(-60), code: "SIGABRT", detail: "",
            file: base.appendingPathComponent("2.ips"), bundle: "app.test"),
    ]
    let change = Note(date: now.addingTimeInterval(-500), icon: "app", text: "Версия app.test · 1 → 2")
    expect(
        CrashDigest.repeated(related, notes: book.notes + [change]).count == 2,
        "repeated crashes after same app update and USB")
    let foreign = Note(date: change.date, icon: "app", text: "Версия app.test.alt · 1 → 2")
    expect(CrashDigest.repeated(related, notes: [foreign]).isEmpty, "unrelated version change ignored")
    let traffic =
        ",bytes_in,bytes_out,\nApp.1,15000,6000,\n,bytes_in,bytes_out,\nApp.1,85,12,\nApp.2,15,12,\nIdle.3,0,0,"
    expect(AppTraffic.parse(traffic)?.first?.total == 124, "per process traffic uses delta not initial totals")
    expect(
        AppTraffic.parse(traffic)?.count == 1 && AppTraffic.parse("bad") == nil,
        "traffic coalesces instances and skips idle rows")
    expect(
        Health4.backupDate("2026-03-19-204030.backup") != nil && Health4.backupDate("No backups") == nil,
        "backup date and unavailable state")
    var before = Live(), after = Live()
    before.battery = Battery(percent: 21, ac: true, charging: false)
    after.battery = Battery(percent: 19, ac: false, charging: false)
    before.usb = []; after.usb = [Peripheral(id: "1", name: "Demo", detail: "", icon: "")]
    let events = When4.events(old: before, now: after, previous: [1], displays: [1, 2])
    expect(Set(events) == Set([.monitor, .usb, .battery, .low]), "rules detect separate changes")
    expect(
        When4.events(old: after, now: after, previous: [1, 2], displays: [1, 2]).isEmpty, "no repeat on steady state")
    expect(Cluster4.allCases.flatMap(\.tabs).count == 14, "all center routes")
    expect(SearchHit.results("Проверить Mac", notes: []).first?.command == .refresh, "command search")
    expect(SearchHit.results("похожие фотографии", notes: []).first?.section == .photos, "feature search")
    expect(
        PanelGroup.route("local.macsense.commands.timer") == (.timer) && PanelGroup.route("unknown.timer") == nil,
        "Spotlight only accepts known commands")
    expect(
        WordFilter.lines.format(" Один\nдва   три ") == "Один два три" && WordFilter.list.format("я\nон\nя") == "я\nон",
        "plain text operations")
    expect(
        !h.inspection.watching && !h.finder.observe && !h.toolkit.clipOn && h.plus.panels.isEmpty && !h.plus.spotlight,
        "opt-in defaults")
    h.visit(.text)
    h.configureSections([.text, .cases])
    expect(h.location == .memory && !h.plus.has(.cases), "disabled modules move selection")
    h.visit(.text)
    expect(h.overlay?.id == "configure", "hidden module opens preferences")
    h.overlay = nil
    h.configureSections([])
    h.select(SearchHit.results("похожие фотографии", notes: [])[0])
    expect(h.location == .photos && h.page == .center, "command palette opens selected module")
    h.execute(.report)
    expect(h.location == .memory, "command opens memory summary")
    h.plus.ruleList = [Scenario(trigger: .low, action: .notify, uid: nil, label: "Test")]
    h.plus.panels = [.dock]; h.plus.mode = .rest
    h.save(); h.flush()
    let fresh = Hub()
    expect(
        fresh.plus.ruleList.first?.trigger == .low && fresh.plus.mode == .rest && fresh.plus.panels.contains(.dock),
        "rules and preferences round trip")
    do {
        let archived = try JSONEncoder().encode(Diary())
        expect(
            try JSONDecoder().decode(Diary.self, from: archived).plus == nil, "read v0.3 journal without extra fields")
        try await checkFixtures4(h, base, expect)
    } catch { print("V4 fixture error", error); expect(false, "v4 fixtures") }
}

@MainActor private func checkFixtures4(_ h: Hub, _ base: URL, _ expect: (Bool, String) -> Void) async throws {
    let fm = FileManager.default
    let root = base.appendingPathComponent("V4", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    let file = root.appendingPathComponent("example.txt"), image = root.appendingPathComponent("text.png")
    let data = Data("Файл".utf8)
    try data.write(to: file)
    try data.write(to: root.appendingPathComponent("unfinished.part"))
    try imageWithText(image)
    let list = try Received.index(root)
    expect(list.count == 2, "exclude partially downloaded files")
    h.finder.stash([file, file, image]); expect(h.finder.shelf.count == 2, "shelf de-duplicates URLs")
    let plan = try FileSorter.plan(list)
    expect(
        plan.count == 2 && plan.contains { $0.new.deletingLastPathComponent().lastPathComponent == "Изображения" },
        "plan by content type")
    try FileSorter.commit(plan)
    expect(plan.allSatisfy { FileStamp($0.new) == $0.stamp }, "sort preserves files")
    try FileSorter.commit(plan.reversed().map(\.reversed))
    expect(try Data(contentsOf: file) == data, "undo sorting")
    try data.write(to: plan[0].new)
    var rejected = false
    do { try FileSorter.commit(plan) } catch { rejected = true }
    expect(rejected && FileStamp(file) != nil && FileStamp(image) != nil, "sort refuses collision before first move")
    try fm.removeItem(at: plan[0].new)
    let other = root.appendingPathComponent("Other.png")
    try fm.copyItem(at: image, to: other)
    let (bins, total) = try PhotoKey.groups(root)
    expect(total == 2 && bins.first?.count == 2, "similar photo grouping")
    if let group = bins.first, let photo = group.first, group.contains(where: { $0.state.previewOnly }) {
        var refused = false
        do { try PhotoTrash8(group: group, keep: photo).validate() } catch { refused = true }
        expect(refused, "synced photo group can only be previewed")
    }
    let key = PhotoKey(code: 42, red: 12, green: 22, blue: 30, aspect: 1)
    expect(
        !key.matches(PhotoKey(code: 42, red: 220, green: 130, blue: 201, aspect: 1)),
        "similarity checks color beyond edges")
    let pdf = root.appendingPathComponent("result.pdf")
    try PhotoKey.merge([image, other], to: pdf)
    expect(
        PDFDocument(url: pdf)?.pageCount == 2 && FileStamp(image) != nil,
        "merge photo album without modifying originals")
    let linkRoot = root.appendingPathComponent("AliasTest", isDirectory: true)
    try fm.createDirectory(at: linkRoot, withIntermediateDirectories: false)
    try data.write(to: linkRoot.appendingPathComponent("a.txt"))
    let before = try FileSorter.plan(Received.index(linkRoot))
    try fm.createSymbolicLink(at: before[0].new.deletingLastPathComponent(), withDestinationURL: root)
    rejected = false
    do { try FileSorter.commit(before) } catch { rejected = true }
    expect(rejected && FileStamp(before[0].old) != nil, "sort rejects changed destination symlink")
    do {
        let text = try await Task.detached { try MediaTools.readText(image) }.value
        expect(text.lowercased().contains("macsense") && text.contains("2026"), "Vision OCR on synthetic text")
    } catch { print("OCR test error", error); expect(false, "Vision OCR") }
    do {
        let source = root.appendingPathComponent("generated.mov")
        try await shortClip(source)
        let result = try await MediaTools.compress(source, into: root)
        let movie = AVURLAsset(url: result.0)
        let tracks = try await movie.loadTracks(withMediaType: .video)
        expect(!tracks.isEmpty && (FileStamp(result.0)?.size ?? 0) > 0, "AVFoundation video export")
        expect(
            result.0 != source && (FileStamp(result.0)?.size ?? 0) < (FileStamp(source)?.size ?? 0),
            "MP4 compression preserves original")
    } catch { print("Movie test error", error); expect(false, "local video transcode") }
}
