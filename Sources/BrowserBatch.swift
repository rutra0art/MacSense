import AppKit
import Darwin

/// Only recognizable, replaceable browser cache entries pass through this staging folder.
/// Personal files always use the Finder trash operation separately, without staging.
struct BrowserBatch {
    static let title = "MacSense — кэш браузеров — "
    let home: URL
    let folder: URL
    private var created = Set<URL>()
    private var running = Set<String>()
    private var refreshed: TimeInterval = -1
    init(_ home: URL) {
        self.home = home
        folder = home.appendingPathComponent(Self.title + UUID().uuidString, isDirectory: true)
    }
    static func removeEmpty(_ folders: Set<URL>) {
        for dir in folders.sorted(by: { $0.path.count > $1.path.count }) {
            // rmdir is deliberately non-recursive and only accepts empty directories.
            _ = rmdir(dir.path)
        }
    }
    func tidy() { Self.removeEmpty(created) }
    mutating func stage(_ url: URL, checkLive: Bool) throws -> URL? {
        let components = url.path.dropFirst(home.path.count + 1).split(separator: "/")
        guard let id = DiskPolicy.browserID(components) else { throw CocoaError(.fileWriteNoPermission) }
        if checkLive {
            let time = ProcessInfo.processInfo.systemUptime
            if time - refreshed > 0.3 {
                running = Set(
                    DiskPolicy.browsers.values.filter {
                        !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
                    })
                refreshed = time
            }
            guard !running.contains(id) else { throw CocoaError(.fileWriteNoPermission) }
        }
        let fm = FileManager.default
        var destination = folder
        func ensure(_ dir: URL, created: inout Set<URL>) throws {
            guard !created.contains(dir) else { return }
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            created.insert(dir)
        }
        try ensure(folder, created: &created)
        for part in components.dropFirst(2).dropLast() {
            destination.appendPathComponent(String(part), isDirectory: true)
            try ensure(destination, created: &created)
        }
        destination.appendPathComponent(url.lastPathComponent, isDirectory: false)
        guard ScannerEngine.inside(destination, home), FileSorter.safe(folder),
            ScannerEngine.inside(destination, folder),
            renamex_np(url.path, destination.path, UInt32(RENAME_EXCL)) == 0
        else { throw CocoaError(.fileWriteUnknown) }
        return destination
    }
}
struct CleanupOutcome {
    var moved = Set<String>()
    var undo = [TrashedFile]()
    var recovery: URL?
}
extension MacSweep {
    static func commit(_ selection: [Candidate], policy: DiskPolicy, trash: (URL) throws -> URL?) -> CleanupOutcome {
        let direct = selection.filter { $0.group != .browser }
        let (moved, back) = remove(direct, policy: policy, trash: trash)
        var result = CleanupOutcome(moved: moved, undo: back)
        let cache = selection.filter { $0.group == .browser }
        guard !cache.isEmpty else { return result }
        var stage = BrowserBatch(policy.home)
        let (prepared, records) = remove(cache, policy: policy) { url in
            try stage.stage(url, checkLive: !testing)
        }
        guard !prepared.isEmpty else { stage.tidy(); return result }
        do {
            guard prepared.count == records.count, FileSorter.safe(stage.folder),
                ScannerEngine.inside(stage.folder, policy.home), !Task.isCancelled
            else { throw CocoaError(.fileWriteUnknown) }
            let target = try trash(stage.folder)
            result.moved.formUnion(prepared)
            if let target {
                for file in records {
                    let suffix = file.trash.path.dropFirst(stage.folder.path.count + 1)
                    let location = target.appendingPathComponent(String(suffix), isDirectory: false)
                    result.undo.append(
                        TrashedFile(source: file.source, trash: location, stamp: file.stamp, batch: target))
                }
            }
        } catch {
            let failed = restore(records, home: policy.home)
            stage.tidy()
            if !failed.isEmpty || prepared.count != records.count { result.recovery = stage.folder }
        }
        return result
    }
}
