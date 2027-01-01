import AppKit
import PDFKit
import Foundation
import Darwin

struct JobOutput {
    let url: URL
    let message: String
}
enum WorkFolder {
    static func write(in parent: URL, title: String, action: (URL) throws -> String) throws -> JobOutput {
        let fm = FileManager.default
        let target = parent.appendingPathComponent(
            title + " — " + String(UUID().uuidString.prefix(8)), isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let message = try action(target)
            return JobOutput(url: target, message: message)
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
    }
}
enum Unpack {
    static let maximum: Int64 = 8 * 1024 * 1024 * 1024
    static func components(_ raw: String) -> [String]? {
        guard raw.utf8.count <= 2048, !raw.hasPrefix("/"), !raw.contains("\\"), !raw.contains(":"),
            !raw.contains("\u{0}")
        else { return nil }
        let parts = raw.split(separator: "/").map(String.init).filter { $0 != "." }
        guard parts.count <= 48, parts.allSatisfy({ $0 != ".." && $0.utf8.count <= 255 }) else { return nil }
        return parts
    }
    static func directory(_ parts: [String], root: Int32) throws -> Int32 {
        var current = dup(root)
        guard current >= 0 else { throw LabFailure("Не удалось открыть папку назначения.") }
        for name in parts {
            if mkdirat(current, name, 0o700) != 0 && errno != EEXIST {
                close(current); throw LabFailure("Не удалось создать подпапку.")
            }
            let next = openat(current, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(current)
            guard next >= 0 else { throw LabFailure("Небезопасный путь в архиве.") }
            current = next
        }
        return current
    }
    static func extract(_ url: URL, to folder: URL) throws -> JobOutput {
        guard ["zip", "rar", "7z"].contains(url.pathExtension.lowercased()), let stamp = FileStamp(url),
            let reader = archive_read_new()
        else { throw LabFailure("Выберите локальный ZIP, RAR или 7Z.") }
        defer { archive_read_free(reader) }
        _ = archive_read_support_format_zip(reader)
        _ = archive_read_support_format_rar(reader)
        _ = archive_read_support_format_rar5(reader)
        _ = archive_read_support_format_7zip(reader)
        guard archive_read_open_filename(reader, url.path, 65536) == 0 else {
            throw LabFailure("Не удалось открыть архив. Проверьте формат и целостность.")
        }
        let quarantine = try url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        return try WorkFolder.write(in: folder, title: "Распаковано") { out in
            let root = open(out.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
            guard root >= 0 else { throw LabFailure("Не удалось открыть папку распаковки.") }
            defer { close(root) }
            var total: Int64 = 0, files = 0, entries = 0
            var buffer = [UInt8](repeating: 0, count: 131072)
            while true {
                try Task.checkCancellation()
                var entry: OpaquePointer?
                let rc = archive_read_next_header(reader, &entry)
                if rc == 1 { break }
                guard rc == 0, let entry, let ptr = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry),
                    let name = String(validatingCString: ptr), let path = components(name)
                else { throw LabFailure("Архив повреждён либо содержит небезопасные пути или нечитаемые имена.") }
                entries += 1
                guard entries <= 25000, archive_entry_hardlink(entry) == nil, archive_entry_symlink(entry) == nil,
                    archive_entry_is_encrypted(entry) == 0
                else {
                    throw LabFailure("Предел — 25 000 записей. Архивы с паролем и ссылками не поддерживаются.")
                }
                let kind = archive_entry_filetype(entry)
                if kind == S_IFDIR { let dir = try directory(path, root: root); close(dir); continue }
                guard kind == S_IFREG, let leaf = path.last else { throw LabFailure("В архиве есть специальный файл.") }
                let declared = archive_entry_size(entry)
                guard declared >= 0, declared <= maximum - total else {
                    throw LabFailure("Развёрнутый архив превышает 8 ГиБ.")
                }
                let parent = try directory(Array(path.dropLast()), root: root)
                let file = openat(parent, leaf, O_WRONLY | O_EXCL | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
                close(parent)
                guard file >= 0 else { throw LabFailure("Одинаковые имена или недостаточно прав для создания файла.") }
                let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
                var size: Int64 = 0
                while true {
                    try Task.checkCancellation()
                    let length = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
                    if length == 0 { break }
                    guard length > 0, Int64(length) <= maximum - total else {
                        throw LabFailure("Архив повреждён, защищён паролем или слишком велик.")
                    }
                    size += Int64(length); total += Int64(length)
                    try handle.write(contentsOf: Data(buffer.prefix(length)))
                }
                try handle.close()
                guard size == declared else { throw LabFailure("Не все данные удалось извлечь.") }
                if let quarantine {
                    let extracted = path.reduce(out) { $0.appendingPathComponent($1) }
                    try (extracted as NSURL).setResourceValue(quarantine, forKey: .quarantinePropertiesKey)
                }
                files += 1
            }
            guard stamp == FileStamp(url) else { throw LabFailure("Во время распаковки исходный архив изменился.") }
            return "Готово • файлов \(files) • " + bytes(total)
        }
    }
}
enum PDFJob: String, CaseIterable, Identifiable {
    case merge = "Объединить", split = "Разделить", compress = "Сжать"
    var id: Self { self }
    static func indices(_ text: String, total: Int) throws -> [Int] {
        guard total > 0, total <= 1500 else { throw LabFailure("Поддерживаются документы до 1500 страниц.") }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return Array(0..<total) }
        var result = IndexSet()
        for part in text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "–", with: "-").split(
            separator: ",", omittingEmptySubsequences: false)
        {
            let span = part.split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(span.count), let start = Int(span[0]), let end = Int(span.last ?? ""), start > 0,
                start <= end, end <= total
            else { throw LabFailure("Проверьте номера страниц. Допустимый диапазон от 1 до \(total).") }
            result.insert(integersIn: (start - 1)..<end)
        }
        return Array(result)
    }
    func perform(_ urls: [URL], pages: String, to folder: URL) throws -> JobOutput {
        guard urls.count <= 40, self == .merge ? urls.count > 1 : urls.count == 1 else {
            throw LabFailure("Проверьте количество документов.")
        }
        var total: Int64 = 0
        let input = try urls.map { url -> PDFDocument in
            guard let file = FileStamp(url), file.size <= 512_000_000 - total else {
                throw LabFailure("Предел исходных файлов — 512 МБ.")
            }
            total += file.size
            guard let pdf = PDFDocument(url: url), !pdf.isEncrypted, pdf.pageCount > 0, pdf.allowsDocumentAssembly
            else { throw LabFailure("Не удалось открыть PDF или документ ограничивает редактирование.") }
            return pdf
        }
        guard input.reduce(0, { $0 + $1.pageCount }) <= 1500 else {
            throw LabFailure("За одну операцию можно обработать до 1500 страниц.")
        }
        return try WorkFolder.write(in: folder, title: "MacSense PDF") { out in
            var size: Int64 = 0
            func write(_ doc: PDFDocument, _ name: String, compressed: Bool = false) throws {
                var options = [PDFDocumentWriteOption: Any]()
                if compressed {
                    options[.saveImagesAsJPEGOption] = true; options[.optimizeImagesForScreenOption] = true
                }
                let path = out.appendingPathComponent(name + ".pdf")
                guard doc.write(to: path, withOptions: options), let result = FileStamp(path),
                    PDFDocument(url: path)?.pageCount == doc.pageCount
                else { throw LabFailure("Не удалось сохранить и проверить PDF.") }
                size += result.size
            }
            switch self {
            case .merge:
                let joined = PDFDocument()
                for doc in input {
                    for i in 0..<doc.pageCount {
                        try Task.checkCancellation()
                        guard let page = doc.page(at: i)?.copy() as? PDFPage else {
                            throw LabFailure("Ошибка чтения страницы.")
                        }
                        joined.insert(page, at: joined.pageCount)
                    }
                }
                try write(joined, "Общий документ")
                return "Объединено страниц • \(joined.pageCount) • " + bytes(size)
            case .split:
                let indices = try Self.indices(pages, total: input[0].pageCount)
                for i in indices {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        guard let page = input[0].page(at: i)?.copy() as? PDFPage else {
                            throw LabFailure("Ошибка чтения страницы.")
                        }
                        let result = PDFDocument(); result.insert(page, at: 0)
                        try write(result, String(format: "Страница %04d", i + 1))
                    }
                }
                return "Создано отдельных файлов • \(indices.count) • " + bytes(size)
            case .compress:
                try write(input[0], "Для экрана", compressed: true)
                return (size >= total ? "Уменьшить файл не удалось. Копия сохранена. " : "Размер уменьшен. ")
                    + bytes(total) + " → " + bytes(size)
            }
        }
    }
}
enum LocalDelivery {
    static func copy(_ urls: [URL], to folder: URL) throws -> JobOutput {
        guard !urls.isEmpty, urls.count <= 100, Set(urls.map { $0.lastPathComponent.lowercased() }).count == urls.count
        else { throw LabFailure("Выберите до 100 файлов с различными именами.") }
        return try WorkFolder.write(in: folder, title: "MacSense") { out in
            var total: Int64 = 0
            for source in urls {
                try Task.checkCancellation()
                let result = out.appendingPathComponent(source.lastPathComponent)
                guard let snap = FileStamp(source) else { throw LabFailure("Выберите обычные локальные файлы.") }
                try FileManager.default.copyItem(at: source, to: result)
                guard FileStamp(source) == snap,
                    (try result.resourceValues(forKeys: [.fileSizeKey])).fileSize == Int(snap.size)
                else { throw LabFailure("При передаче изменился размер файла.") }
                total += snap.size
            }
            return "Скопировано файлов • \(urls.count) • " + bytes(total)
        }
    }
}
