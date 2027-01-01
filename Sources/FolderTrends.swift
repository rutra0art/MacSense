import SwiftUI
import AppKit

struct FolderPoint: Codable {
    let date: Date
    let files: [String: Int64]
    let skipped: Int
    var total: Int64 { files.values.reduce(0, +) }
    var roots: [String: Int64] {
        var result = [String: Int64]()
        for (path, value) in files {
            let top = path.split(separator: "/", maxSplits: 1)
            if let key = top.first { result[String(key), default: 0] += value }
        }
        return result
    }
    static func scan(_ folder: URL) throws -> Self {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey, .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        var skipped = 0
        guard let directory = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            directory.isDirectory == true, directory.isSymbolicLink != true,
            FileManager.default.isReadableFile(atPath: folder.path),
            let enumerator = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: Array(keys),
                options: [.skipsPackageDescendants, .skipsHiddenFiles],
                errorHandler: { _, _ in
                    skipped += 1; return true
                })
        else { throw LabFailure("Папка недоступна.") }
        var files = [String: Int64]()
        var seen = 0
        for case let file as URL in enumerator {
            try Task.checkCancellation()
            seen += 1
            if seen > 30000 || files.count >= 12000 {
                throw LabFailure(
                    "Выберите папку поменьше. Предел одного снимка составляет 12 000 файлов и 30 000 объектов.")
            }
            guard let attrs = try? file.resourceValues(forKeys: keys), attrs.isSymbolicLink != true,
                !(attrs.isUbiquitousItem == true && attrs.ubiquitousItemDownloadingStatus == .notDownloaded)
            else { skipped += 1; enumerator.skipDescendants(); continue }
            guard attrs.isRegularFile == true, let size = attrs.fileSize, enumerator.level > 0 else { continue }
            // URLs returned for /var or /tmp can begin with /private, even for the same directory.
            let relative = file.pathComponents.suffix(enumerator.level).joined(separator: "/")
            files[relative] = Int64(size)
        }
        return Self(date: Date(), files: files, skipped: skipped)
    }
}
struct FolderWatch: Codable {
    let folder: URL
    var points = [FolderPoint]()
    mutating func add(_ point: FolderPoint) {
        let cutoff = point.date.addingTimeInterval(-32 * day)
        var seen = Set<Date>()
        var kept = [FolderPoint]()
        for old in points.reversed() where old.date > cutoff && old.date < point.date {
            if seen.insert(Calendar.current.startOfDay(for: old.date)).inserted { kept.append(old) }
        }
        points = Array(kept.reversed()) + [point]
    }
    func before(_ days: Int) -> FolderPoint? {
        guard points.count >= 2, let last = points.last else { return nil }
        if days == 0 { return points.dropLast().last }
        let cutoff = last.date.addingTimeInterval(-Double(days) * day)
        return points.last(where: { $0.date <= cutoff })
    }
    static func changes(_ old: [String: Int64], _ now: [String: Int64]) -> [FileDelta] {
        let names = Set(old.keys).union(now.keys)
        return names.compactMap { key in
            let diff = (now[key] ?? 0) - (old[key] ?? 0)
            return diff == 0 ? nil : FileDelta(id: key, bytes: diff, present: now[key] != nil)
        }.sorted { a, b in a.bytes == b.bytes ? a.id < b.id : a.bytes > b.bytes }
    }
}
struct FileDelta: Identifiable { let id: String; let bytes: Int64; let present: Bool }
@MainActor final class FolderJournal: ObservableObject {
    @Published var saved: FolderWatch?
    @Published var busy = false
    @Published var state = ""
    var storage: URL?
    var worker: Task<FolderWatch, Error>?
    private var schedule: Task<Void, Never>?
    private var generation = 0
    private let queue = DispatchQueue(label: "local.macsense.folders", qos: .utility)
    func load(_ file: URL) {
        guard !testing else { return }
        storage = file
        let token = generation
        Task {
            let decoded = await Task.detached(priority: .utility) { () -> FolderWatch? in
                guard let data = try? Data(contentsOf: file) else { return nil }
                return try? JSONDecoder().decode(FolderWatch.self, from: data)
            }.value
            guard token == generation, let decoded else { return }
            saved = decoded
            if active { resume() }
        }
    }
    weak var owner: Hub?
    var active: Bool { owner?.prefs.has(.folders) == true && owner?.log.collect == true }
    func choose() {
        guard !testing, active else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message =
            "Будут сохранены относительные пути и размеры файлов. Повторная проверка выполняется каждые шесть часов, пока работает MacSense. Новая папка заменит историю предыдущей."
        panel.prompt = "Наблюдать"
        if panel.runModal() == .OK, let url = panel.url?.standardizedFileURL.resolvingSymlinksInPath(), url.path != "/"
        {
            scan(FolderWatch(folder: url))
        }
    }
    func flush() { queue.sync {} }
    func stop() { generation += 1; worker?.cancel(); schedule?.cancel(); busy = false }
    func clear() {
        stop(); saved = nil; state = ""
        if let file = storage { queue.async { try? FileManager.default.removeItem(at: file) } }
    }
    func resume() {
        schedule?.cancel()
        guard active, let point = saved?.points.last else { return }
        let wait = max(1, point.date.addingTimeInterval(21600).timeIntervalSinceNow)
        schedule = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            if let record = self?.saved { self?.scan(record) }
        }
    }
    func scan(_ initial: FolderWatch) {
        guard active, let file = storage, !busy else { return }
        stop()
        let token = generation
        busy = true; state = ""
        let job = Task.detached(priority: .utility) {
            var next = initial
            let point = try FolderPoint.scan(initial.folder)
            try Task.checkCancellation()
            next.add(point)
            return next
        }
        worker = job
        Task {
            do {
                let next = try await job.value
                guard generation == token, active else { return }
                saved = next
                queue.async {
                    do {
                        try FileManager.default.createDirectory(
                            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                            attributes: [.posixPermissions: 0o700])
                        try JSONEncoder().encode(next).write(to: file, options: .atomic)
                        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                    } catch { Task { @MainActor in self.state = "Не удалось записать снимок в локальную историю." } }
                }
                resume()
            } catch {
                guard token == generation else { return }
                state = error.localizedDescription
            }
            busy = false; worker = nil
        }
    }
}
struct FolderTrends: View {
    @ObservedObject var watch: FolderJournal
    @State private var range = 0
    @State private var files = false
    @State private var clear = false
    var body: some View {
        Paper("Куда уходит место", "folder.badge.plus") {
            Hint(
                "Сравниваем размеры файлов в одной выбранной папке. Снимки хранятся на Mac до 32 дней. Скрытые файлы, пакеты и незагруженные файлы iCloud пропускаются."
            )
            if !watch.active { Hint("Для наблюдения включите историю в «Приватности».") }
            HStack {
                Act("Выбрать папку", "folder", true) { watch.choose() }.disabled(watch.busy || !watch.active)
                if watch.busy {
                    ProgressView().controlSize(.small);
                    Button("Отменить") {
                        watch.stop(); watch.resume()
                    }
                }
                if let record = watch.saved {
                    Act("Новый снимок", "camera") { watch.scan(record) }.disabled(watch.busy || !watch.active)
                    Spacer()
                    Button("Забыть папку", role: .destructive) { clear = true }
                }
            }
            if !watch.state.isEmpty { Hint(watch.state) }
            if let record = watch.saved, let current = record.points.last {
                RowInfo(
                    record.folder.lastPathComponent,
                    stamp(current.date) + " • файлов \(current.files.count) • пропущено \(current.skipped)",
                    bytes(current.total), "folder")
                HStack {
                    Picker("Период", selection: $range) {
                        Text("С прошлого").tag(0)
                        Text("День").tag(1)
                        Text("Неделя").tag(7)
                        Text("Месяц").tag(30)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 350)
                    Spacer()
                    Picker("Показать", selection: $files) {
                        Text("По папкам").tag(false); Text("Файлы").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 180)
                }
                if let old = record.before(range) {
                    let diff = current.total - old.total
                    Text(
                        stamp(old.date) + " → " + stamp(current.date) + "   •   " + (diff > 0 ? "+" : "") + bytes(diff)
                    ).font(.headline)
                    let changes = FolderWatch.changes(
                        files ? old.files : old.roots, files ? current.files : current.roots)
                    if changes.isEmpty { Hint("Размеры не изменились.") }
                    ForEach(Array(changes.prefix(60))) { row in
                        HStack {
                            Text(row.id).truncationMode(.middle).lineLimit(1).help(row.id)
                            Spacer()
                            Text((row.bytes > 0 ? "+" : "") + bytes(row.bytes)).foregroundStyle(
                                row.bytes > 0 ? Color.amberMS : .healthy
                            ).monospacedDigit()
                            if row.present {
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([
                                        record.folder.appendingPathComponent(row.id)
                                    ])
                                } label: {
                                    Image(systemName: "folder")
                                }.accessibilityLabel("Показать в Finder")
                            }
                        }
                    }
                } else {
                    Hint(
                        "Пока нет снимка за выбранный период. Добавьте второй вручную или дождитесь проверки через шесть часов работы приложения."
                    )
                }
            }
        }.alert("Удалить историю размеров?", isPresented: $clear) {
            Button("Отмена", role: .cancel) {}
            Button("Забыть папку", role: .destructive) { watch.clear() }
        } message: {
            Text("Сами файлы останутся на месте.")
        }
    }
}
