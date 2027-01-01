import AppKit
import PDFKit
import Foundation
import UniformTypeIdentifiers
import QuickLook
import SwiftUI
import CoreText
import ImageIO

struct LabFailure: LocalizedError {
    let description: String
    init(_ message: String) { description = message }
    var errorDescription: String? { description }
}
struct RenameItem: Identifiable {
    let old: URL
    let new: URL
    let stamp: FileStamp
    var id: String { old.path }
    var reversed: Self { Self(old: new, new: old, stamp: stamp) }
}
enum RenameEngine {
    static func plan(_ urls: [URL], prefix: String, find: String, replace: String, number: Bool) throws -> [RenameItem]
    {
        let fm = FileManager.default
        var targets = Set<String>()
        var items = [RenameItem]()
        guard !urls.isEmpty, urls.count <= 500 else { throw LabFailure("Выберите от 1 до 500 обычных файлов.") }
        guard prefix + find != "" || number else {
            throw LabFailure("Введите префикс, подстроку для замены или включите номера.")
        }
        for (i, u) in urls.enumerated() {
            let url = u.standardizedFileURL
            let stem = url.deletingPathExtension().lastPathComponent
            let replaced = find.isEmpty ? stem : stem.replacingOccurrences(of: find, with: replace)
            let base = prefix + (number ? String(format: "%03d-", i + 1) : "") + replaced
            let next = base + (url.pathExtension.isEmpty ? "" : "." + url.pathExtension)
            guard !base.isEmpty, !next.hasPrefix("."), !next.contains("/"), !next.contains(":"), !next.contains("\0"),
                next.utf8.count <= 255,
                next.rangeOfCharacter(from: .newlines) == nil
            else { throw LabFailure("Одно из новых имён недопустимо.") }
            if next == url.lastPathComponent { continue }
            let dst = url.deletingLastPathComponent().appendingPathComponent(next)
            guard !fm.fileExists(atPath: dst.path), targets.insert(dst.path.lowercased()).inserted else {
                throw LabFailure("Конфликт имён • " + next)
            }
            guard let stamp = FileStamp(url) else {
                throw LabFailure("Файл недоступен или является ссылкой • " + url.lastPathComponent)
            }
            items.append(RenameItem(old: url, new: dst, stamp: stamp))
        }
        guard !items.isEmpty else { throw LabFailure("Названия уже совпадают.") }
        return items
    }
    static func apply(_ items: [RenameItem]) throws {
        let fm = FileManager.default
        guard
            items.allSatisfy({
                $0.new.deletingLastPathComponent() == $0.old.deletingLastPathComponent()
                    && FileStamp($0.old) == $0.stamp && !fm.fileExists(atPath: $0.new.path)
            })
        else { throw LabFailure("Файлы изменились или новое имя занято. Обновите список.") }
        var done = [RenameItem]()
        do {
            for item in items {
                guard FileStamp(item.old) == item.stamp else { throw LabFailure("Файл изменился.") }
                try fm.moveItem(at: item.old, to: item.new)
                done.append(item)
            }
        } catch {
            var failed = false
            for item in done.reversed() {
                if FileStamp(item.new) != item.stamp { failed = true; continue }
                do { try fm.moveItem(at: item.new, to: item.old) } catch { failed = true }
            }
            throw LabFailure(
                failed ? "Отмена неполная. Проверьте имена в Finder." : "Операция отменена. Исходные имена сохранены.")
        }
    }
}
enum ExportKind: String, CaseIterable, Identifiable {
    case png, jpg, heic, pdf, txt, rtf
    var id: String { rawValue }
    var name: String { rawValue.uppercased() }
}
enum Converter {
    static let documents: Set<String> = ["txt", "rtf", "md", "pdf"]
    static func supported(_ url: URL) -> [ExportKind] {
        switch url.pathExtension.lowercased() {
        case "pdf": return [.txt, .rtf, .png, .jpg]
        case "txt", "md", "rtf": return [.pdf, .txt, .rtf].filter { $0.rawValue != url.pathExtension.lowercased() }
        default: return [.png, .jpg, .heic, .pdf]
        }
    }
    static func image(_ cg: CGImage, format: ExportKind) throws -> Data {
        let type: UTType = format == .png ? .png : format == .heic ? .heic : .jpeg
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(buffer, type.identifier as CFString, 1, nil) else {
            throw LabFailure("Формат недоступен.")
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw LabFailure("Не удалось записать изображение.") }
        return buffer as Data
    }
    static func document(_ text: NSAttributedString) throws -> Data {
        let buffer = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let sink = CGDataConsumer(data: buffer), let ctx = CGContext(consumer: sink, mediaBox: &box, nil) else {
            throw LabFailure("PDF недоступен.")
        }
        let maker = CTFramesetterCreateWithAttributedString(text)
        var location = 0
        repeat {
            let frame = CTFramesetterCreateFrame(
                maker, CFRange(location: location, length: 0),
                CGPath(rect: box.insetBy(dx: 38, dy: 42), transform: nil), nil)
            ctx.beginPDFPage(nil); CTFrameDraw(frame, ctx); ctx.endPDFPage()
            let n = CTFrameGetVisibleStringRange(frame).length
            if n == 0 && location < text.length { throw LabFailure("Строку не удалось поместить на страницу.") }
            location += n
        } while location < text.length
        ctx.closePDF()
        return buffer as Data
    }
    static func convert(_ url: URL, kind: ExportKind, folder: URL) throws -> [URL] {
        guard supported(url).contains(kind) else { throw LabFailure("Неподходящий формат.") }
        let ext = url.pathExtension.lowercased()
        let stem = url.deletingPathExtension().lastPathComponent
        var result = [URL]()
        func write(_ data: Data, _ suffix: String = "") throws {
            let target = folder.appendingPathComponent(stem + suffix + "." + kind.rawValue)
            guard !data.isEmpty else { throw LabFailure("Пустой результат.") }
            try data.write(to: target, options: .withoutOverwriting)
            result.append(target)
        }
        if documents.contains(ext) {
            let attributed: NSAttributedString
            switch ext {
            case "pdf":
                guard let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.allowsCopying, pdf.pageCount > 0 else {
                    throw LabFailure("Документ закрыт или ограничивает экспорт.")
                }
                if kind == .png || kind == .jpg {
                    guard pdf.pageCount <= 200 else { throw LabFailure("За раз можно обработать до 200 страниц.") }
                    for i in 0..<pdf.pageCount {
                        try Task.checkCancellation()
                        try autoreleasepool {
                            guard let page = pdf.page(at: i), let ref = page.pageRef else {
                                throw LabFailure("Страница недоступна.")
                            }
                            let r = page.bounds(for: .mediaBox)
                            let scale = min(2, 4096 / max(1, r.width, r.height))
                            let w = Int(r.width * scale), height = Int(r.height * scale)
                            guard
                                let ctx = CGContext(
                                    data: nil, width: w, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                            else { throw LabFailure("Не удалось создать изображение.") }
                            let bounds = CGRect(x: 0, y: 0, width: w, height: height)
                            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(bounds)
                            ctx.concatenate(
                                ref.getDrawingTransform(.mediaBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
                            ctx.drawPDFPage(ref)
                            guard let cg = ctx.makeImage() else { throw LabFailure("Пустая страница.") }
                            try write(image(cg, format: kind), String(format: "-%03d", i + 1))
                        }
                    }
                    return result
                }
                guard let text = pdf.string, !text.isEmpty else { throw LabFailure("В PDF не найден текстовый слой.") }
                attributed = NSAttributedString(string: text)
            case "rtf":
                attributed = try NSAttributedString(
                    data: Data(contentsOf: url), options: [.documentType: NSAttributedString.DocumentType.rtf],
                    documentAttributes: nil)
            default: attributed = NSAttributedString(string: try String(contentsOf: url, encoding: .utf8))
            }
            if kind == .txt {
                try write(Data(attributed.string.utf8))
            } else if kind == .rtf {
                try write(
                    attributed.data(
                        from: NSRange(location: 0, length: attributed.length),
                        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]))
            } else {
                try write(document(attributed))
            }
        } else {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
                w > 0, h > 0, Double(w) * Double(h) <= 80_000_000,
                let cg = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: max(w, h),
                    ] as CFDictionary)
            else { throw LabFailure("Изображение недоступно или слишком велико.") }
            if kind == .pdf {
                var rect = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
                let buffer = NSMutableData()
                guard let sink = CGDataConsumer(data: buffer), let ctx = CGContext(consumer: sink, mediaBox: &rect, nil)
                else { throw LabFailure("PDF недоступен.") }
                ctx.beginPDFPage(nil); ctx.draw(cg, in: rect); ctx.endPDFPage(); ctx.closePDF()
                try write(buffer as Data)
            } else {
                try write(image(cg, format: kind))
            }
        }
        return result
    }
}
struct Shot: Identifiable {
    let url: URL
    let modified: Date
    let size: Int64
    var id: String { url.path }
    static func list(_ folder: URL, all: Bool) -> [Self] {
        let urls =
            (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: .skipsHiddenFiles)) ?? []
        return urls.compactMap { u -> Self? in
            guard ["png", "jpg", "jpeg", "heic", "tiff"].contains(u.pathExtension.lowercased()) else { return nil }
            let name = u.lastPathComponent.lowercased()
            guard
                all
                    || ["снимок экрана", "скриншот", "screenshot", "screen shot", "capture d’écran", "bildschirmfoto"]
                        .contains(where: { name.contains($0) })
            else { return nil }
            guard let stat = FileStamp(u) else { return nil }
            return Self(url: u, modified: stat.modified, size: stat.size)
        }.sorted { $0.modified > $1.modified }
    }
}
@MainActor final class FileLab: ObservableObject {
    @Published var convertFiles = [URL]()
    @Published var names = [URL]()
    @Published var prefix = ""
    @Published var numbered = true
    @Published var find = ""
    @Published var replace = ""
    @Published var renames = [RenameItem]()
    @Published var undo = [RenameItem]()
    @Published var renameNote = ""
    @Published var format = ExportKind.png
    @Published var convertNote = ""
    @Published var busy = false
    @Published var exports: URL?
    @Published var shots = [Shot]()
    @Published var selected = Set<String>()
    @Published var folder: URL?
    @Published var includeAll = false
    @Published var loadingShots = false
    var formats: [ExportKind] {
        ExportKind.allCases.filter { fmt in convertFiles.allSatisfy { Converter.supported($0).contains(fmt) } }
    }
    func assign(_ urls: [URL], convert: Bool) {
        if convert {
            convertFiles = urls; format = formats.first ?? .png
            exports = nil; convertNote = formats.isEmpty ? "Нет общего формата. Выберите файлы одного вида." : ""
        } else {
            names = urls; renames = []; renameNote = ""
        }
    }
    func choose(convert: Bool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        if convert { panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .pdf, .plainText, .rtf, .bmp] }
        guard panel.runModal() == .OK else { return }
        assign(
            panel.urls.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }, convert: convert)
    }
    func convert() {
        guard !busy, !convertFiles.isEmpty, formats.contains(format) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "Сохранить копии"
        panel.message = "Результаты будут в новой подпапке MacSense. Исходники сохранятся."
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let out = parent.appendingPathComponent("MacSense-" + String(UUID().uuidString.prefix(8)), isDirectory: true)
        let items = convertFiles, kind = format
        busy = true; exports = nil; convertNote = ""
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (Int, String) in
                do { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false) } catch {
                    return (0, error.localizedDescription)
                }
                var total = 0, errors = [String]()
                for u in items {
                    do {
                        total += try autoreleasepool { try Converter.convert(u, kind: kind, folder: out).count }
                    } catch { errors.append(u.lastPathComponent + " • " + error.localizedDescription) }
                }
                return (total, errors.prefix(3).joined(separator: "\n"))
            }.value
            exports = out
            convertNote = "Создано файлов \(result.0). " + result.1
            busy = false
        }
    }
    func plan() {
        do {
            renames = try RenameEngine.plan(names, prefix: prefix, find: find, replace: replace, number: numbered);
            renameNote = ""
        } catch { renames = []; renameNote = error.localizedDescription }
    }
    func apply(_ reverse: Bool) {
        guard !testing, !busy else { return }
        let items = reverse ? undo : renames
        do {
            try RenameEngine.apply(items)
            undo = reverse ? [] : items.reversed().map(\.reversed)
            names = []; renames = [];
            renameNote = reverse ? "Имена восстановлены." : "Переименовано файлов \(items.count)."
            if folder != nil { refresh() }
        } catch { renameNote = error.localizedDescription }
    }
    func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        if panel.runModal() == .OK { folder = panel.url; refresh() }
    }
    func refresh() {
        guard let url = folder else { return }
        loadingShots = true; selected = []; shots = []
        let all = includeAll
        Task {
            let result = await Task.detached(priority: .utility) { Shot.list(url, all: all) }.value
            if url == folder && all == includeAll { shots = result; loadingShots = false }
        }
    }
}
