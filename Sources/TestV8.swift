import Foundation
import CryptoKit
import SwiftUI

@MainActor func verifyV8(_ h: Hub, _ temp: URL, _ expect: (Bool, String) -> Void) async {
    guard testing else { return }
    expect(
        Hub.cadence(visible: false, page: .load, extra: nil, quick: false, livePanel: false) == 60
            && Hub.cadence(visible: true, page: .load, extra: nil, quick: false, livePanel: false) == 5
            && Hub.cadence(visible: true, page: .files, extra: nil, quick: false, livePanel: false) == 30
            && Hub.cadence(visible: true, page: .overview, extra: nil, quick: false, livePanel: false) == 10,
        "adaptive polling per screen and visibility")
    let row = "2026-03-07 10:11:12 +0300  Wake   Wake from Normal Sleep"
    var stream = SleepEvent.Filter()
    for b
        in ("2026-03-07 10:11:12 +0300  Assertions  x\n" + row + "\n" + String(repeating: "z", count: 33000) + "\n"
        + row).utf8
    { stream.append(Data([b])) }
    stream.finishLine()
    expect(
        String(decoding: stream.kept, as: UTF8.self) == row + "\n" + row + "\n",
        "incremental sleep log filter handles boundaries and final record")

    expect(
        LayoutRepair8.fix("Ghbdtn") == "Привет" && LayoutRepair8.fix("руддщ") == "hello",
        "automatic English and Russian layout repair")
    expect(
        LayoutRepair8.fix(LayoutRepair8.english, toRU: true) == LayoutRepair8.russian
            && LayoutRepair8.fix("123 🐋") == "123 🐋", "layout mapping shifts and Unicode")
    expect(
        h.keys8.active.isEmpty && h.keys8.pairs.isEmpty && Keys8.codes.count == 26, "keyboard changes are initially off"
    )
    let a = TaskGPU8(pid: 8, token: 5, ns: 500)
    let b = TaskGPU8(pid: 8, token: 5, ns: 500000500)
    expect(TaskGPU8.rate([a], [b], 2) == 25 && TaskGPU8.rate([a], [b], 120) == nil, "GPU time delta and sleep interval")
    expect(TaskGPU8.rate([a], [TaskGPU8(pid: 8, token: 6, ns: 700)], 2) == nil, "GPU PID reuse ignored")
    let now = Date()
    let past = FolderSample8(
        date: now.addingTimeInterval(-day), paths: ["/A": 100, "/A/B": 50, "/C": 12, "/D": 3], denied: 0)
    let current = FolderSample8(date: now, paths: ["/A": 110, "/A/B": 60, "/C": 3, "/Other": 25], denied: 1)
    let changes = current.changes(past)
    expect(
        changes.map(\.id) == ["/A/B", "/C"] && changes.map(\.size) == [10, -9],
        "growth comparison excludes missing and redundant parent")
    var diary = Diary()
    diary.diskHistory8 = [past, current]; diary.trim(now.addingTimeInterval(35 * day))
    expect(diary.diskHistory8?.count == 1, "expired folder summaries trimmed")
    expect(
        SignedRelease8.newer("0.10.0", than: "0.9.9") && !SignedRelease8.newer("0.8.0", than: "0.8.0")
            && !SignedRelease8.newer("0.8.1b", than: "0.8.0") && !SignedRelease8.newer("9../", than: "0.8.0"),
        "signed channels reject malformed versions and downgrades")
    let fm = FileManager.default
    do {
        let home = temp.appendingPathComponent("V8", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        let data = Data("fixture".utf8)
        let bytes = try key.signature(for: Data("MacSense update 1.0.0\n".utf8) + data) + data
        expect(
            SignedRelease8.verify(bytes, version: "1.0.0", key: pub)
                && !SignedRelease8.verify(bytes, version: "1.0.1", key: pub), "version bound to signed package")
        expect(
            !SignedRelease8.verify(bytes + Data([1]), version: "1.0.0", key: pub)
                && !SignedRelease8.verify(bytes, version: "1.0.0"), "modified and unknown-signer packages rejected")
        let empty = home.appendingPathComponent("Documents/Bare", isDirectory: true)
        let logs = home.appendingPathComponent(".npm/_logs", isDirectory: true)
        let download = home.appendingPathComponent("Downloads", isDirectory: true)
        for dir in [empty, logs, download] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let cache = logs.appendingPathComponent("sample.log")
        try data.write(to: cache)
        let link = home.appendingPathComponent("Documents/Shortcut")
        try fm.createSymbolicLink(at: link, withDestinationURL: empty)
        expect(
            ReviewItem8.empty(link, home: home) == nil && ReviewItem8.empty(download, home: home) == nil,
            "empty folder review rejects symlinks and standard roots")
        let old = download.appendingPathComponent("notes.txt")
        try data.write(to: old)
        let later = now.addingTimeInterval(91 * day)
        expect(
            ReviewItem8.old(old, home: home, now: now) == nil && ReviewItem8.old(old, home: home, now: later) != nil,
            "stale downloads consider recent access")
        let result = MacSweep.scan(
            roots: [home], policy: DiskPolicy(home: home), compare: false,
            together: SweepOptions(minimum: 1, days: 90, twinsMB: 1))
        guard let folder = result.review8.first(where: { $0.id == empty.path }),
            let item = result.review8.first(where: { $0.id == logs.path })
        else {
            expect(false, "empty and developer items in shared scan"); return
        }
        expect(
            folder.valid(home: home, now: now, active: []) && item.valid(home: home, now: now, active: []),
            "shared scan selects exact eligible folders")
        expect(!item.valid(home: home, now: now, active: ["npm"]), "active developer tools guard")
        try data.write(to: empty.appendingPathComponent(".hidden"))
        expect(!folder.valid(home: home, now: now, active: []), "folder no longer empty is protected")
        let release = home.appendingPathComponent("MacSense-8.8.8.msupdate")
        try bytes.write(to: release)
        do { _ = try SignedRelease8.find(in: home); expect(false, "untrusted automatic update blocked") } catch {
            expect(true, "untrusted automatic update blocked")
        }
        let before = home.appendingPathComponent("prior", isDirectory: true)
        let after = home.appendingPathComponent("updated", isDirectory: true)
        for dir in [before, after] { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
        let marker = before.appendingPathComponent("original")
        try data.write(to: marker)
        expect(
            SignedRelease8.exchange(before, after) && FileStamp(marker) == nil && SignedRelease8.exchange(before, after)
                && FileStamp(marker) != nil, "atomic swap and rollback of synthetic update folders")
        if let source = ProcessInfo.processInfo.environment["MS_RELEASE8"] {
            let packet = try Data(contentsOf: URL(fileURLWithPath: source))
            let release = SignedRelease8(version: SignedRelease8.current, archive: packet)
            let path = home.appendingPathComponent("stage", isDirectory: true)
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
            let candidate = try release.extract(to: path)
            expect(
                SignedRelease8.validBundle(candidate, version: SignedRelease8.current),
                "release channel package unpacks and validates")
        }
    } catch { expect(false, "v8 fixture • " + error.localizedDescription) }
}
