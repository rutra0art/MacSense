import AppKit
import Metal

// Render into an off-screen HDR texture. No windows, gamma changes or display transactions.
@MainActor private func probeHDR5() -> Bool {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
        let command = queue.makeCommandBuffer()
    else { return false }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba16Float, width: 4, height: 4, mipmapped: false)
    descriptor.usage = [.renderTarget]
    descriptor.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: descriptor), EDREmitter.encode(command, texture, level: 1.75)
    else { return false }
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { return false }
    var values = [UInt16](repeating: 0, count: 64)
    values.withUnsafeMutableBytes { dst in
        if let address = dst.baseAddress {
            texture.getBytes(address, bytesPerRow: 32, from: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0)
        }
    }
    // IEEE 754 binary16 encodings for 1.75 and 1.0, including Intel builds without native Float16.
    return values[0] == 0x3f00 && values[63] == 0x3c00
}
@MainActor func verifyV5(_ h: Hub, _ base: URL, _ expect: (Bool, String) -> Void) async {
    guard testing else { return }
    expect(CleanupStore().kind == .smart, "whole Mac is the default storage view")
    expect(SearchHit.results("умная очистка", notes: []).first?.scan == .smart, "smart storage search")
    expect(SearchHit.results("яркость HDR", notes: []).first?.page == .screen, "HDR and display search")
    expect(MacSweep.roots().first?.path == "/", "whole Mac starts at the root volume")
    let fm = FileManager.default
    do {
        let home = base.appendingPathComponent("V5", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let now = Date()
        let policy = DiskPolicy(home: home, now: now)
        let busy = DiskPolicy(home: home, now: now, active: ["com.example.Mock", "com.apple.dt.Xcode"])
        func make(_ relative: String, days: Double = 121, data: Data = Data(repeating: 42, count: 8192)) throws -> URL {
            let file = home.appendingPathComponent(relative)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-days * day)], ofItemAtPath: file.path)
            return file
        }
        let cache = try make("Library/Caches/com.example.Mock/fsCachedData/" + UUID().uuidString)
        let gpu = try make("Library/Caches/com.example.Mock/GPUCache/f_00ddab")
        let log = try make("Library/Logs/Sample/logs.log.2.gz", days: 35)
        let build = try make("Library/Developer/Xcode/DerivedData/App/Build/Intermediates.noindex/main.o", days: 18)
        let installer = try make("Downloads/Test.dmg", days: 31)
        let archive = try make("Downloads/Old.zip")
        _ = try make("Downloads/New.dmg", days: 25)
        _ = try make("Library/Logs/Sample/current.log")
        _ = try make("Library/Logs/DiagnosticReports/fault.log.gz")
        _ = try make("Library/Caches/com.example.Mock/records.db")
        _ = try make("Library/Caches/com.apple.Sample/fsCachedData/" + UUID().uuidString)
        _ = try make("Library/Mail/Letters.db")
        _ = try make("Downloads/.hidden/Private.zip")
        _ = try make("Downloads/Project.app/Private.dmg")
        _ = try make("Downloads/OneDrive - Test/Private.dmg")
        let hard = try make("Downloads/Linked.dmg")
        try fm.linkItem(at: hard, to: home.appendingPathComponent("Downloads/Other.dmg"))
        try fm.createSymbolicLink(at: home.appendingPathComponent("Downloads/Link.zip"), withDestinationURL: archive)
        let bytes = Data(repeating: 0x55, count: 10_100_000)
        let older = try make("Downloads/Alpha.zip", days: 125, data: bytes)
        let newer = try make("Documents/Beta.mov", days: 55, data: bytes)
        _ = try make("Documents/Movie.mp4", days: 55, data: Data(repeating: 0x41, count: bytes.count))
        let first = MacSweep.scan(roots: [home], policy: policy, compare: false)
        expect(
            first.total > 0 && first.files > 0 && first.directories > 0 && first.drives == 1,
            "whole Mac accounting from allocated blocks")
        expect(
            first.ignoredLinks == 3 && first.skipped >= 1 && first.denied == 0,
            "skip hard links, symbolic links and private directories")
        expect(
            first.suggested == Set([cache.path, gpu.path, log.path]), "only stale caches and rotated logs preselected")
        expect(
            Set(first.entries.map(\.id)) == Set([cache, gpu, log, build, installer, archive, older].map(\.path)),
            "ignore recent, protected, active log and unknown data")
        expect(
            first.entries.first { $0.url == installer }?.group == .images
                && first.entries.first { $0.url == archive }?.group == .archives,
            "classify installers and archives by age")
        expect(first.entries.first { $0.url == build }?.group == .builds, "manual Xcode build artifacts")
        expect(
            policy.choice(home.path + "/Movies/File.mov", size: 500_000_000, modified: now, compare: false)?.group
                == .large, "large personal media reviewed manually")
        expect(
            policy.choice("/System/Downloads/Test.dmg", size: 600_000_000, modified: .distantPast, compare: true)
                == nil, "nothing outside the home can qualify")
        expect(
            policy.isProtected("/System/Volumes") && policy.isProtected(home.path + "/Library/CloudStorage")
                && policy.isProtected(home.path + "/.ssh"), "exclude aliases of data volume, cloud and credentials")
        let second = MacSweep.scan(roots: [home], policy: policy, compare: true)
        let twins = second.entries.filter { $0.group == .copies }
        expect(
            twins.count == 1 && twins.first?.url == newer && twins.first?.keep == older,
            "byte equality, distinct files of same size and oldest survivor")
        expect(
            !second.entries.contains { $0.url == older } && second.suggested == first.suggested,
            "keeper removed from every cleanup group")
        let safe = first.entries.filter { [cache, gpu, build].contains($0.url) }
        let skipped = MacSweep.remove(safe, policy: busy) { _ in
            expect(false, "no active application cleanup"); return nil
        }
        expect(safe.count == 3 && skipped.0.isEmpty, "applications starting after scan protected")
        guard let old = first.entries.first(where: { $0.url == archive }),
            let item = first.entries.first(where: { $0.url == installer })
        else { expect(false, "fixture candidates"); return }
        let trash = base.appendingPathComponent("MockBin", isDirectory: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        func fakeTrash(_ source: URL) throws -> URL? {
            let dest = trash.appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: source, to: dest)
            return dest
        }
        let result = MacSweep.remove([old, old], policy: policy, trash: fakeTrash)
        expect(
            result.0 == [archive.path] && result.1.count == 1 && !fm.fileExists(atPath: archive.path),
            "mock trash, single selected item moved once")
        _ = try make("Downloads/Old.zip", days: 0, data: Data([1]))
        let collision = MacSweep.restore(result.1, home: home)
        expect(
            collision.count == 1 && (try? Data(contentsOf: archive)) == Data([1]), "restore cannot replace a new file")
        try fm.moveItem(at: archive, to: trash.appendingPathComponent("occupied"))
        expect(
            MacSweep.restore(collision, home: home).isEmpty && FileStamp(archive) == old.stamp,
            "undo last batch into vacant original paths")
        try Data([1]).write(to: installer)
        expect(
            MacSweep.remove([item], policy: policy, trash: fakeTrash).0.isEmpty
                && fm.fileExists(atPath: installer.path), "changed installer protected")
        try Data([8]).write(to: older)
        expect(
            MacSweep.remove(twins, policy: policy, trash: fakeTrash).0.isEmpty && fm.fileExists(atPath: newer.path),
            "changed survivor prevents removal")
        _ = try make("Downloads/Alpha.zip", days: 125, data: bytes)
        _ = try make("Downloads/Test.dmg", days: 31)
        let chrome = try make("Library/Caches/Google/Chrome/Default/Cache/Cache_Data/0123456789abcdef_0")
        let otherProfile = try make("Library/Caches/Google/Chrome/Profile 1/Code Cache/js/0123456789abcdef_0")
        let arc = try make("Library/Caches/Arc/User Data/Default/Code Cache/wasm/abcdef0123456789_1")
        _ = try make("Library/Caches/Google/Chrome/Default/Cache/Cache_Data/index")
        _ = try make("Library/Caches/Google/Chrome/Default/Cache/Cache_Data/abcdef0123456789_0", days: 5)
        _ = try make("Library/Caches/Google/Chrome/Default/Cache/Cache_Data/0000000000000000_5")
        _ = try make("Library/Caches/Google/Chrome/Default/Service Worker/CacheStorage/0123456789abcdef_0")
        _ = try make("Library/Caches/Unknown/User Data/Default/Code Cache/wasm/0123456789abcdef_0")
        let browserRows = MacSweep.scan(roots: [home], policy: policy, compare: false).entries.filter {
            $0.group == .browser
        }
        let browserFiles = [chrome, otherProfile, arc]
        expect(
            Set(browserRows.map(\.id)) == Set(browserFiles.map(\.path)),
            "only old data shards in recognized browser caches qualify")
        let open = DiskPolicy(home: home, now: now, active: ["com.google.Chrome", "company.thebrowser.Browser.helper"])
        let ignored = MacSweep.commit(browserRows, policy: open) { _ in
            expect(false, "reject busy browser group"); return nil
        }
        expect(
            ignored.moved.isEmpty && browserFiles.allSatisfy { FileStamp($0) != nil },
            "running browsers protected even after scan")
        let failure = MacSweep.commit(browserRows, policy: policy) { _ in throw CocoaError(.fileWriteNoPermission) }
        expect(
            failure.moved.isEmpty && failure.recovery == nil && browserFiles.allSatisfy { FileStamp($0) != nil },
            "failed cache trash restores the staged files")
        var groups = 0
        let sent = MacSweep.commit(browserRows, policy: policy) { source in
            groups += 1
            let target = trash.appendingPathComponent(source.lastPathComponent, isDirectory: true)
            try fm.moveItem(at: source, to: target)
            return target
        }
        expect(
            groups == 1 && sent.moved.count == 3 && sent.undo.count == 3,
            "one recoverable trash folder for multiple browser profiles")
        expect(
            browserFiles.allSatisfy { FileStamp($0) == nil }
                && sent.undo.allSatisfy { FileStamp($0.trash) == $0.stamp }, "grouped cache move maintains identity")
        expect(
            MacSweep.restore(sent.undo, home: home, active: open.active).count == 3,
            "no cache restore while browser is in use")
        let left = MacSweep.restore(sent.undo, home: home)
        expect(
            left.isEmpty && browserFiles.allSatisfy { FileStamp($0) != nil },
            "batch undo preserves same-named cache files across profiles")
        expect(
            sent.undo.first?.batch.map { !fm.fileExists(atPath: $0.path) } == true,
            "undo removes only empty batch folders")
        let localOnly = try make("LocalData/Museum/old.7z", days: 130)
        let recentlyAdded = try make("SideFolder/new.zip", days: 10)
        let binary = Data(repeating: 13, count: 1_234_567)
        let firstCopy = try make("LocalData/clip.unusual", days: 20, data: binary)
        let copy = try make("Some Folder/Nested/clip.binary", days: 10, data: binary)
        let excluded = try make("Other/Example.app/Contents/clip.binary", days: 1, data: binary)
        let largeQuery = DiskSearch(kind: .large, sizeMB: 1, days: 90)
        let custom = MacSweep.scan(roots: [home], policy: policy, compare: false, search: largeQuery)
        expect(
            custom.entries.contains { $0.url == localOnly && $0.group == .archives }
                && !custom.entries.contains { $0.url == recentlyAdded }, "all-disk archive age in arbitrary folders")
        expect(
            custom.entries.contains { $0.url == copy && $0.group == .large }
                && !custom.entries.contains { $0.url == excluded },
            "all-disk large arbitrary types, application packages excluded")
        expect(custom.suggested.isEmpty && !custom.duplicates, "manual large review has no automatic selections")
        let twinQuery = DiskSearch(kind: .twins, sizeMB: 1, days: 90)
        let duplicates = MacSweep.scan(roots: [home], policy: policy, compare: false, search: twinQuery)
        let pair = duplicates.entries.filter { $0.url == copy }
        expect(
            pair.count == 1 && pair.first?.keep == firstCopy && duplicates.duplicates && duplicates.suggested.isEmpty,
            "whole Mac duplicate matching across arbitrary folders")
        expect(
            !duplicates.entries.contains { $0.url == excluded || $0.url == firstCopy },
            "preserve oldest and ignore bundled copies in whole-Mac search")
        let strict = MacSweep.scan(
            roots: [home], policy: policy, compare: false, search: DiskSearch(kind: .twins, sizeMB: 50, days: 1))
        expect(strict.entries.isEmpty, "custom duplicate threshold applied to the full pass")
        let transfer = twinQuery.send(pair, policy: policy, trash: fakeTrash)
        expect(
            transfer.moved == [copy.path] && transfer.undo.count == 1 && FileStamp(firstCopy) != nil,
            "whole scan moves only reviewed duplicates in fixture")
        expect(
            MacSweep.restore(transfer.undo, home: home).isEmpty && FileStamp(copy) != nil, "whole scan undo round trip")
        try Data([2]).write(to: firstCopy)
        expect(
            twinQuery.send(pair, policy: policy, trash: fakeTrash).moved.isEmpty && FileStamp(copy) != nil,
            "whole scan rechecks survivor before transfer")
        let trace = try make("Library/HTTPStorages/org.invalid.RetiredCache/part.bin")
        let record = try make("Library/Preferences/org.invalid.RetiredSettings.plist")
        let record2 = try make("Library/Preferences/com.example.Mock.plist")
        _ = try make("Library/Preferences/com.apple.DoNotList.plist")
        let fixtureSystem = base.appendingPathComponent("InternalDisk", isDirectory: true)
        let systemFile = fixtureSystem.appendingPathComponent("Library/LaunchAgents/org.invalid.RemovedTool.plist")
        try fm.createDirectory(at: systemFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: systemFile)
        let traceQuery = DiskSearch(kind: .leftovers, sizeMB: 0, days: 0)
        let traces = MacSweep.scan(roots: [home, fixtureSystem], policy: busy, compare: false, search: traceQuery)
        expect(
            traces.drives == 2 && traces.entries.contains { $0.url == systemFile }
                && traces.entries.contains { $0.url == record }, "shared and personal libraries scanned across volumes")
        expect(
            traces.entries.contains { $0.id == trace.deletingLastPathComponent().path && $0.size > 0 },
            "sum occupied blocks in remnant folders")
        expect(
            traces.entries.allSatisfy { !$0.canMove && $0.url != record2 && !$0.id.contains("com.apple.") },
            "running and Apple components excluded, all remnants read-only")
        expect(
            traceQuery.send(traces.entries, policy: policy, trash: fakeTrash).moved.isEmpty,
            "no automatic or manual trash from unconfirmed traces")
        let routes = CleanupStore()
        for tab in [ScanKind.large, .twins, .leftovers] {
            routes.kind = tab
            expect(routes.query?.kind == tab, "primary full scan route " + tab.rawValue)
        }
        let cancelled = Task.detached {
            try? await Task.sleep(for: .milliseconds(100))
            return MacSweep.scan(roots: [home], policy: policy, compare: true)
        }
        cancelled.cancel()
        let interrupted = await cancelled.value
        expect(interrupted.entries.isEmpty, "cancellable scan does not submit incomplete recommendations")
    } catch { expect(false, "smart storage fixtures \(error.localizedDescription)") }
    let panel = h.screens
    panel.refresh(reset: true)
    guard let current = panel.current, let original = CGDisplayCopyDisplayMode(current.id) else {
        expect(false, "connected display available"); return
    }
    expect(
        current.mode.width > 0 && current.mode.height > 0 && panel.target == current.mode,
        "physical display found and active mode retained")
    expect(Set(current.rates.map(\.key)).count == current.rates.count && !current.rates.isEmpty, "unique display sizes")
    if let changed = current.rates.first(where: { $0.key != current.mode.key }) {
        panel.chooseSize(changed.key)
        expect(
            panel.target?.key == changed.key
                && CGDisplayCopyDisplayMode(current.id)?.ioDisplayModeID == original.ioDisplayModeID,
            "preview size never changes system display")
        panel.refresh(reset: true)
        expect(panel.target == current.mode, "clear unapplied size selection")
    }
    if sysName("hw.model") == "Mac16,12", current.builtIn {
        expect(
            current.native?.pixelsX == 2560 && current.native?.pixelsY == 1664 && current.air,
            "MacBook Air M4 matrix resolution is independent of UI scale")
    }
    expect(panel.brightness.map { (0...1).contains($0) } ?? true, "native brightness in range or unavailable")
    expect(panel.headroom.isFinite && panel.headroom >= 1 && current.potential >= 1, "read real EDR headroom")
    let ramp = DisplayRamp(red: [0, 0.5, 1], green: [0, 0.4, 0.9], blue: [0, 0.5, 1])
    expect(
        ramp.valid && ramp.close(to: ramp.scaled(1)) && !ramp.close(to: ramp.scaled(1.1)),
        "saved calibration detects outside changes")
    expect(!ramp.scaled(1.6).valid && !ramp.scaled(.nan).valid, "invalid or already extended calibration refused")
    expect(
        DisplayRamp.multiplier(requested: 1.6, available: 1) == 1
            && DisplayRamp.multiplier(requested: 1.6, available: 1.1) == 1.1, "gain limited to live EDR reserve")
    expect(
        DisplayRamp.multiplier(requested: .nan, available: 2) == 1
            && DisplayRamp.multiplier(requested: 4, available: 4) == 1.6, "defensive gain limits")
    let outdoor = ramp.lifted(0.65)
    expect(
        outdoor.valid && outdoor.red[1] > ramp.red[1] && outdoor.green[1] > ramp.green[1],
        "outdoor effect lightens midtones")
    expect(
        outdoor.red.first == ramp.red.first && outdoor.blue.last == ramp.blue.last
            && outdoor.green.last == ramp.green.last, "black, white and channel calibration endpoints preserved")
    let steps = (0...1024).map { Float($0) / 1024 }
    let full = DisplayRamp(red: steps, green: steps, blue: steps).lifted(1)
    expect(
        zip(full.red, full.red.dropFirst()).allSatisfy { $0 < $1 } && full.red == full.blue && full.red.max() == 1,
        "monotonic curve, no clipping and no tint")
    expect(
        ramp.close(to: ramp.lifted(0)) && ramp.close(to: ramp.lifted(.nan)) && ramp.lifted(1).close(to: ramp.lifted(2)),
        "bounded tone adjustment")
    expect(
        !LightEffect.allowsHDR(standardAir: true, potential: 2, mirrored: false),
        "Air potential EDR 2 does not unlock physical HDR boost")
    expect(
        LightEffect.allowsHDR(standardAir: false, potential: 2, mirrored: false)
            && !LightEffect.allowsHDR(standardAir: false, potential: 2, mirrored: true)
            && !LightEffect.allowsHDR(standardAir: false, potential: 1, mirrored: false),
        "real HDR route retained on eligible panels")
    expect(
        BrightnessSession.shouldReturnLight(previous: 0.6, actual: 1)
            && !BrightnessSession.shouldReturnLight(previous: 0.6, actual: 0.8)
            && !BrightnessSession.shouldReturnLight(previous: nil, actual: 1),
        "user brightness changes override automatic restore")
    panel.boost.request(current.id, mode: .sunshine)
    panel.boost.request(current.id, mode: .probe)
    expect(!panel.boost.active && !panel.boost.confirmed, "no artificial boost activity in test mode")
    let saved = DisplayRamp.read(current.id)
    print(
        "Display inspection · calibrated table \(saved?.valid == true) · normal brightness available \(panel.brightness != nil) · headroom \(panel.headroom) · potential \(current.potential)"
    )
    expect(probeHDR5(), "Metal renders extended 1.75 white without changing the display")
    panel.boost.request(current.id)
    expect(
        !panel.boost.active && !panel.light.apply(0.5, current.id) && !DisplayDesk.setMode(current.id, original)
            && !ramp.write(current.id), "no hardware changes from QA")
    if let saved {
        expect(DisplayRamp.read(current.id).map { saved.close(to: $0) } == true, "test preserves system color table")
    }
    panel.shutdown()
}
