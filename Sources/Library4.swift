import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ImageIO
import PDFKit
import Darwin

enum Order4: String, CaseIterable, Identifiable {
    case date = "Сначала новые", size = "По размеру", name = "По имени"
    var id: String { rawValue }
}
struct Received: Identifiable {
    var url: URL
    let stamp: FileStamp
    let added: Date
    var id: String { url.path }
    var bucket: String {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return "Прочее" }
        if type.conforms(to: .image) { return "Изображения" }
        if type.conforms(to: .movie) { return "Видео" }
        if type.conforms(to: .audio) { return "Аудио" }
        if type.conforms(to: .archive) { return "Архивы" }
        if ["dmg", "pkg"].contains(url.pathExtension.lowercased()) { return "Установщики" }
        if type.conforms(to: .text)
            || ["pdf", "docx", "pptx", "xlsx", "key", "numbers", "pages"].contains(url.pathExtension.lowercased())
        {
            return "Документы"
        }
        return "Прочее"
    }
    static func index(_ folder: URL) throws -> [Self] {
        let keys: Set<URLResourceKey> = [
            .addedToDirectoryDateKey, .isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        guard let attrs = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            attrs.isDirectory == true, attrs.isSymbolicLink != true, folder.path != "/"
        else { throw LabFailure("Папка недоступна.") }
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        guard urls.count <= 5000 else { throw LabFailure("Выберите папку до 5000 объектов.") }
        return urls.compactMap { u in
            guard !["download", "part", "crdownload", "partial", "tmp"].contains(u.pathExtension.lowercased()),
                let attr = try? u.resourceValues(forKeys: keys), attr.isRegularFile == true,
                attr.isSymbolicLink != true,
                !(attr.isUbiquitousItem == true && attr.ubiquitousItemDownloadingStatus == .notDownloaded),
                let stamp = FileStamp(u)
            else { return nil }
            return Self(url: u, stamp: stamp, added: attr.addedToDirectoryDate ?? stamp.modified)
        }.sorted { $0.added > $1.added }
    }
}
enum FileSorter {
    static func safe(_ dir: URL) -> Bool {
        guard dir.isFileURL, let info = try? FileManager.default.attributesOfItem(atPath: dir.path) else {
            return false
        }
        return (info[.type] as? FileAttributeType) == .typeDirectory
    }
    static func plan(_ files: [Received]) throws -> [RenameItem] {
        let fm = FileManager.default
        guard (1...500).contains(files.count) else { throw LabFailure("Выберите от одного до 500 файлов.") }
        return try files.map { f in
            let root = f.url.deletingLastPathComponent()
            let folder = root.appendingPathComponent(f.bucket, isDirectory: true)
            let dest = folder.appendingPathComponent(f.url.lastPathComponent)
            guard safe(root), (!fm.fileExists(atPath: folder.path) || safe(folder)), FileStamp(f.url) == f.stamp,
                (try? fm.attributesOfItem(atPath: dest.path)) == nil
            else { throw LabFailure("Файл изменился или имя занято • \(f.url.lastPathComponent)") }
            return RenameItem(old: f.url, new: dest, stamp: f.stamp)
        }
    }
    static func commit(_ items: [RenameItem]) throws {
        let fm = FileManager.default
        guard !items.isEmpty,
            items.allSatisfy({ item in
                let source = item.old.deletingLastPathComponent(), dest = item.new.deletingLastPathComponent()
                return item.old.lastPathComponent == item.new.lastPathComponent
                    && (source == dest.deletingLastPathComponent() || dest == source.deletingLastPathComponent())
                    && safe(source) && FileStamp(item.old) == item.stamp
                    && (try? fm.attributesOfItem(atPath: item.new.path)) == nil
            })
        else { throw LabFailure("Содержимое папки изменилось. Обновите список.") }
        var done = [RenameItem]()
        do {
            for item in items {
                let folder = item.new.deletingLastPathComponent()
                if !fm.fileExists(atPath: folder.path) {
                    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                }
                guard safe(folder), safe(item.old.deletingLastPathComponent()), FileStamp(item.old) == item.stamp else {
                    throw LabFailure("Путь изменён.")
                }
                try fm.moveItem(at: item.old, to: item.new)
                done.append(item)
            }
        } catch {
            var issue = false
            for item in done.reversed() {
                guard FileStamp(item.new) == item.stamp, safe(item.old.deletingLastPathComponent()) else {
                    issue = true; continue
                }
                do { try fm.moveItem(at: item.new, to: item.old) } catch { issue = true }
            }
            throw LabFailure(
                issue
                    ? "Не все имена удалось вернуть. Проверьте папку в Finder."
                    : "Перемещение отменено. Проверьте права и имена папок.")
        }
    }
}
// Keep the identity observed at grouping time. A fresh URL avoids reusing
// resource values cached by the original directory enumeration.
struct PhotoState8: Equatable {
    let stamp: FileStamp
    let previewOnly: Bool
    let seconds: Int
    let nanos: Int
    let directory: UInt64

