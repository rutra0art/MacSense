import AppKit
import SwiftUI
import CoreServices
import Darwin

struct ProgramItem: Identifiable, Equatable {
    let url: URL
    var id: String { url.path }
    var size: Int64
    var partial: Bool
    let inode: ino_t
    let device: dev_t
    let modified: Int
    let nanos: Int
    static func stamp(_ url: URL) -> Self? {
        var state = stat()
        guard url.isFileURL, lstat(url.path, &state) == 0, state.st_flags & UInt32(SF_DATALESS | SF_RESTRICTED) == 0,
            (state.st_mode & S_IFMT == S_IFDIR || (state.st_mode & S_IFMT == S_IFREG && state.st_nlink == 1)),
            url.standardizedFileURL.resolvingSymlinksInPath().path == url.path
        else { return nil }
        return Self(
            url: url, size: 0, partial: false, inode: state.st_ino, device: state.st_dev,
            modified: state.st_mtimespec.tv_sec, nanos: state.st_mtimespec.tv_nsec)
    }
    func current() -> Bool {
        guard let fresh = Self.stamp(url) else { return false }
        return fresh.inode == inode && fresh.device == device && fresh.modified == modified && fresh.nanos == nanos
    }
    static func read(_ url: URL) -> Self? {
        guard var item = stamp(url) else { return nil }
        guard let start = strdup(url.path) else { return nil }
        defer { free(start) }
        var paths: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(tree) }
        while let record = fts_read(tree) {
            if Task.isCancelled { return nil }
            let entry = record.pointee, kind = Int32(entry.fts_info)
            if kind == FTS_DNR || kind == FTS_ERR || kind == FTS_NS { item.partial = true; continue }
            guard let meta = entry.fts_statp?.pointee else { continue }
            if meta.st_flags & UInt32(SF_DATALESS) != 0 {
                if kind == FTS_D { fts_set(tree, record, FTS_SKIP) }
                item.partial = true; continue
            }
            if kind == FTS_F { item.size += max(0, Int64(meta.st_blocks)) * 512 }
        }
        return item
    }
}
struct InstalledProgram: Identifiable {
    let main: ProgramItem
    let bundle: String
    var data: [ProgramItem]
    let used: Date?
    let version: String
    var id: String { main.id }
    var name: String { main.url.deletingPathExtension().lastPathComponent }
    var total: Int64 { main.size + data.reduce(0) { $0 + $1.size } }
    var isOld: Bool { used.map { Date().timeIntervalSince($0) > 90 * day } ?? false }
    var protected: Bool {
        bundle.isEmpty || bundle.hasPrefix("com.apple.") || bundle == "local.macsense.desktop" || main.partial
    }
    static func paths(_ identifier: String, home: URL) -> [URL] {
        guard identifier.utf8.count <= 200, identifier.contains("."), !identifier.hasPrefix("."),
            !identifier.contains(".."),
            identifier.allSatisfy({ $0.isLetter || $0.isNumber || "-._".contains($0) }),
            !identifier.hasPrefix("com.apple."), !identifier.hasPrefix("local.macsense.")
        else { return [] }
        let folders = [
            "Caches", "Preferences", "Application Support", "HTTPStorages", "Logs", "Saved Application State", "WebKit",
        ]
        return folders.map { folder in
            let suffix = folder == "Preferences" ? ".plist" : folder == "Saved Application State" ? ".savedState" : ""
            return home.appendingPathComponent("Library/" + folder + "/" + identifier + suffix)
        }
    }
    static func identifier(_ url: URL) -> String? {
        let file = url.appendingPathComponent("Contents/Info.plist")
        return (NSDictionary(contentsOf: file)?["CFBundleIdentifier"] as? String)
    }
    static func candidates(roots: [URL]) -> [URL] {
        var urls = [URL]()
        func visit(_ root: URL, _ depth: Int) {
            let contents =
                (try? FileManager.default.contentsOfDirectory(
                    at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey],
                    options: .skipsHiddenFiles)) ?? []
            for item in contents {
                guard !Task.isCancelled,
                    let meta = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
                    meta.isDirectory == true, meta.isSymbolicLink != true
                else { continue }
                if item.pathExtension.lowercased() == "app" {
                    let canonical = item.standardizedFileURL.resolvingSymlinksInPath()
                    guard
                        canonical.path == item.path
                            || (item.path.hasPrefix("/private/var/") && item.path == "/private" + canonical.path)
                    else { continue }
                    urls.append(canonical)
                } else if depth > 0, meta.isPackage != true {
                    visit(item, depth - 1)
                }
            }
        }
        for path in roots { visit(path, 2) }
        return urls
    }
    static func scan(roots: [URL], home: URL) -> [Self] {
        let programs = candidates(roots: roots)
        let groups = Dictionary(grouping: programs, by: { identifier($0) ?? "" })
        var found = [Self]()
        for (bundle, items) in groups {
            if Task.isCancelled { break }
            let related = items.count == 1 ? paths(bundle, home: home).compactMap { ProgramItem.read($0) } : []
            for url in items {
                if Task.isCancelled { break }
                autoreleasepool {
                    guard let program = ProgramItem.read(url) else { return }
                    let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
                    let version = info?["CFBundleShortVersionString"] as? String ?? dash
                    let used = MDItemCreate(kCFAllocatorDefault, url.path as CFString).flatMap {
                        MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date
                    }
                    found.append(Self(main: program, bundle: bundle, data: related, used: used, version: version))
                }
            }
        }
        return found.sorted { $0.total > $1.total }
    }
    func send(_ selection: Set<String>, roots: [URL], home: URL, running: Set<String>, trash: (URL) throws -> Void)
        -> Int
    {
        guard !protected, !running.contains(bundle), main.current(), Self.identifier(main.url) == bundle,
            roots.contains(where: { id.hasPrefix($0.path + "/") }), main.url.pathExtension.lowercased() == "app"
        else { return 0 }
        let matching = Self.candidates(roots: roots).filter { Self.identifier($0) == bundle }
        guard matching.contains(where: { $0.path == id }) else { return 0 }
        let targets = data.filter { selection.contains($0.id) }
        let allowed = Set(Self.paths(bundle, home: home).map(\.path))
        guard selection.count == targets.count, targets.isEmpty || matching.count == 1,
            targets.allSatisfy({ allowed.contains($0.id) && $0.current() && !$0.partial }), main.current()
        else { return 0 }
        do { try trash(main.url) } catch { return 0 }
        var moved = 1
        for item in targets where item.current() {
            do { try trash(item.url); moved += 1 } catch { continue }
        }
        return moved
    }
}
@MainActor final class ProgramList: ObservableObject {
    @Published var entries = [InstalledProgram]()
    @Published var checking = false
    @Published var moving = false
    @Published var message = ""
    @Published var checked: Date?
    private var worker: Task<[InstalledProgram], Never>?
    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    private var roots: [URL] { [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")] }
    func refresh() {
        guard !testing, !moving, !checking else { return }
        checking = true
        let paths = roots, base = home
        let task = Task.detached(priority: .utility) { InstalledProgram.scan(roots: paths, home: base) }
        worker = task
        Task {
            let apps = await task.value
            if !task.isCancelled { entries = apps; checked = Date() }
            checking = false; worker = nil
        }
    }
    func cancel() { worker?.cancel() }
    func remove(_ app: InstalledProgram, _ items: Set<String>) {
        guard !testing, !moving, !checking, entries.contains(where: { $0.id == app.id }) else { return }
        let base = home, paths = roots
        moving = true; message = ""
        Task {
            let count = await Task.detached(priority: .userInitiated) {
                let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                return app.send(items, roots: paths, home: base, running: running) { url in
                    guard
                        !NSWorkspace.shared.runningApplications.contains(where: {
                            $0.bundleIdentifier == app.bundle || $0.bundleURL?.path == app.id
                                || $0.executableURL?.path.hasPrefix(app.id + "/") == true
                        })
                    else { throw CocoaError(.fileWriteNoPermission) }
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
            }.value
            moving = false
            if count == 0 {
                message = "Перенос отменён. Закройте программу и её помощники, проверьте доступ и обновите список."
            } else {
                entries.removeAll { $0.id == app.id };
                message = "В Корзине \(count) из \(1+items.count) выбранных объектов. Вернуть их можно через Finder."
            }
        }
    }
}
struct ProgramView: View {
    @ObservedObject var h: Hub
    @ObservedObject var list: ProgramList
    @State private var query = ""
    @State private var inactive = false

    @State private var order = 0
    var body: some View {
        let visible = list.entries.filter {
            (!inactive || $0.isOld) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        }.sorted { a, b in
            if order == 0 { return a.total > b.total }
            if order == 1 { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return (a.used ?? .distantFuture) < (b.used ?? .distantFuture)
        }
        Paper("Менеджер приложений", "square.grid.2x2") {
            HStack {
                TextField("Поиск программы", text: $query).textFieldStyle(.roundedBorder)
                Picker("Порядок", selection: $order) {
                    Text("По размеру").tag(0); Text("По имени").tag(1); Text("Давно не открывались").tag(2)
                }.labelsHidden().frame(width: 182)
                Toggle("Не запускались 90 дней", isOn: $inactive)
                if list.checking {
                    ProgressView().controlSize(.small); Button("Стоп") { list.cancel() }
                } else {
                    Act("Обновить", "arrow.clockwise") { list.refresh() }.disabled(list.moving)
                }
            }
            Hint(
                "Проверяем папки «Программы» этого Mac и вашего профиля. Данные ищем по точному идентификатору программы. Дату последнего запуска сообщает Spotlight. Неизвестная дата не считается признаком неиспользования."
            )
            if !list.message.isEmpty { Text(list.message).foregroundStyle(Color.accentMS) }
            if list.checking {
                Hint("Считаем размер приложений и связанных данных…")
            } else if list.checked != nil {
                Text("Программ • \(visible.count)     \(bytes(visible.reduce(0){$0+$1.total}))").font(.headline)
            }
            LazyVStack(spacing: 10) {
                ForEach(visible) { app in
                    ListLine()
                    HStack(spacing: 10) {
                        NativeBadge(url: app.main.url, size: 35)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.name).lineLimit(1).fontWeight(.semibold)
                            Text("Запуск • " + (app.used.map { stamp($0, "dd.MM.yyyy") } ?? "нет данных")).font(
                                .caption
                            ).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(bytes(app.total)).monospacedDigit()
                            Text("Данные • " + bytes(app.total - app.main.size)).font(.caption).foregroundStyle(
                                .secondary)
                        }
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.contentShape(Rectangle()).onTapGesture { h.appCard = CardSelection8(url: app.main.url) }
                        .accessibilityAction { h.appCard = CardSelection8(url: app.main.url) }
                }
            }
        }.task { if list.checked == nil { list.refresh() } }

    }
}
struct ProgramReview: View {
    let app: InstalledProgram
    @ObservedObject var list: ProgramList
    @State private var selection = Set<String>()
    @State private var confirm = false
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                NativeBadge(url: app.main.url, size: 46); Text(app.name).font(.title2.bold()); Spacer();
                Text("Версия " + app.version)
            }
            Text(app.id).textSelection(.enabled).font(.callout)
            RowInfo("Приложение", app.bundle, bytes(app.main.size), "app")
            Divider()
            Text("Связанные файлы • \(app.data.count)").font(.headline)
            Hint(
                "Выберите только ненужные данные. Настройки и документы могут быть важны для других программ. Контейнеры и общие данные не затрагиваются."
            )
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(app.data) { part in
                        HStack {
                            Toggle(
                                isOn: Binding(
                                    get: { selection.contains(part.id) },
                                    set: { on in if on { selection.insert(part.id) } else { selection.remove(part.id) }
                                    })
                            ) {
                                Text(part.id.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.callout)
                                    .lineLimit(2)
                            }.disabled(part.partial)
                            Spacer()
                            Text(bytes(part.size))
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([part.url])
                            } label: {
                                Image(systemName: "folder")
                            }
                        }
                    }
                }
            }.frame(height: 170)
            if app.protected {
                Hint("Программа защищена, не распознана или частично недоступна. Доступен только просмотр.")
            }
            HStack {
                Act("В Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([app.main.url]) }
                Spacer(); Button("Закрыть") { dismiss() }
                Act("В Корзину", "trash", danger: true) { confirm = true }.disabled(app.protected)
            }
        }.padding(24).frame(width: 610).alert("Удалить «" + app.name + "» и выбранные данные?", isPresented: $confirm) {
            Button("Отмена", role: .cancel) {}
            Button("В Корзину", role: .destructive) {
                list.remove(app, selection); dismiss()
            }
        } message: {
            Text(
                "Закройте приложение. Вместе с ним будет перемещено дополнительных объектов • \(selection.count). Проверьте резервные копии."
            )
        }
    }
}
