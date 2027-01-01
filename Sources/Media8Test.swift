import AppKit
@preconcurrency import AVFoundation

private func silence8(_ url: URL) throws {
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
        let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100),
        let samples = chunk.floatChannelData?[0]
    else { throw LabFailure("audio fixture") }
    chunk.frameLength = chunk.frameCapacity
    samples.update(repeating: 0, count: Int(chunk.frameLength))
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    defer { file.close() }
    try file.write(from: chunk)
}

@MainActor func verifyMedia8(_ h: Hub, _ temp: URL, _ expect: (Bool, String) -> Void) async {
    guard testing else { return }
    let lab = h.media8
    defer { lab.stop(); lab.section = .clipboard }
    let root = temp.appendingPathComponent("Media8-\(UUID().uuidString)", isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    } catch { expect(false, "temporary media folder"); return }
    defer { try? FileManager.default.removeItem(at: root) }

    verifyPhotos8(root, expect)
    expect(!lab.listening && !lab.busy && lab.clips.isEmpty, "media history disabled by default")
    expect(
        !Clip8.allowed(["app"], types: ["org.nspasteboard.ConcealedType"], excluding: [])
            && !Clip8.allowed(["app", "excluded"], types: ["public.png"], excluding: ["excluded"])
            && Clip8.allowed(["app"], types: ["public.png"], excluding: []), "clipboard format and source exclusions")
    expect(
        (try? Clip8.files(["https://example.invalid"])) == nil
            && (try? Clip8.files(["file://example.invalid/photo.png"])) == nil, "remote paths rejected")
    do {
        let local = root.appendingPathComponent("файл.png")
        let clip = try Clip8.files([local.absoluteString])
        lab.remember(clip)
        lab.remember(clip)
        expect(
            lab.clips.count == 1 && lab.clips.first?.title == "файл.png", "local URL only, no file reads, deduplicate")
        for i in 1...17 { lab.remember(try Clip8.files([root.appendingPathComponent("\(i)").absoluteString])) }
        expect(lab.clips.count == 15 && lab.clips.first?.title == "17", "bounded media history")
        guard let ctx = Image8.context(320, 180) else { throw LabFailure("bitmap") }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 8, y: 130, width: 30, height: 30))
        guard let fixture = ctx.makeImage() else { throw LabFailure("image") }
        let png = try Image8.png(fixture)
        let imageClip = try await Clip8.image(png)
        lab.remember(imageClip)
        expect(imageClip.thumbnail?.width == 132 && lab.clips.first?.id == imageClip.id, "offline image thumbnail")
        lab.clearClips()
        expect(lab.clips.isEmpty && !lab.listening, "media clip reset")
        let begin = CGPoint(x: 0, y: 0), end = CGPoint(x: 140, y: 70)
        let blurred = try Edit8(tool: .blur, start: begin, end: end).apply(fixture)
        let arrow = try Edit8(tool: .arrow, start: begin, end: end).apply(blurred)
        let text = try Edit8(tool: .text, start: begin, end: end, label: "Текст", size: 20).apply(arrow)
        let hidden = try Edit8(tool: .cover, start: end, end: begin).apply(text)
        let cropped = try Edit8(tool: .crop, start: end, end: begin).apply(hidden)
        let a = try Image8.png(blurred), b = try Image8.png(arrow), c = try Image8.png(text)
        expect(a != png && b != a && c != b, "blur, arrow and Cyrillic caption applied to pixels")
        try await Image8.save(cropped, to: local)
        let loaded = try await Image8.open(.file(local))
        let rep = NSBitmapImageRep(cgImage: loaded)
        let gray = rep.colorAt(x: 62, y: 35)?.usingColorSpace(.deviceGray)?.whiteComponent
        expect(loaded.width == 140 && loaded.height == 70 && gray == 0, "upper-left crop, opaque mask and PNG readback")
        var rejected = false
        do { try await Image8.save(fixture, to: local) } catch { rejected = true }
        expect(rejected, "editor refuses to replace existing file")
        lab.open(.clipboard(png))
        while lab.drawing { await Task.yield() }
        lab.apply(Edit8(tool: .crop, start: begin, end: end))
        while lab.drawing { await Task.yield() }
        expect(lab.canUndo && lab.image?.width == 140, "editor applies selection")
        lab.undo()
        expect(!lab.canUndo && lab.image?.width == 320, "editor restores full image")
        lab.stop()
    } catch { print("Media8 editor error", error); expect(false, "clipboard and editor fixtures") }

    do {
        let audio = root.appendingPathComponent("silence.caf")
        try silence8(audio)
        let stamp = FileStamp(audio)
        let aac = try await Conversion8(source: audio, format: .m4a, quality: .original).run(in: root) { _ in }
        let wave = try await Conversion8(source: aac.url, format: .wav, quality: .original).run(in: root) { _ in }
        let file = try AVAudioFile(forReading: wave.url)
        expect(file.length > 0 && FileStamp(audio) == stamp && aac.url != wave.url, "silent CAF to M4A to PCM WAV")
        var rejected = false
        do { _ = try await Conversion8(source: audio, format: .mp4, quality: .hd).run(in: root) { _ in } } catch {
            rejected = true
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        expect(rejected && !files.contains { $0.hasPrefix(".MacSense-") }, "absent video rejected and staging removed")
    } catch { print("Media8 audio error", error); expect(false, "convert local audio") }
    do {
        let movie = root.appendingPathComponent("silent.mov")
        try await shortClip(movie)
        let stamp = FileStamp(movie)
        let result = try await Conversion8(source: movie, format: .mp4, quality: .hd).run(in: root) { _ in }
        let video = try await AVURLAsset(url: result.url).loadTracks(withMediaType: .video)
        expect(!video.isEmpty && result.url != movie && FileStamp(movie) == stamp, "convert video, preserve original")
    } catch { print("Media8 video error", error); expect(false, "convert local video") }
}