    static func direct(_ url: URL) -> Bool {
        guard let path = realpath(url.path, nil) else { return false }
        defer { free(path) }
        return String(validatingCString: path) == url.path
    }

    init?(_ source: URL, expected: FileStamp) {
        guard source.isFileURL, (source.host ?? "").isEmpty else { return nil }
        let u = URL(fileURLWithPath: source.path, isDirectory: false)
        let path = u.path.lowercased()
        var st = stat(), parent = stat()
        guard !path.contains("/library/cloudstorage/"), !path.contains("/library/mobile documents/"),
            !path.contains(".photoslibrary/"), !path.contains("/.trash/"),
            Self.direct(source),
            lstat(u.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
            st.st_uid == getuid(), st.st_nlink == 1,
            st.st_flags & UInt32(SF_DATALESS | SF_RESTRICTED | UF_IMMUTABLE | SF_IMMUTABLE | UF_HIDDEN) == 0,
            lstat(u.deletingLastPathComponent().path, &parent) == 0, (parent.st_mode & S_IFMT) == S_IFDIR,
            let attrs = try? u.resourceValues(forKeys: [
                .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .isAliasFileKey,
                .isSymbolicLinkKey, .volumeIsLocalKey,
            ]),
            attrs.volumeIsLocal == true, attrs.ubiquitousItemDownloadingStatus != .notDownloaded,
            attrs.isSymbolicLink != true, attrs.isAliasFile != true,
            FileStamp(u) == expected, expected.identity == "\(st.st_dev)-\(st.st_ino)"
        else { return nil }
        previewOnly = attrs.isUbiquitousItem == true || attrs.ubiquitousItemDownloadingStatus != nil
        stamp = expected
        directory = parent.st_ino
        seconds = st.st_ctimespec.tv_sec
        nanos = st.st_ctimespec.tv_nsec
    }
}

struct Photo8: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let state: PhotoState8
    let width: Int
    let height: Int
    let sharpness: Double

    var current: Bool { PhotoState8(url, expected: state.stamp) == state }
    var score: Double { log2(Double(width) * Double(height)) + log2(1 + sharpness) }
    var details: String { "\(width) × \(height) • \(bytes(state.stamp.size))" }

