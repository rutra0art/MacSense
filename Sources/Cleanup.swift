import AppKit
import CryptoKit
import SwiftUI
import QuickLook

enum ScanKind: String, CaseIterable, Identifiable {
    case smart = "Весь Mac"
    case large = "Крупные и старые"
    case twins = "Дубликаты"
    case leftovers = "Следы программ"
    var id: String { rawValue }
}
struct FileStamp: Equatable {
    let identity: String
    let size: Int64
    let modified: Date
    init?(_ url: URL) {
        guard url.isFileURL, let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
            (attrs[.type] as? FileAttributeType) == .typeRegular,
            let dev = attrs[.systemNumber] as? NSNumber, let ino = attrs[.systemFileNumber] as? NSNumber,
            let links = attrs[.referenceCount] as? NSNumber, links.intValue == 1,
            let bytes = attrs[.size] as? NSNumber, let date = attrs[.modificationDate] as? Date
        else { return nil }
        identity = "\(dev)-\(ino)"; size = bytes.int64Value; modified = date
    }
}
struct Candidate: Identifiable {
    let url: URL
    var stamp: FileStamp?
    var keep: URL?
    var keepStamp: FileStamp?
    var detail: String
    var group: CleaningClass?
    var onDisk: Int64?
    var size: Int64 { onDisk ?? stamp?.size ?? 0 }
    let id: String
    let browserName: String
    init(
        url: URL, stamp: FileStamp?, keep: URL? = nil, keepStamp: FileStamp? = nil, detail: String,
        group: CleaningClass? = nil, onDisk: Int64? = nil
    ) {
        self.url = url
        self.id = url.path
        self.stamp = stamp
        self.keep = keep
        self.keepStamp = keepStamp
        self.detail = detail
        self.group = group
        self.onDisk = onDisk
        if group != .browser {
            browserName = ""
        } else if id.contains("/Library/Caches/Google/Chrome/") {
            browserName = "Google Chrome"
        } else if id.contains("/Library/Caches/Arc/User Data/") {
            browserName = "Arc"
        } else if id.contains("/Library/Caches/Dia/User Data/") {
            browserName = "Dia"
        } else if id.contains("/Library/Caches/BraveSoftware/Brave-Browser/") {
            browserName = "Brave"
        } else {
            browserName = "Браузер"
        }
    }
    var reviewOnly = false
    var canMove: Bool { stamp != nil && !reviewOnly }
    func safeToMove(in folder: URL) -> Bool {
        guard canMove, let stamp, FileStamp(url) == stamp,
            ScannerEngine.inside(url, folder)
        else { return false }
        if let keep {
            guard let keepStamp, keepStamp.identity != stamp.identity,
                ScannerEngine.inside(keep, folder), FileStamp(keep) == keepStamp,
                ScannerEngine.equal(url, keep), FileStamp(keep) == keepStamp,
                FileStamp(url) == stamp
            else { return false }
        }
        return true
    }
}
struct ScanReport {
    var rows = [Candidate]()
    var count = 0
    var skipped = 0
    var partial = false
    var matches = 0
    var failed = false
    var text: String {
        if failed { return "Не удалось открыть папку. Проверьте права доступа." }
        let suffix = partial ? " • проверена часть папки" : ""
        let limit = matches > rows.count ? " • показано \(rows.count)" : ""
        return "Проверено \(count) • пропущено \(skipped) • найдено \(matches)" + limit + suffix
    }
}
enum ScannerEngine {
    static func inside(_ file: URL, _ folder: URL) -> Bool {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath().path
        let actual = file.standardizedFileURL.resolvingSymlinksInPath().path
        return root != "/" && actual.hasPrefix(root + "/") && file.standardizedFileURL.path == actual
    }
    static func digest(_ url: URL) -> SHA256.Digest? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        do {
            while !Task.isCancelled {
                guard let part = try handle.read(upToCount: 1_048_576), !part.isEmpty else { return hash.finalize() }
                hash.update(data: part)
            }
        } catch { return nil }
        return nil
    }
    static func equal(_ x: URL, _ y: URL) -> Bool {
        guard let left = try? FileHandle(forReadingFrom: x) else { return false }
        defer { try? left.close() }
        guard let right = try? FileHandle(forReadingFrom: y) else { return false }
        defer { try? right.close() }
        do {
            while !Task.isCancelled {
                let l = try left.read(upToCount: 1_048_576), r = try right.read(upToCount: 1_048_576)
                if l != r { return false }
                if l?.isEmpty != false { return true }
            }
        } catch { return false }
        return false
    }
    static func scan(folder: URL, days: Int, size: Int, kind: ScanKind) -> ScanReport {
        guard kind == .large || kind == .twins else { return ScanReport(failed: true) }
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let cutoff = Date().addingTimeInterval(-Double(days) * day)
        let (files, n, skipped, partial) = Found.scan(folder: root, cutoff: cutoff, minMB: size)
        var report = ScanReport(count: n, skipped: skipped, partial: partial, failed: n == 0 && skipped > 0)
        if kind == .large {
            for file in files {
                if Task.isCancelled { break }
                guard let snap = FileStamp(file.url), snap.size == file.size else { report.skipped += 1; continue }
                report.matches += 1
                guard report.rows.count < 200 else { continue }
                let type = file.size >= Int64(size) * 1_000_000 ? "Крупный файл" : "Старый архив или установщик"
                report.rows.append(Candidate(url: file.url, stamp: snap, detail: type))
            }
            return report
        }
        let pools = Dictionary(grouping: files.filter { $0.size > 0 && $0.size >= Int64(size) * 1_000_000 }, by: \.size)
        for size in pools.keys.sorted(by: >) {
            guard let pool = pools[size], pool.count > 1 else { continue }
            if Task.isCancelled { break }
            var originals = [SHA256.Digest: (URL, FileStamp)]()
            for item in pool.sorted(by: { a, b in
                let l = a.date ?? .distantFuture, r = b.date ?? .distantFuture
                return l == r ? a.url.path < b.url.path : l < r
            }) {
                if Task.isCancelled { break }
                guard inside(item.url, root), let stamp = FileStamp(item.url), stamp.size == size,
                    let key = digest(item.url), FileStamp(item.url) == stamp
                else { report.skipped += 1; continue }
                if let (url, orig) = originals[key] {
                    guard orig.identity != stamp.identity, equal(item.url, url), FileStamp(url) == orig,
                        FileStamp(item.url) == stamp
                    else { report.skipped += 1; continue }
                    report.matches += 1
                    if report.rows.count < 200 {
                        report.rows.append(
                            Candidate(
                                url: item.url, stamp: stamp, keep: url, keepStamp: orig,
                                detail: "Совпадает с сохранённым экземпляром"))
                    }
                } else {
                    originals[key] = (item.url, stamp)
                }
            }
        }
        return report
    }
    static func remnants() -> ScanReport {
        var report = ScanReport()
        let fm = FileManager.default
        let base = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        for (dir, caption) in [
            ("Caches", "Кэш"), ("Preferences", "Настройки"), ("Application Support", "Данные программы"),
        ] {
            let folder = base.appendingPathComponent(dir)
            guard
                let entries = try? fm.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey], options: .skipsHiddenFiles)
            else { report.skipped += 1; continue }
            for url in entries {
                if Task.isCancelled { return report }
                report.count += 1
                let id = (dir == "Preferences" ? url.deletingPathExtension() : url).lastPathComponent
                let lowered = id.lowercased()
                guard (dir != "Preferences" || url.pathExtension == "plist"),
                    id.split(separator: ".").count >= 3, !lowered.hasPrefix("com.apple."), !lowered.hasPrefix("group."),
                    !lowered.hasPrefix("local.macsense."),
                    id.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) }),
                    (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                    NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) == nil
                else { continue }
                report.matches += 1
                if report.rows.count < 200 {
                    report.rows.append(Candidate(url: url, stamp: nil, detail: caption + " • " + id))
                }
            }
        }
        report.rows.sort {
            $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
        return report
    }
    static func move(_ rows: [Candidate], in root: URL, trash: (URL) throws -> Void) -> Set<String> {
        var moved = Set<String>()
        for item in rows {
            guard !Task.isCancelled, !moved.contains(item.id), item.safeToMove(in: root) else { continue }
            do { try trash(item.url); moved.insert(item.id) } catch { continue }
        }
        return moved
    }
}

