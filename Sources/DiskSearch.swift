import AppKit
import Darwin

/// User-selected criteria for a full-disk search. Unlike automatic cleanup, a search
/// may return unrecognized file types, but it never preselects any result.
struct DiskSearch {
    let kind: ScanKind
    let sizeMB: Int
    let days: Int
    static let archives: Set<String> = [
        "dmg", "pkg", "zip", "rar", "7z", "tar", "gz", "xip", "iso", "bz2", "xz", "tgz", "zst", "tbz", "txz",
    ]
    var threshold: Int64 { Int64(min(1_000_000, max(0, sizeMB))) * 1_000_000 }
    var isTrace: Bool { kind == .leftovers }
    var title: String {
        switch kind {
        case .twins: "Группировка по размеру"
        case .large: "Поиск крупных файлов и старых архивов"
        case .leftovers: "Поиск программ и их данных"
        case .smart: "Проверка хранилища"
        }
    }
    func choice(_ path: String, policy: DiskPolicy, volume: URL, size: Int64, modified: Date) -> DiskPolicy.Choice? {
        guard kind == .large || kind == .twins, size > 0 else { return nil }
        let large = size >= threshold
        guard large || (kind == .large && policy.now.timeIntervalSince(modified) >= Double(days) * day) else {
            return nil
        }
        let root: String
        if path.hasPrefix(policy.prefix + "/") {
            root = policy.prefix
        } else if path.hasPrefix("/Users/Shared/") {
            root = "/Users/Shared"
        } else if volume.path.hasPrefix("/Volumes/"), path.hasPrefix(volume.path + "/") {
            root = volume.path
        } else {
            return nil
        }
        let parts = path.dropFirst(root.count + 1).split(separator: "/")
        guard let first = parts.first, let last = parts.last,
            !["Library", "Applications", "System", "Users", "private", "Network", "Backups.backupdb"].contains(first),
            !parts.contains(where: { $0.hasPrefix(".") })
        else { return nil }
        let ext = String(last.split(separator: ".").last ?? "").lowercased()
        if !large && !Self.archives.contains(ext) { return nil }
        for part in parts.dropLast() {
            guard !DiskPolicy.unsafeDirs.contains(String(part)), !part.hasPrefix("OneDrive - "),
                !part.hasPrefix("Dropbox (")
            else { return nil }
            if let dot = part.lastIndex(of: "."),
                DiskPolicy.packageExt.contains(String(part[part.index(after: dot)...]).lowercased())
            {
                return nil
            }
        }
        if kind == .twins { return DiskPolicy.Choice(group: nil, compare: true) }
        let category: CleaningClass =
            large ? .large : (["pkg", "dmg", "iso", "xip"].contains(ext) ? .images : .archives)
        return DiskPolicy.Choice(group: category, compare: false)
    }
    /// Materialized synced files and files outside the private home can be
    /// compared, but the whole-Mac search presents them for review in Finder only.
    static func access(_ url: URL, stamp: FileStamp, home: URL) -> Bool? {
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_uid == getuid(), st.st_nlink == 1, FileStamp(url) == stamp,
            st.st_flags & UInt32(SF_DATALESS | SF_RESTRICTED | UF_HIDDEN) == 0,
            url.standardizedFileURL.resolvingSymlinksInPath().path == url.path,
            let info = try? url.resourceValues(forKeys: [
                .isUbiquitousItemKey, .isAliasFileKey, .isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey,
            ]),
            info.isSymbolicLink != true, info.isAliasFile != true,
            info.ubiquitousItemDownloadingStatus != .notDownloaded
        else { return nil }
        return info.isUbiquitousItem != true && url.path.hasPrefix(home.path + "/")
            && st.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) == 0
    }
    func isStillEligible(_ row: Candidate, policy: DiskPolicy) -> Bool {
        guard row.canMove, let stamp = row.stamp, policy.allowed(row.url, stamp: stamp),
            let pick = choice(row.id, policy: policy, volume: policy.home, size: stamp.size, modified: stamp.modified)
        else { return false }
        if kind == .twins {
            guard pick.compare, row.group == .copies, let keeper = row.keep, let retained = row.keepStamp,
                policy.allowed(keeper, stamp: retained),
                choice(
                    keeper.path, policy: policy, volume: policy.home, size: retained.size, modified: retained.modified)?
                    .compare == true
            else { return false }
            return true
        }
        return kind == .large && row.keep == nil && pick.group == row.group
    }
}