    // Compare edges at the same scale so that a larger image doesn't
    // automatically look sharper just because it has more pixels.
    static func focus(_ image: CGImage) -> Double {
        let n = 96
        var pixels = [UInt8](repeating: 0, count: n * n)
        let ready = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard
                let ctx = CGContext(
                    data: raw.baseAddress, width: n, height: n, bitsPerComponent: 8,
                    bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard ready else { return 0 }
        var sum = 0.0
        for y in 1..<(n - 1) {
            for x in 1..<(n - 1) {
                let i = y * n + x
                let horizontal = Int(pixels[i - 1]) + Int(pixels[i + 1])
                let vertical = Int(pixels[i - n]) + Int(pixels[i + n])
                let edge = 4 * Int(pixels[i]) - horizontal - vertical
                sum += Double(edge * edge)
            }
        }
        return sqrt(sum) / Double(n - 2)
    }

    static func inspect(_ file: Received) -> (PhotoKey, Photo8)? {
        let url = file.url
        guard let state = PhotoState8(url, expected: file.stamp),
            let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let attrs = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = attrs[kCGImagePropertyPixelWidth] as? Int, let h = attrs[kCGImagePropertyPixelHeight] as? Int,
            w > 0, h > 0,
            let preview = PhotoKey.thumbnail(url, limit: 192), let key = PhotoKey.make(preview),
            PhotoState8(url, expected: file.stamp) == state
        else { return nil }
        let rotated = (attrs[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let photo = Self(
            url: url, state: state, width: rotated ? h : w, height: rotated ? w : h, sharpness: focus(preview))
        return (key, photo)
    }
}

struct PhotoTrash8: Identifiable {
    let id = UUID()
    let group: [Photo8]
    let keep: Photo8
    var others: [Photo8] { group.filter { $0.id != keep.id } }
    var total: Int64 { others.reduce(0) { $0 + $1.state.stamp.size } }

    func validate() throws {
        guard !group.contains(where: { $0.state.previewOnly }) else {
            throw LabFailure("В группе есть синхронизируемые файлы. Доступен только просмотр.")
        }
        guard group.count > 1, group.contains(keep),
            Set(group.map(\.state.stamp.identity)).count == group.count,
            group.allSatisfy({
                $0.url.deletingLastPathComponent() == keep.url.deletingLastPathComponent() && $0.current
            })
        else { throw LabFailure("Группа изменилась или файлы недоступны. Сравните папку заново.") }
    }

    func sendToTrash() throws {
        try validate()
        guard !testing else { throw LabFailure("Перемещение отключено во время теста.") }
        let fm = FileManager.default
        var moved = [(Photo8, URL)]()
        var uncertain = false
        do {
            for photo in others {
                guard keep.current, photo.current else { throw LabFailure("Состав группы изменился.") }
                var destination: NSURL?
                try fm.trashItem(at: photo.url, resultingItemURL: &destination)
                guard let destination, FileStamp(destination as URL) == photo.state.stamp else {
                    uncertain = true
                    throw LabFailure("Не удалось проверить файл в Корзине.")
                }
                moved.append((photo, destination as URL))
            }
            guard keep.current else { throw LabFailure("Оставленный снимок изменился.") }
        } catch {
            for (photo, from) in moved.reversed() {
                let folder = photo.url.deletingLastPathComponent()
                var st = stat()
                guard FileStamp(from) == photo.state.stamp, PhotoState8.direct(folder),
                    lstat(folder.path, &st) == 0, st.st_ino == photo.state.directory,
                    (try? fm.attributesOfItem(atPath: photo.url.path)) == nil
                else { uncertain = true; continue }
                do { try fm.moveItem(at: from, to: photo.url) } catch { uncertain = true }
            }
            throw LabFailure(
                uncertain
                    ? "Не все файлы удалось вернуть. Проверьте папку и Корзину в Finder."
                    : "Операция отменена. Снова сравните папку и проверьте доступ.")
        }
    }
}

struct PhotoKey {
    let code: UInt64
    let red: Int
    let green: Int
    let blue: Int
    let aspect: Double
    static func thumbnail(_ url: URL, limit: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(
            src, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
            ] as CFDictionary)
    }
    static func make(_ image: CGImage) -> Self? {
        var rgb = [UInt8](repeating: 0, count: 9 * 8 * 4)
        let done = rgb.withUnsafeMutableBytes { buf -> Bool in
            guard
                let c = CGContext(
                    data: buf.baseAddress, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 36,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            c.interpolationQuality = .high; c.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8)); return true
        }
        guard done else { return nil }
        var r = 0, g = 0, b = 0, hash: UInt64 = 0
        for i in 0..<72 {
            let j = 4 * i
            r += Int(rgb[j]); g += Int(rgb[j + 1]); b += Int(rgb[j + 2])
            if i % 9 != 8 {
                hash <<= 1
                if Int(rgb[j]) + 2 * Int(rgb[j + 1]) + Int(rgb[j + 2]) > Int(rgb[j + 4]) + 2 * Int(rgb[j + 5])
                    + Int(rgb[j + 6])
                {
                    hash |= 1
                }
            }
        }
        return Self(
            code: hash, red: r / 72, green: g / 72, blue: b / 72, aspect: Double(image.width) / Double(image.height))
    }
    func matches(_ other: Self) -> Bool {
        (code ^ other.code).nonzeroBitCount <= 8
            && abs(red - other.red) + abs(green - other.green) + abs(blue - other.blue) < 75
            && abs(log(aspect / other.aspect)) < 0.16
    }
    static func groups(_ folder: URL) throws -> ([[Photo8]], Int) {
        let files = try Received.index(folder).filter {
            UTType(filenameExtension: $0.url.pathExtension)?.conforms(to: .image) == true
        }
        var bins = [(PhotoKey, [Photo8])]()
        var read = 0
        for file in files.prefix(500) {
            try Task.checkCancellation()
            guard let (key, photo) = autoreleasepool(invoking: { Photo8.inspect(file) }) else {
                continue
            }
            read += 1
            if let i = bins.firstIndex(where: { $0.0.matches(key) }) {
                bins[i].1.append(photo)
            } else {
                bins.append((key, [photo]))
            }
        }
        let matches = bins.map(\.1).filter { $0.count > 1 }.map { group in
            group.sorted { $0.score > $1.score }
        }
        return (matches, read)
    }
    static func merge(_ files: [URL], to target: URL) throws {
        guard (2...40).contains(files.count) else { throw LabFailure("Выберите от 2 до 40 изображений.") }
        guard let consumer = CGDataConsumer(url: target as CFURL),
            let ctx = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { throw LabFailure("Не удалось создать PDF.") }
        defer { ctx.closePDF() }
        for file in files {
            guard let image = thumbnail(file, limit: 2400) else { throw LabFailure("Изображение недоступно.") }
            var rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let bounds = Data(bytes: &rect, count: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox: bounds] as CFDictionary)
            ctx.draw(image, in: rect); ctx.endPDFPage()
        }
    }
}

