import AppKit
import Darwin
import CryptoKit
import Foundation

enum CleaningClass: String, CaseIterable, Identifiable {
    case browser = "Кэш браузеров", web = "Временный кэш", logs = "Старые журналы", builds = "Файлы сборки", copies =
        "Точные копии", images = "Установщики", archives = "Архивы", large = "Крупные файлы"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .browser: "globe";
        case .web: "shippingbox";
        case .logs: "doc.text";
        case .builds: "hammer";
        case .copies: "doc.on.doc";
        case .images: "opticaldisc";
        case .archives: "doc.zipper";
        case .large: "externaldrive"
        }
    }
    var explanation: String {
        switch self {
        case .browser:
            "Файлы HTTP и скомпилированный код из кэша закрытых браузеров старше 45 дней. При следующем обращении загрузятся заново."
        case .web:
            "Фрагменты сетевого или графического кэша старше 45 дней. При необходимости приложение создаст кэш заново."
        case .logs: "Архивные журналы старше 30 дней. Сохраните нужные для диагностики."
        case .builds: "Промежуточные файлы Xcode старше 14 дней. Следующая сборка может занять больше времени."
        case .copies: "Побайтовое совпадение. Один экземпляр остаётся на месте. Проверьте имена и теги."
        case .images: "Образы дисков и установщики в загрузках старше 30 дней. Проверьте, что установка завершена."
        case .archives: "Архивы в загрузках старше 90 дней. Убедитесь, что у вас осталась нужная копия."
        case .large: "Личные файлы от 500 МБ. Размер сам по себе не означает, что файл больше не нужен."
        }
    }
    var automatic: Bool { self == .browser || self == .web || self == .logs }
}
enum DiskArea: String, CaseIterable, Identifiable {
    case personal = "Личные файлы", library = "Библиотека", applications = "Приложения", system = "Система", shared =
        "Остальное"
    var id: String { rawValue }
}
struct ScanActivity {
    var step = "Начинаем проверку"
    var count = 0
    var candidates = 0
    var skipped = 0
    var bytes: Int64 = 0
}
struct SweepOptions {
    let large: DiskSearch
    let copies: DiskSearch
    init(minimum: Int, days: Int, twinsMB: Int) {
        large = DiskSearch(kind: .large, sizeMB: minimum, days: days)
        copies = DiskSearch(kind: .twins, sizeMB: twinsMB, days: days)
    }
}
struct MacAudit {
    var review8 = [ReviewItem8]()
    var sample8: FolderSample8?
    var atlas = DiskAtlas()
    var sections = [ScanKind: [Candidate]]()
    var areas = [DiskArea: Int64]()
    var count = 0
    var files = 0
    var denied = 0
    var skipped = 0
    var ignoredLinks = 0
    var ignoredCloud = 0
    var deniedExamples = [String]()
    var entries = [Candidate]()
    var duplicates = false
    var drives = 0
    var directories = 0
    var checkedOn = Date()
    var total: Int64 { areas.values.reduce(0, +) }
    var suggested: Set<String> { Set(entries.filter { $0.group?.automatic == true }.map(\.id)) }
    var statistics: String {
        let suggestedBytes = entries.filter { $0.group?.automatic == true }.reduce(Int64.zero) { $0 + $1.size }
        let groups = CleaningClass.allCases.map { group in
            let files = entries.filter { $0.group == group }
            return "\(group.rawValue)=\(files.count)/\(files.reduce(Int64.zero){$0+$1.size})"
        }.joined(separator: " ")
        return
            "SCAN volumes=\(drives) objects=\(count) files=\(files) directories=\(directories) diskBytes=\(total) denied=\(denied) excluded=\(skipped) links=\(ignoredLinks) cloud=\(ignoredCloud) matched=\(entries.count) suggested=\(suggested.count) suggestedBytes=\(suggestedBytes) "
            + groups
    }
    func summary() -> String {
        "Проверено файлов \(files.formatted()) • папок \(directories.formatted()) • ограничений доступа \(denied)"
    }
}
struct DiskPolicy {
    let home: URL
    let prefix: String
    let now: Date
    let active: Set<String>
    init(home: URL, now: Date = Date(), active: Set<String> = []) {
        self.home = home.standardizedFileURL.resolvingSymlinksInPath(); self.now = now; self.active = active;
        self.prefix = self.home.path
    }
    static let folders: Set<String> = ["Downloads", "Desktop", "Documents", "Movies", "Music", "Pictures", "Public"]
    static let unsafeDirs: Set<String> = [
        "node_modules", "DerivedData", "Pods", "Carthage", "build", "target", "Backups.backupdb", "vendor",
        "__pycache__", "iCloud Drive", "Dropbox", "OneDrive", "Google Drive",
    ]
    static let packageExt: Set<String> = [
        "app", "photoslibrary", "photolibrary", "musiclibrary", "library", "bundle", "framework", "plugin", "appex",
        "xcodeproj", "xcworkspace", "rtfd", "pages", "keynote", "key", "numbers", "sparsebundle", "vmwarevm", "pvm",
        "utm", "imovielibrary", "fcpbundle", "backupbundle", "band", "logicx", "kext", "pkg",
    ]
    static let userTypes: Set<String> = [
        "mp4", "m4v", "mov", "avi", "mkv", "webm", "wav", "mp3", "aiff", "flac", "m4a", "jpg", "jpeg", "heic", "png",
        "tif", "tiff", "raw", "dng", "psd", "pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "zip", "rar", "7z",
        "tar", "gz", "tgz", "bz2", "xz", "xip", "iso", "dmg", "pkg", "mpg", "mpeg", "webp", "bmp", "mxf", "ts",
    ]
    func isProtected(_ path: String) -> Bool {
        let home = prefix
        if [
            "/System/Volumes", "/Volumes", "/Network", "/net", "/home", "/dev", "/cores", "/.Spotlight-V100",
            "/.fseventsd", "/.vol", "/.DocumentRevisions-V100", "/private/var/vm", "/private/var/db/diagnostics",
            "/private/var/db/uuidtext",
        ].contains(path) {
            return true
        }
        if path.hasPrefix("/Users/"), !path.hasPrefix(home + "/"), path != home, !path.hasPrefix("/Users/Shared/"),
            path != "/Users/Shared", !home.hasPrefix(path + "/")
        {
            return true
        }
        guard path.hasPrefix(home + "/") else { return false }
        let relative = path.dropFirst(home.count + 1)
        return [
            "Library/Containers", "Library/Group Containers", "Library/Mail", "Library/Messages", "Library/Keychains",
            "Library/Accounts", "Library/Safari", "Library/CloudStorage", "Library/Mobile Documents",
            "Library/IdentityServices", "Library/Calendars", "Library/HomeKit",
            "Library/Application Support/AddressBook", "Library/Application Support/MacSense", ".ssh", ".gnupg",
            ".Trash", ".password-store",
        ].contains(relative)
    }
    func area(_ path: String) -> DiskArea {
        if path.hasPrefix(prefix + "/Library/") { return .library }
        if path.hasPrefix(prefix + "/Applications/") || path.hasPrefix("/Applications/")
            || path.hasPrefix("/System/Applications/")
        {
            return .applications
        }
        if path.hasPrefix(prefix + "/") { return .personal }
        if path.hasPrefix("/Library/") { return .library }
        if path.hasPrefix("/System/") || path.hasPrefix("/private/") || path.hasPrefix("/usr/") { return .system }
        return .shared
    }
    struct Choice {
        let group: CleaningClass?
        let compare: Bool
    }
    static let browsers = [
        "Arc/User Data": "company.thebrowser.Browser",
        "Dia/User Data": "company.thebrowser.dia",
        "Google/Chrome": "com.google.Chrome",
        "BraveSoftware/Brave-Browser": "com.brave.Browser",
    ]
    // Only browser-maintained HTTP and compiled-code shards qualify. Never touch
    // profile data, service workers, extensions, cookies, cache databases or indexes.
    static func browserID(_ parts: [Substring]) -> String? {
        guard parts.count == 8, parts[0] == "Library", parts[1] == "Caches",
            let identifier = browsers[String(parts[2]) + "/" + String(parts[3])]
        else { return nil }
        let profile = parts[4]
        let suffix = profile.dropFirst(8)
        guard
            profile == "Default"
                || (profile.hasPrefix("Profile ") && !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && $0.isNumber })
        else { return nil }
        let http = parts[5] == "Cache" && parts[6] == "Cache_Data"
        let compiled = parts[5] == "Code Cache" && (parts[6] == "js" || parts[6] == "wasm")
        let name = parts[7]
        guard http || compiled, name.utf8.count == 18, ["_0", "_1", "_2", "_s"].contains(name.suffix(2)),
            name.prefix(16).allSatisfy(\.isHexDigit)
        else { return nil }
        return identifier
    }
    func choice(_ path: String, size: Int64, modified: Date, compare: Bool) -> Choice? {
        guard size > 0, path.hasPrefix(prefix + "/") else { return nil }
        let age = now.timeIntervalSince(modified)
        guard age >= 0 else { return nil }
        let rel = path.dropFirst(prefix.count + 1)
        let system = rel.hasPrefix("Library/")
        if system
            && !(rel.hasPrefix("Library/Logs/") || rel.hasPrefix("Library/Caches/")
                || rel.hasPrefix("Library/Developer/Xcode/DerivedData/"))
        {
            return nil
        }
        if !system && size < 10_000_000 && !rel.hasPrefix("Downloads/") { return nil }
        let pieces = rel.split(separator: "/")
        guard let first = pieces.first, let last = pieces.last, pieces.count >= 2,
            !pieces.contains(where: { $0.hasPrefix(".") })
        else { return nil }
        let name = last.lowercased()
        let ext = String(name.split(separator: ".").last ?? "")
        if system {
            if pieces[1] == "Caches", pieces.count >= 5, age >= 45 * day {
                if let identifier = Self.browserID(pieces) {
                    guard !active.contains(where: { $0 == identifier || $0.hasPrefix(identifier + ".") }) else {
                        return nil
                    }
                    return Choice(group: .browser, compare: false)
                }
                let owner = String(pieces[2])
                guard !active.contains(owner), owner.contains("."), !owner.hasPrefix("com.apple."),
                    !owner.hasPrefix("group."), !owner.lowercased().contains("macsense")
                else { return nil }
                let parent = pieces[pieces.count - 2]
                let web = parent == "fsCachedData" && UUID(uuidString: String(last)) != nil
                let shader =
                    ["GPUCache", "GrShaderCache", "ShaderCache"].contains(parent) && name.hasPrefix("f_")
                    && name.count >= 8 && name.dropFirst(2).allSatisfy(\.isHexDigit)
                if web || shader { return Choice(group: .web, compare: false) }
            }
            if pieces[1] == "Logs", age >= 30 * day, !rel.contains("DiagnosticReports/"),
                !rel.contains("CrashReporter/"), !active.contains(String(pieces[2]))
            {
                let rotated =
                    name.hasSuffix(".log.gz") || name.hasSuffix(".log.bz2")
                    || name.range(of: #"\.log\.[0-9]{1,5}(\.gz)?$"#, options: .regularExpression) != nil
                if rotated { return Choice(group: .logs, compare: false) }
            }
            if rel.hasPrefix("Library/Developer/Xcode/DerivedData/"), age >= 14 * day,
                !active.contains("com.apple.dt.Xcode"), ["o", "pcm", "dia", "swiftdeps", "d"].contains(ext),
                rel.contains("/Build/Intermediates.noindex/") || rel.contains("/ModuleCache.noindex/")
            {
                return Choice(group: .builds, compare: false)
            }
            return nil
        }
        guard Self.folders.contains(String(first)), Self.userTypes.contains(ext),
            !pieces.dropLast().contains(where: { part in
                Self.unsafeDirs.contains(String(part)) || part.hasPrefix("OneDrive - ") || part.hasPrefix("Dropbox (")
                    || Self.packageExt.contains(String(part.split(separator: ".").last ?? "").lowercased())
            })
        else { return nil }
        var group: CleaningClass?
        if first == "Downloads" && ["dmg", "pkg", "iso", "xip"].contains(ext) && age >= 30 * day {
            group = .images
        } else if first == "Downloads" && ["zip", "bz2", "gz", "tgz", "7z", "rar", "tar", "xz"].contains(ext)
            && age >= 90 * day
        {
            group = .archives
        } else if size >= 500_000_000 {
            group = .large
        }
        let twin = compare && size >= 10_000_000
        return group == nil && !twin ? nil : Choice(group: group, compare: twin)
    }
    func allowed(_ url: URL, stamp: FileStamp) -> Bool {
        guard ScannerEngine.inside(url, home), FileStamp(url) == stamp else { return false }
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_uid == getuid(),
            st.st_flags & UInt32(SF_DATALESS | SF_RESTRICTED | UF_IMMUTABLE | SF_IMMUTABLE | UF_HIDDEN) == 0,
            st.st_nlink == 1
        else { return false }
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .isAliasFileKey, .isSymbolicLinkKey])
        return values != nil && values?.isUbiquitousItem != true && values?.isAliasFile != true
            && values?.isSymbolicLink != true
    }
}
struct TrashedFile {
    let source: URL
    let trash: URL
    let stamp: FileStamp
    var batch: URL?
}