/// Candidate residue is an indication for review, never a deletion rule.
/// A missing Launch Services entry alone is not proof of uninstallation.
struct ResidueIndex {
    private struct Entry {
        let url: URL
        let identifier: String
        let label: String
    }
    private var installed = Set<String>()
    private var pending = [String: Entry]()
    private var bytes = [String: Int64]()
    private let sources: [String: String]
    private let libraries: [String]
    init(home: URL, volumes: [URL], running: Set<String>) {
        let personal = home.appendingPathComponent("Library").path
        installed = Set(running.map { $0.lowercased() })
        var bases = [personal]
        for root in volumes {
            let path = root.appendingPathComponent("Library").path
            if !bases.contains(path) { bases.append(path) }
        }
        libraries = bases.map { $0 + "/" }
        var options = [String: String]()
        for library in bases {
            for (dir, label) in [
                ("Caches", "Кэш"), ("Preferences", "Настройки"), ("Application Support", "Данные программы"),
                ("HTTPStorages", "Веб-данные"), ("Saved Application State", "Сохранённое состояние"),
                ("WebKit", "Веб-кэш"), ("Logs", "Журналы"), ("LaunchAgents", "Агент входа"),
                ("LaunchDaemons", "Системная служба"), ("Application Scripts", "Сценарии"),
                ("PreferencePanes", "Панель настроек"),
            ] {
                options[library + "/" + dir + "/"] =
                    (library == personal ? "Личная библиотека" : "Общая библиотека") + " • " + label
            }
        }
        sources = options
    }
    mutating func record(_ path: String, directory: Bool, allocated: Int64) {
        if directory
            && (path.hasSuffix(".app") || path.hasSuffix(".appex") || path.hasSuffix(".xpc")
                || path.hasSuffix(".prefPane"))
        {
            if let id = autoreleasepool(invoking: {
                Bundle(url: URL(fileURLWithPath: path, isDirectory: true))?.bundleIdentifier
            }) {
                installed.insert(id.lowercased())
            }
        }
        guard let library = libraries.first(where: { path.hasPrefix($0) }) else { return }
        let tail = path.dropFirst(library.count)
        guard let separator = tail.firstIndex(of: "/") else { return }
        let folder = String(tail[...separator])
        let root = library + folder
        guard let name = sources[root] else { return }
        let rest = tail[tail.index(after: separator)...]
        if let slash = rest.firstIndex(of: "/") {
            guard !directory else { return }
            let parent = root + String(rest[..<slash])
            if pending[parent] != nil { bytes[parent, default: 0] += allocated }
            return
        }
        if ["LaunchAgents/", "LaunchDaemons/", "Preferences/"].contains(folder)
            && (directory || !rest.hasSuffix(".plist"))
        {
            return
        }
        var id = String(rest)
        for suffix in [".plist", ".savedState", ".prefPane"] where id.hasSuffix(suffix) {
            id.removeLast(suffix.count); break
        }
        let lower = id.lowercased()
        guard id.utf8.count <= 240, id.split(separator: ".").count >= 3, !id.hasPrefix("."),
            !["com.apple.", "group.", "local.macsense.", "org.apple."].contains(where: { lower.hasPrefix($0) }),
            id.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) })
        else { return }
        pending[path] = Entry(url: URL(fileURLWithPath: path, isDirectory: directory), identifier: id, label: name)
        bytes[path] = allocated
    }
    func results(registered: (String) -> Bool) -> [Candidate] {
        var checked = [String: Bool]()
        var candidates = [Candidate]()
        for (path, entry) in pending {
            if Task.isCancelled { return [] }
            let id = entry.identifier, key = id.lowercased()
            let present: Bool
            if let cached = checked[key] {
                present = cached
            } else {
                present =
                    installed.contains(key) || installed.contains(where: { key.hasPrefix($0 + ".") }) || registered(id)
                checked[key] = present
            }
            guard !present else { continue }
            candidates.append(
                Candidate(url: entry.url, stamp: nil, detail: entry.label + " • " + id, onDisk: bytes[path]))
        }
        return candidates
    }
}

extension DiskSearch {
    func send(_ rows: [Candidate], policy: DiskPolicy, trash: (URL) throws -> URL?) -> CleanupOutcome {
        var output = CleanupOutcome()
        let kept = Set(rows.compactMap { $0.keep?.path })
        for row in rows {
            if Task.isCancelled { break }
            guard !kept.contains(row.id), !output.moved.contains(row.id), let before = row.stamp,
                isStillEligible(row, policy: policy), row.safeToMove(in: policy.home)
            else { continue }
            do {
                let destination = try trash(row.url)
                output.moved.insert(row.id)
                if let destination, let stamp = FileStamp(destination), stamp.identity == before.identity,
                    stamp.size == before.size
                {
                    output.undo.append(TrashedFile(source: row.url, trash: destination, stamp: stamp))
                }
            } catch { continue }
        }
        return output
    }
}