@MainActor final class WorkFiles: ObservableObject {
    @Published var shelf = [URL]()
    @Published var dir: URL?
    @Published var files = [Received]()
    @Published var checked = Set<String>()
    @Published var order = Order4.date
    @Published var preview = [RenameItem]()
    @Published var undo = [RenameItem]()
    @Published var state = ""
    @Published var busy = false
    @Published var groups = [[Photo8]]()
    @Published var photoNote = ""
    @Published var photoBusy = false
    @Published var picked = Set<URL>()
    @Published var output: URL?
    @Published var session = [Received]()
    @Published var observe = false
    var sourceChanged: Date?
    var refreshing = false
    var prepareOnRefresh = false
    var generation = UUID()
    private(set) var scan: Task<([[Photo8]], Int), Error>?
    func clear() {
        generation = UUID(); shelf = []; files = []; session = []; checked = []; dir = nil; preview = []; undo = [];
        state = ""; observe = false
        scan?.cancel(); groups = []; picked = []; photoNote = ""; output = nil
    }
    func stash(_ list: [URL]) {
        for file in list
        where shelf.count < 80 && file.isFileURL && FileManager.default.fileExists(atPath: file.path)
            && !shelf.contains(file)
        { shelf.append(file) }
    }
    func pick() {
        let dialog = NSOpenPanel(); dialog.canChooseDirectories = true; dialog.allowsMultipleSelection = true
        if dialog.runModal() == .OK { stash(dialog.urls) }
    }
    func read(_ folder: URL, edited: Bool = false) {
        guard !busy, !testing else { return }
        if dir != folder { session = []; files = []; checked = []; observe = false; dir = folder; undo = [] }
        busy = true; preview = []
        let token = generation
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached(priority: .utility) { try Received.index(folder) }.value
                guard token == generation else { return }
                files = result; checked = checked.intersection(result.map(\.id))
                sourceChanged = try? folder.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate
                var seen = Set<String>()
                session = Array(
                    (files + session).filter { seen.insert($0.stamp.identity).inserted }.sorted { $0.added > $1.added }
                        .prefix(500))
                if !edited { state = "Файлов в папке • \(result.count)" }
                if observe && prepareOnRefresh { checked = Set(result.prefix(500).map(\.id)); prepareOnRefresh = false }
                if observe && !checked.isEmpty { plan() }
            } catch { if token == generation { state = error.localizedDescription; files = []; checked = [] } }
        }
    }
    func monitor(_ h: Hub) {
        guard observe, !busy, !refreshing, let folder = dir else { return }
        refreshing = true
        Task {
            let modified = await Task.detached(priority: .utility) {
                try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }.value
            refreshing = false
            guard observe, dir == folder, let modified, modified != sourceChanged else { return }
            read(folder)
            h.rules.fire(.download, h)
        }
    }
    func plan() {
        do {
            preview = try FileSorter.plan(files.filter { checked.contains($0.id) });
            state = "Проверьте назначение каждого файла."
        } catch { preview = []; state = error.localizedDescription }
    }
    func move(_ reverse: Bool, _ review: [RenameItem]) {
        guard !busy, !testing, let folder = dir else { return }
        let items = reverse ? undo : preview
        guard !items.isEmpty, items.count == review.count,
            zip(items, review).allSatisfy({ $0.old == $1.old && $0.new == $1.new && $0.stamp == $1.stamp })
        else { state = "План обновился. Проверьте список повторно."; return }
        busy = true; let token = generation
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try FileSorter.commit(items) }.value
                guard generation == token else { busy = false; return }
                undo = reverse ? [] : items.reversed().map(\.reversed)
                for item in items {
                    if let idx = session.firstIndex(where: { $0.url == item.old }) { session[idx].url = item.new }
                }
                checked = []; state = reverse ? "Файлы возвращены." : "Перемещено • \(items.count)"
                busy = false; read(folder, edited: true)
            } catch { busy = false; if generation == token { state = error.localizedDescription; preview = [] } }
        }
    }
    func pictures(_ folder: URL) {
        guard !photoBusy, !testing else { return }
        photoBusy = true; groups = []; picked = []; output = nil; photoNote = "Сравниваем миниатюры…"
        let job = Task.detached(priority: .utility) { try PhotoKey.groups(folder) }
        scan = job; let token = generation
        Task {
            defer { photoBusy = false; scan = nil }
            do {
                let (matches, count) = try await job.value
                guard generation == token else { return }
                groups = matches; photoNote = "Проверено \(count) • групп похожих фото \(matches.count)"
            } catch { if token == generation { photoNote = "Проверка остановлена. " + error.localizedDescription } }
        }
    }
    func cancel() { scan?.cancel() }
    func trashPhotos(_ plan: PhotoTrash8) {
        guard !testing, !photoBusy, groups.contains(plan.group) else {
            photoNote = "Список изменился. Проверьте группу ещё раз."
            return
        }
        photoBusy = true
        let token = generation
        Task {
            defer { photoBusy = false }
            do {
                try await Task.detached(priority: .userInitiated) { try plan.sendToTrash() }.value
                guard token == generation else { return }
                groups.removeAll { $0 == plan.group }
                picked.subtract(plan.group.map(\.url))
                photoNote = "В Корзине • \(plan.others.count). Оставили «\(plan.keep.url.lastPathComponent)»."
            } catch {
                if token == generation { photoNote = error.localizedDescription }
            }
        }
    }
    func pdf() {
        guard !testing, !photoBusy, let folder = chooseFolder4("Сохранить новый PDF") else { return }
        let target = folder.appendingPathComponent("MacSense-\(UUID().uuidString.prefix(8)).pdf")
        let selection = groups.flatMap { $0 }.filter { picked.contains($0.url) }
        photoBusy = true; let token = generation
        Task {
            defer { photoBusy = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    guard selection.allSatisfy(\.current) else {
                        throw LabFailure("Сравните папку заново. Файлы изменились.")
                    }
                    try PhotoKey.merge(selection.map(\.url), to: tmp)
                    try FileManager.default.copyItem(at: tmp, to: target)
                }.value
                if generation == token { output = target; photoNote = "Альбом сохранён." }
            } catch { if token == generation { photoNote = error.localizedDescription } }
        }
    }
}