enum MacSweep {
    static func roots() -> [URL] {
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsInternalKey, .volumeIsReadOnlyKey]
        let extra =
            (FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: Array(keys), options: .skipHiddenVolumes) ?? []).filter {
                guard $0.path.hasPrefix("/Volumes/"), let data = try? $0.resourceValues(forKeys: keys) else {
                    return false
                }
                return data.volumeIsInternal == true && data.volumeIsLocal == true && data.volumeIsReadOnly == false
            }
        return [URL(fileURLWithPath: "/", isDirectory: true)] + extra
    }
    static func scan(
        roots: [URL], policy: DiskPolicy, compare: Bool, search: DiskSearch? = nil, together: SweepOptions? = nil,
        progress: @Sendable (ScanActivity) -> Void = { _ in }
    ) -> MacAudit {
        var output = MacAudit()
        output.duplicates = together != nil || compare || search?.kind == .twins
        var bigFiles = [Candidate]()
        var twins = [Candidate]()
        var matched = Set<String>()
        let firstStep = search?.title ?? "Содержимое внутренних дисков"
        var residue =
            (together != nil || search?.isTrace == true)
            ? ResidueIndex(home: policy.home, volumes: roots, running: policy.active) : nil
        func readable(_ url: URL, _ stamp: FileStamp) -> Bool {
            if search != nil || together != nil {
                return DiskSearch.access(url, stamp: stamp, home: policy.home) != nil
            }
            return policy.allowed(url, stamp: stamp)
        }
        var pools = [Int64: [Candidate]]()
        var indexed = [String: Candidate]()
        var lastUpdate = ProcessInfo.processInfo.systemUptime
        let home = policy.home.path + "/"
        func report(_ step: String, force: Bool = false) {
            let t = ProcessInfo.processInfo.systemUptime
            if !force && t - lastUpdate < 0.24 { return }
            lastUpdate = t
            progress(
                ScanActivity(
                    step: step, count: output.count, candidates: indexed.count, skipped: output.denied + output.skipped,
                    bytes: output.total))
        }
        for volume in roots {
            if Task.isCancelled { break }
            guard let item = strdup(volume.path) else { output.denied += 1; continue }
            defer { free(item) }
            var names: [UnsafeMutablePointer<CChar>?] = [item, nil]
            guard let tree = fts_open(&names, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
                output.denied += 1; continue
            }
            defer { fts_close(tree) }
            output.drives += 1
            report(firstStep, force: true)
            var possibleEmpty: String?
            while let record = fts_read(tree) {
                if Task.isCancelled { break }
                let node = record.pointee
                let type = Int32(node.fts_info)
                if type == FTS_DP {
                    if together != nil {
                        output.atlas.leave(Int(node.fts_level))
                        if let path = possibleEmpty,
                            let row = ReviewItem8.empty(URL(fileURLWithPath: path), home: policy.home)
                        {
                            output.review8.append(row)
                        }
                    }
                    possibleEmpty = nil; continue
                }
                possibleEmpty = nil
                output.count += 1
                if output.count % 1024 == 0 { report(firstStep) }
                if type == FTS_DNR || type == FTS_ERR || type == FTS_NS {
                    if together != nil { output.atlas.leave(Int(node.fts_level)) }
                    output.denied += 1
                    if output.deniedExamples.count < 6, let name = String(validatingCString: node.fts_path) {
                        output.deniedExamples.append(name)
                    }
                    continue
                }
                if type == FTS_SL || type == FTS_SLNONE { output.ignoredLinks += 1; continue }
                guard (type == FTS_D || type == FTS_F), let metadata = node.fts_statp?.pointee,
                    let path = String(validatingCString: node.fts_path)
                else { output.skipped += 1; continue }
                let cloud = metadata.st_flags & UInt32(SF_DATALESS) != 0
                if type == FTS_D {
                    if cloud || (node.fts_level > 0 && policy.isProtected(path)) {
                        fts_set(tree, record, FTS_SKIP)
                        if cloud { output.ignoredCloud += 1 } else { output.skipped += 1 }
                        continue
                    }
                    if together != nil {
                        output.atlas.enter(path, level: Int(node.fts_level))
                        if path.hasPrefix(home), output.review8.count < 3000, ReviewItem8.personal(path, policy.home) {
                            possibleEmpty = path
                        }
                    }
                    residue?.record(path, directory: true, allocated: 0)
                    output.directories += 1
                    continue
                }
                if cloud { output.ignoredCloud += 1; continue }
                if metadata.st_nlink > 1 { output.ignoredLinks += 1; continue }
                let size = Int64(metadata.st_size)
                let allocated = max(0, Int64(metadata.st_blocks)) * 512
                output.files += 1
                output.areas[policy.area(path), default: 0] += allocated
                if together != nil { output.atlas.account(allocated) }
                if residue != nil {
                    residue?.record(path, directory: false, allocated: allocated)
                    if together == nil { continue }
                }
                guard metadata.st_uid == getuid(),
                    (together != nil || search != nil || (path.hasPrefix(home) && allocated > 0))
                else {
                    continue
                }
                let date = Date(timeIntervalSince1970: Double(metadata.st_mtimespec.tv_sec))
                if let together {
                    if path.hasPrefix(home + "Downloads/"), output.review8.count < 5000,
                        Date().timeIntervalSince(date) >= 90 * day,
                        let row = ReviewItem8.old(URL(fileURLWithPath: path), home: policy.home, now: Date())
                    {
                        output.review8.append(row)
                    }
                    let automatic =
                        (path.hasPrefix(home) && allocated > 0)
                        ? policy.choice(path, size: size, modified: date, compare: false) : nil
                    let large = together.large.choice(path, policy: policy, volume: volume, size: size, modified: date)?
                        .group
                    let canCompare =
                        together.copies.choice(path, policy: policy, volume: volume, size: size, modified: date)?
                        .compare == true
                    guard automatic != nil || large != nil || canCompare else { continue }
                    autoreleasepool {
                        let url = URL(fileURLWithPath: path, isDirectory: false)
                        guard let snap = FileStamp(url), snap.size == size else { output.skipped += 1; return }
                        if let group = automatic?.group, policy.allowed(url, stamp: snap) {
                            indexed[path] = Candidate(
                                url: url, stamp: snap, detail: group.rawValue, group: group, onDisk: allocated)
                        }
                        if large != nil || canCompare {
                            guard let movable = DiskSearch.access(url, stamp: snap, home: policy.home) else {
                                output.skipped += 1; return
                            }
                            var row = Candidate(
                                url: url, stamp: snap, detail: large?.rawValue ?? "", group: large, onDisk: allocated)
                            row.reviewOnly = !movable
                            if large != nil { bigFiles.append(row) }
                            if canCompare { pools[size, default: []].append(row) }
                        }
                    }
                    continue
                }
                let choice: DiskPolicy.Choice
                if let search {
                    guard let pick = search.choice(path, policy: policy, volume: volume, size: size, modified: date)
                    else { continue }
                    choice = pick
                } else {
                    guard let pick = policy.choice(path, size: size, modified: date, compare: compare) else { continue }
                    choice = pick
                }
                autoreleasepool {
                    let url = URL(fileURLWithPath: path, isDirectory: false)
                    guard let stamp = FileStamp(url), stamp.size == size else { output.skipped += 1; return }
                    let readOnly: Bool
                    if search != nil {
                        guard let movable = DiskSearch.access(url, stamp: stamp, home: policy.home) else {
                            output.skipped += 1; return
                        }
                        readOnly = !movable
                    } else {
                        guard policy.allowed(url, stamp: stamp) else { output.skipped += 1; return }
                        readOnly = false
                    }
                    var row = Candidate(
                        url: url, stamp: stamp, detail: choice.group?.rawValue ?? "", group: choice.group,
                        onDisk: allocated)
                    row.reviewOnly = readOnly
                    if choice.group != nil { indexed[row.id] = row }
                    if choice.compare { pools[size, default: []].append(row) }
                }
            }
        }
        output.atlas.finish()
        if let residue {
            report("Сопоставление с установленными программами", force: true)
            let traces = residue.results { identifier in
                autoreleasepool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) != nil }
            }.sorted { $0.size == $1.size ? $0.id < $1.id : $0.size > $1.size }
            if together != nil {
                output.sections[.leftovers] = traces
            } else {
                output.entries = traces; output.checkedOn = Date(); return output
            }
        }
        let sizes = pools.filter { $0.value.count > 1 }.map(\.key).sorted(by: >)
        for (number, size) in sizes.enumerated() {
            if Task.isCancelled { break }
            let pool = pools[size] ?? []
            let step = "Поиск копий • группа \(number+1) из \(sizes.count)"
            report(step)
            var seen = [String: Candidate]()
            for var current in pool.sorted(by: { left, right in
                let a = left.stamp?.modified ?? Date.distantFuture, b = right.stamp?.modified ?? Date.distantFuture
                return a == b ? left.id < right.id : a < b
            }) {
                if Task.isCancelled { break }
                guard let stamp = current.stamp, readable(current.url, stamp),
                    let hash = ScannerEngine.digest(current.url)?.description, FileStamp(current.url) == stamp
                else { output.skipped += 1; continue }
                if let original = seen[hash], let other = original.stamp {
                    guard other.identity != stamp.identity, readable(original.url, other),
                        ScannerEngine.equal(current.url, original.url),
                        FileStamp(original.url) == other, FileStamp(current.url) == stamp
                    else { output.skipped += 1; continue }
                    indexed.removeValue(forKey: original.id)
                    current.group = .copies; current.detail = "Копия"; current.keep = original.url;
                    current.keepStamp = other
                    current.reviewOnly = current.reviewOnly || original.reviewOnly
                    if together != nil {
                        indexed.removeValue(forKey: current.id)
                        matched.insert(current.id); matched.insert(original.id)
                        twins.append(current)
                    } else {
                        indexed[current.id] = current
                    }
                } else {
                    seen[hash] = current
                }
            }
        }
        output.entries = indexed.values.sorted { $0.size == $1.size ? $0.id < $1.id : $0.size > $1.size }
        if together != nil {
            for i in bigFiles.indices where matched.contains(bigFiles[i].id) {
                bigFiles[i].reviewOnly = true
                bigFiles[i].detail = "Совпадает с другим файлом • см. «Дубликаты»"
            }
            output.sections[.large] = bigFiles.sorted { $0.size == $1.size ? $0.id < $1.id : $0.size > $1.size }
            output.sections[.twins] = twins
            output.sections[.smart] = output.entries
        }
        output.checkedOn = Date()
        if together != nil && !Task.isCancelled {
            output.sample8 = FolderSample8.make(output)
            output.review8 += ReviewItem8.developer(policy.home)
        }
        return output
    }
    static func remove(_ items: [Candidate], policy: DiskPolicy, trash: (URL) throws -> URL?) -> (
        Set<String>, [TrashedFile]
    ) {
        let retained = Set(items.compactMap { $0.keep?.path })
        var sent = Set<String>(), back = [TrashedFile]()
        for row in items {
            guard !Task.isCancelled, !sent.contains(row.id), !retained.contains(row.id),
                let stamp = row.stamp, let group = row.group, policy.allowed(row.url, stamp: stamp),
                let qualified = policy.choice(row.id, size: stamp.size, modified: stamp.modified, compare: true)
            else { continue }
            if group == .copies {
                guard qualified.compare, let keep = row.keep, let other = row.keepStamp,
                    policy.allowed(keep, stamp: other),
                    policy.choice(keep.path, size: other.size, modified: other.modified, compare: true)?.compare == true
                else { continue }
            } else if group != qualified.group || row.keep != nil {
                continue
            }
            guard row.safeToMove(in: policy.home) else { continue }
            do {
                let target = try trash(row.url)
                sent.insert(row.id)
                if let target, let after = FileStamp(target), after.identity == stamp.identity, after.size == stamp.size
                {
                    back.append(TrashedFile(source: row.url, trash: target, stamp: after))
                }
            } catch { continue }
        }
        return (sent, back)
    }
    static func restore(_ items: [TrashedFile], home: URL, active: Set<String> = []) -> [TrashedFile] {
        let fm = FileManager.default
        var emptied = Set<URL>()
        let remaining = items.filter { item in
            if let batch = item.batch {
                let relative = item.source.path.dropFirst(home.path.count + 1)
                guard let owner = DiskPolicy.browserID(relative.split(separator: "/")),
                    !active.contains(where: { $0 == owner || $0.hasPrefix(owner + ".") }),
                    ScannerEngine.inside(item.trash, batch),
                    batch.lastPathComponent.hasPrefix(BrowserBatch.title)
                else { return true }
            }
            let parent = item.source.deletingLastPathComponent()
            guard ScannerEngine.inside(item.source, home), FileSorter.safe(parent), FileStamp(item.trash) == item.stamp,
                (try? fm.attributesOfItem(atPath: item.source.path)) == nil
            else { return true }
            do {
                try fm.moveItem(at: item.trash, to: item.source)
                if let batch = item.batch {
                    var path = item.trash.deletingLastPathComponent()
                    while path.path.hasPrefix(batch.path + "/") { emptied.insert(path); path.deleteLastPathComponent() }
                    emptied.insert(batch)
                }
                return false
            } catch { return true }
        }
        BrowserBatch.removeEmpty(emptied)
        return remaining
    }
}