private func verifyPhotos8(_ parent: URL, _ expect: (Bool, String) -> Void) {
    let fm = FileManager.default
    let root = parent.appendingPathComponent("photos", isDirectory: true)
    do {
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let small = root.appendingPathComponent("small.png")
        let large = root.appendingPathComponent("large.png")
        let copy = root.appendingPathComponent("copy.png")
        func sample(_ side: Int) throws -> CGImage {
            guard let ctx = Image8.context(side, side) else { throw LabFailure("graphics") }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: side / 4, y: side / 4, width: side / 2, height: side / 2))
            guard let image = ctx.makeImage() else { throw LabFailure("sample") }
            return image
        }
        let clear = try sample(256)
        let blurry = try Edit8(tool: .blur, start: .zero, end: CGPoint(x: 256, y: 256)).apply(clear)
        expect(Photo8.focus(clear) > Photo8.focus(blurry), "edge score decreases after blur")
        try Image8.png(sample(128)).write(to: small)
        try Image8.png(clear).write(to: large)
        try fm.copyItem(at: small, to: copy)
        let (groups, count) = try PhotoKey.groups(root)
        guard let group = groups.first, group.count == 3, let first = group.first,
            let other = group.first(where: { $0.url.lastPathComponent == small.lastPathComponent })
        else {
            throw LabFailure("photo grouping")
        }
        expect(count == 3 && first.url.lastPathComponent == large.lastPathComponent, "largest sharp original suggested")
        let plan = PhotoTrash8(group: group, keep: other)
        try plan.validate()
        expect(plan.others.count == 2 && !plan.others.contains(other), "manual choice overrides suggested original")
        let stamp = FileStamp(small)
        try Image8.png(clear).write(to: copy, options: .atomic)
        expect(
            (try? plan.validate()) == nil && FileStamp(small) == stamp && FileStamp(large) != nil,
            "changed candidate blocks entire photo group before trash")
        try Image8.png(sample(128)).write(to: small, options: .atomic)
        let refreshed = try PhotoKey.groups(root).0
        guard let current = refreshed.first, let keep = current.first else { throw LabFailure("refresh") }
        let retry = PhotoTrash8(group: current, keep: keep)
        try retry.validate()
        try fm.removeItem(at: keep.url)
        try fm.createSymbolicLink(at: keep.url, withDestinationURL: retry.others[0].url)
        expect(
            (try? retry.validate()) == nil && retry.others.allSatisfy(\.current),
            "original replaced by symlink blocks entire photo group")
        let cloud = root.appendingPathComponent("Library/CloudStorage/provider", isDirectory: true)
        try fm.createDirectory(at: cloud, withIntermediateDirectories: true)
        try fm.copyItem(at: retry.others[0].url, to: cloud.appendingPathComponent("a.png"))
        let read = try PhotoKey.groups(cloud).1
        expect(read == 0, "cloud file skipped without reading pixels")
    } catch { print("Media8 photo error", error); expect(false, "photo safety checks") }
}