@MainActor final class CleanupStore: ObservableObject {
    @Published var kind = ScanKind.smart {
        didSet {
            guard kind != oldValue, !scanning, !moving else { return }
            if var current = audit, current.sections[kind] != nil {
                savedSelection[oldValue] = selected
                current.entries = current.sections[kind] ?? []
                present(current)
            } else {
                reset()
            }
        }
    }
    private var savedSelection = [ScanKind: Set<String>]()
    var afterAudit8: ((FolderSample8) -> Void)?
    func installResults(_ data: MacAudit) {
        if let sample = data.sample8 { afterAudit8?(sample) }
        savedSelection = [:]
        savedSelection[.smart] = Set((data.sections[.smart] ?? []).filter { $0.group?.automatic == true }.map(\.id))
        var tab = data
        tab.entries = tab.sections[kind] ?? data.entries
        present(tab)
    }
    private func present(_ data: MacAudit) {
        root = nil; scopedSearch = query; audit = data
        selected = savedSelection[kind] ?? []
        report =
            kind == .smart
            ? ScanReport()
            : ScanReport(
                rows: data.entries, count: data.count, skipped: data.denied + data.skipped, matches: data.entries.count)
        status = data.summary() + (kind == .smart ? "" : " • найдено " + String(data.entries.count))
    }
    func discard(_ moved: Set<String>) {
        guard !moved.isEmpty, var active = audit else { return }
        active.entries.removeAll { moved.contains($0.id) }
        for key in ScanKind.allCases {
            active.sections[key]?.removeAll { moved.contains($0.id) }
            savedSelection[key]?.subtract(moved)
        }
        audit = active
    }
    var query: DiskSearch? {
        guard kind != .smart else { return nil }
        return DiskSearch(kind: kind, sizeMB: kind == .twins ? twinsMB : minimum, days: days)
    }
    var scopedSearch: DiskSearch?
    @Published var days = 90
    @Published var minimum = 500
    @Published var twinsMB = 1
    @Published var report = ScanReport()
    @Published var root: URL?
    @Published var selected = Set<String>()
    @Published var status = ""
    @Published var scanning = false
    @Published var moving = false
    @Published var moveMessage = ""
    var batch: [Candidate] { report.rows.filter { selected.contains($0.id) && $0.canMove } }
    @Published var audit: MacAudit?
    @Published var activity = ScanActivity()
    @Published var compareCopies = false
    @Published var returned = [TrashedFile]()
    var fullTask: Task<MacAudit, Never>?
    var task: Task<ScanReport, Never>?
    var generation = 0
    func reset() {
        generation += 1
        savedSelection = [:]
        cancel()
        scopedSearch = nil; audit = nil; activity = ScanActivity(); root = nil; report = ScanReport(); selected = [];
        status = "";
        scanning = false
    }
    func cancel() { task?.cancel(); fullTask?.cancel() }
    func start() { fullScan() }
    func startFolder() {
        guard !testing, !moving, !scanning, kind != .smart else { return }
        var url: URL?
        if kind != .leftovers {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false
            panel.allowsMultipleSelection = false; panel.prompt = "Проверить"
            panel.message =
                kind == .twins
                ? "MacSense прочитает файлы совпадающего размера в этой папке для сравнения содержимого."
                : "Будут проверены размеры и даты в выбранной папке."
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            url = chosen.standardizedFileURL.resolvingSymlinksInPath()
            guard url?.path != "/" else { status = "Выберите отдельную папку."; return }
        }
        reset()
        root = url
        scanning = true
        let session = generation, mode = kind, age = days, size = mode == .twins ? twinsMB : minimum
        let worker = Task.detached(priority: .utility) { [url] in
            if let url { return ScannerEngine.scan(folder: url, days: age, size: size, kind: mode) }
            return ScannerEngine.remnants()
        }
        task = worker
        Task {
            let result = await worker.value
            guard session == generation else { return }
            report = worker.isCancelled ? ScanReport() : result
            status = worker.isCancelled ? "Проверка остановлена" : result.text
            task = nil; scanning = false
        }
    }
    func move(_ items: [Candidate], done: @escaping () -> Void) {
        guard !moving, !scanning, !items.isEmpty, kind != .leftovers, !testing else { return }
        if let search = scopedSearch {
            guard kind == search.kind, let audit else { return }
            let current = Dictionary(audit.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            guard
                items.allSatisfy({ r in
                    selected.contains(r.id) && current[r.id]?.canMove == true && current[r.id]?.stamp == r.stamp
                        && current[r.id]?.keepStamp == r.keepStamp && current[r.id]?.keep == r.keep
                })
            else { status = "Список изменился. Проверьте выбор снова."; return }
            moving = true
            let config = policy
            Task {
                let result = await Task.detached(priority: .userInitiated) {
                    search.send(items, policy: config) { url in
                        var target: NSURL?
                        try FileManager.default.trashItem(at: url, resultingItemURL: &target)
                        return target as URL?
                    }
                }.value
                report.rows.removeAll { result.moved.contains($0.id) }
                discard(result.moved)
                if !result.moved.isEmpty { returned = result.undo }
                selected = []
                status =
                    "В Корзину перемещено " + String(result.moved.count) + " из " + String(items.count)
                    + ". Изменённые и недоступные файлы пропускаются."
                moving = false; done()
            }
            return
        }
        guard let root else { return }
        moving = true
        Task {
            let moved = await Task.detached(priority: .utility) {
                ScannerEngine.move(items, in: root) { url in
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
            }.value
            report.rows.removeAll { moved.contains($0.id) }
            selected = []
            status =
                "В Корзине \(moved.count) из \(items.count)."
                + (moved.count < items.count ? " Изменённые и недоступные файлы пропущены." : "")
            moving = false
            done()
        }
    }
}