@MainActor extension CleanupStore {
    var policy: DiskPolicy {
        let ids = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return DiskPolicy(home: FileManager.default.homeDirectoryForCurrentUser, active: ids)
    }
    func fullScan(printSummary: Bool = false) {
        guard !testing, !moving, !scanning else { return }
        reset(); scanning = true
        let config = policy, ticket = generation
        let options: SweepOptions? = printSummary ? nil : SweepOptions(minimum: minimum, days: days, twinsMB: twinsMB)
        let search = options == nil ? query : nil
        let mode = search == nil ? compareCopies : search?.kind == .twins
        let roots = MacSweep.roots()
        let worker = Task.detached(priority: .utility) { [weak self] in
            MacSweep.scan(roots: roots, policy: config, compare: mode, search: search, together: options) {
                [weak self] change in
                Task { @MainActor in
                    guard let self, self.scanning, self.generation == ticket else { return }
                    self.activity = change
                }
            }
        }
        fullTask = worker
        Task {
            let result = await worker.value
            guard ticket == generation else { return }
            fullTask = nil; scanning = false
            if worker.isCancelled { status = "Проверка остановлена. Файлы не изменены."; return }
            if options != nil { installResults(result); return }
            audit = result
            if search != nil {
                scopedSearch = search
                report = ScanReport(
                    rows: result.entries, count: result.count, skipped: result.skipped + result.denied,
                    matches: result.entries.count)
                status = result.summary() + " • найдено " + result.entries.count.formatted()
            } else {
                selected = result.suggested
                status = result.summary()
            }
            if printSummary {
                print(result.statistics)
                fflush(stdout)
            }
        }
    }
    func sendSmart(_ selection: [Candidate], done: @escaping () -> Void) {
        guard !testing, kind == .smart, !moving, !scanning, let audit, !selection.isEmpty else { return }
        let current = Dictionary(audit.entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard
            selection.allSatisfy({ item in
                selected.contains(item.id) && current[item.id]?.stamp == item.stamp
                    && current[item.id]?.keepStamp == item.keepStamp && current[item.id]?.group == item.group
            })
        else { status = "Список изменился. Проверьте выбор повторно."; return }
        moveMessage = "Повторная проверка и перенос файлов…"
        moving = true
        let config = policy
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                MacSweep.commit(selection, policy: config) { url in
                    var result: NSURL?
                    try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                    return result as URL?
                }
            }.value
            let moved = result.moved, back = result.undo
            discard(moved)
            if !moved.isEmpty { returned = back }
            selected.removeAll()
            status =
                "В Корзину перемещено \(moved.count) из \(selection.count)."
                + (moved.count < selection.count ? " Изменившиеся, занятые или недоступные файлы пропущены." : "")
                + (back.count < moved.count ? " Часть файлов можно вернуть только из Finder." : "")
            if let recovery = result.recovery {
                status += " Часть кэша осталась в папке " + recovery.path + "."
            }
            moving = false; done()
        }
    }
    func putBack(_ done: @escaping () -> Void) {
        guard !testing, !moving, !scanning, !returned.isEmpty else { return }
        let last = returned, config = policy
        moveMessage = "Возвращаем файлы на прежние места…"
        moving = true
        Task {
            let left = await Task.detached(priority: .userInitiated) {
                MacSweep.restore(last, home: config.home, active: config.active)
            }.value
            returned = left
            status =
                "Возвращено \(last.count-left.count) из \(last.count)."
                + (left.isEmpty
                    ? " Для обновления списка проверьте Mac снова."
                    : " Закройте браузер и проверьте свободные имена. Изменённые файлы пропускаются.")
            moving = false; done()
        }
    }
}
