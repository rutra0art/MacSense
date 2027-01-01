import AppKit
import SwiftUI
import Darwin

struct FolderSample8: Codable {
    let date: Date
    let paths: [String: Int64]
    let denied: Int
    static func make(_ audit: MacAudit) -> Self {
        // Keep only the largest branches. Absent paths cannot be interpreted as deletions.
        let folders = audit.atlas.branches.values.lazy.flatMap { $0 }.filter { $0.folder && $0.size >= 1_048_576 }
        let top = folders.sorted { $0.size == $1.size ? $0.id < $1.id : $0.size > $1.size }.prefix(800)
        return Self(
            date: audit.checkedOn, paths: Dictionary(top.map { ($0.id, $0.size) }, uniquingKeysWith: max),
            denied: audit.denied)
    }
    func changes(_ old: Self) -> [SpaceNode] {
        let all = paths.compactMap { key, value -> SpaceNode? in
            guard let prior = old.paths[key], value != prior, prior >= 0, value >= 0 else { return nil }
            return SpaceNode(id: key, name: URL(fileURLWithPath: key).lastPathComponent, size: value - prior)
        }
        // Prefer a concrete child when it accounts for almost all of the parent's change.
        let byPath = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.size) })
        var hidden = Set<String>()
        for item in all {
            let parent = URL(fileURLWithPath: item.id).deletingLastPathComponent().path
            if let diff = byPath[parent], Double(item.size) / Double(diff) >= 0.9 { hidden.insert(parent) }
        }
        return all.filter { !hidden.contains($0.id) }.sorted { abs($0.size) > abs($1.size) }
    }
}
enum TidyKind8: String, CaseIterable, Identifiable {
    case change = "Изменения", empty = "Пустые папки", old = "Загрузки", tools = "Разработка", photos = "Фото"
    var id: Self { self }
}
struct ReviewItem8: Identifiable {
    let item: ProgramItem
    let kind: TidyKind8
    let note: String
    var id: String { item.id }
    var url: URL { item.url }
    static let folders = ["Downloads", "Desktop", "Documents", "Movies", "Music", "Pictures"]
    static func personal(_ path: String, _ home: URL) -> Bool {
        guard path.hasPrefix(home.path + "/") else { return false }
        let parts = path.dropFirst(home.path.count + 1).split(separator: "/")
        return parts.count > 1 && parts.count <= 8 && folders.contains(String(parts[0]))
            && parts.dropFirst().allSatisfy {
                !$0.hasPrefix(".") && !$0.contains(".") && $0 != "node_modules" && $0 != "build" && $0 != "vendor"
            }
    }
    static func safe(_ url: URL, folder: Bool) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == getuid(),
            info.st_flags & UInt32(SF_DATALESS | SF_RESTRICTED | UF_IMMUTABLE) == 0,
            (info.st_mode & S_IFMT) == (folder ? S_IFDIR : S_IFREG),
            let meta = try? url.resourceValues(forKeys: [
                .isUbiquitousItemKey, .isSymbolicLinkKey, .isPackageKey, .isAliasFileKey,
            ]),
            meta.isUbiquitousItem != true, meta.isSymbolicLink != true, meta.isAliasFile != true,
            !folder || meta.isPackage != true,
            url.standardizedFileURL.resolvingSymlinksInPath().path == url.path
        else { return false }
        return true
    }
    static func empty(_ url: URL, home: URL) -> Self? {
        guard personal(url.path, home), safe(url, folder: true), let item = ProgramItem.stamp(url),
            (try? FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty) == true
        else { return nil }
        return Self(item: item, kind: .empty, note: "Нет файлов, в том числе скрытых")
    }
    static func old(_ url: URL, home: URL, now: Date) -> Self? {
        guard url.deletingLastPathComponent().path == home.path + "/Downloads", !url.lastPathComponent.hasPrefix("."),
            !["download", "part", "crdownload", "partial", "tmp"].contains(url.pathExtension.lowercased()),
            safe(url, folder: false), let file = FileStamp(url), var item = ProgramItem.stamp(url),
            let meta = try? url.resourceValues(forKeys: [
                .addedToDirectoryDateKey, .contentAccessDateKey, .creationDateKey,
            ])
        else { return nil }
        let last =
            [meta.addedToDirectoryDate, meta.creationDate, meta.contentAccessDate, file.modified].compactMap { $0 }
            .max() ?? file.modified
        guard now.timeIntervalSince(last) >= 90 * day else { return nil }
        item.size = file.size
        return Self(item: item, kind: .old, note: "Последняя отметка • " + stamp(last, "dd.MM.yyyy"))
    }
    static func developer(_ home: URL) -> [Self] {
        let templates = [
            (".npm/_cacache", "npm • кэш пакетов"), (".npm/_logs", "npm • журналы"),
            ("Library/Developer/Xcode/DerivedData/ModuleCache.noindex", "Xcode • кэш модулей"),
            ("Library/Caches/com.apple.dt.Xcode", "Xcode • кэш приложения"),
            ("Library/Caches/org.swift.swiftpm", "SwiftPM • загруженные пакеты"),
        ]
        var targets = templates.map { (home.appendingPathComponent($0.0), $0.1) }
        let root = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        if safe(root, folder: true),
            let projects = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        {
            for project in projects.prefix(300)
            where project.lastPathComponent.contains("-") && safe(project, folder: true) {
                targets.append(
                    (
                        project.appendingPathComponent("Build/Intermediates.noindex"),
                        "Xcode • " + project.lastPathComponent
                    ))
            }
        }
        return targets.compactMap { url, note in
            guard !Task.isCancelled, safe(url, folder: true), let item = ProgramItem.read(url), !item.partial,
                item.size > 0
            else { return nil }
            return Self(item: item, kind: .tools, note: note)
        }
    }
    func valid(home: URL, now: Date, active: Set<String>) -> Bool {
        guard item.current() else { return false }
        switch kind {
        case .empty: return Self.empty(url, home: home)?.item == item
        case .old: return Self.old(url, home: home, now: now)?.item == item
        case .tools:
            let relative = String(url.path.dropFirst(home.path.count + 1))
            guard url.path.hasPrefix(home.path + "/"), Self.safe(url, folder: true) else { return false }
            let npm = [".npm/_cacache", ".npm/_logs"].contains(relative)
            let xcode =
                [
                    "Library/Developer/Xcode/DerivedData/ModuleCache.noindex", "Library/Caches/com.apple.dt.Xcode",
                    "Library/Caches/org.swift.swiftpm",
                ].contains(relative)
                || relative.wholeMatch(
                    of: /Library\/Developer\/Xcode\/DerivedData\/[^\/]+-[^\/]+\/Build\/Intermediates\.noindex/) != nil
            guard
                (npm && active.isDisjoint(with: ["node", "npm", "npx", "npm install"]))
                    || (xcode
                        && active.isDisjoint(with: [
                            "Xcode", "xcodebuild", "swift", "swiftc", "swift-build", "XCBBuildService",
                        ]))
            else { return false }
            return ProgramItem.read(url) == item
        default: return false
        }
    }
}
@MainActor final class Tidy8: ObservableObject {
    @Published var kind = TidyKind8.change
    @Published var selection = Set<String>()
    @Published var snapshots = [FolderSample8]()
    @Published var message = ""
    @Published var docker = ""
    @Published var askingDocker = false
    @Published var moving = false
    var previous: FolderSample8? { snapshots.dropLast().last }
    private var query: Task<Void, Never>?
    func stop() {
        query?.cancel(); query = nil; askingDocker = false; docker = ""; snapshots = []; selection = []; message = ""
    }
    func accept(_ sample: FolderSample8) {
        selection = []; message = ""
        guard !sample.paths.isEmpty else { return }
        snapshots = Array((snapshots + [sample]).suffix(2))
    }
    func checkDocker() {
        guard !testing, !askingDocker else { return }
        askingDocker = true; docker = ""
        query = Task {
            let result = await Task.detached(priority: .utility) { () -> String? in
                let exe = "/Applications/Docker.app/Contents/Resources/bin/docker"
                let home = FileManager.default.homeDirectoryForCurrentUser
                let socket = home.appendingPathComponent(".docker/run/docker.sock").path
                guard FileManager.default.isExecutableFile(atPath: exe), FileManager.default.fileExists(atPath: socket)
                else { return nil }
                let args = [
                    "--host", "unix://" + socket, "system", "df", "--format",
                    "{{.Type}}    {{.Size}}    {{.Reclaimable}}",
                ]
                return output(exe, args)
            }.value
            guard !Task.isCancelled else { return }
            askingDocker = false;
            docker =
                result?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "Локальный Docker Desktop недоступен. Запустите его и повторите."
        }
    }
    func move(_ batch: [ReviewItem8], store: CleanupStore) {
        guard !testing, !batch.isEmpty, !moving, !store.moving, !store.scanning else { return }
        moving = true; store.moving = true
        let home = FileManager.default.homeDirectoryForCurrentUser
        Task {
            let moved = await Task.detached(priority: .userInitiated) {
                var sent = Set<String>()
                let names = Set(
                    (output("/bin/ps", ["-Aww", "-o", "comm="]) ?? "").split(separator: "\n").map {
                        URL(fileURLWithPath: String($0)).lastPathComponent
                    })
                for row in batch where row.kind != .tools || !names.isEmpty {
                    guard row.valid(home: home, now: Date(), active: names) else { continue }
                    do {
                        try FileManager.default.trashItem(at: row.url, resultingItemURL: nil); sent.insert(row.id)
                    } catch { continue }
                }
                return sent
            }.value
            selection = []; moving = false; store.moving = false
            if !moved.isEmpty { store.reset() }
            message =
                "В Корзине • \(moved.count) из \(batch.count). Изменённые и занятые объекты пропущены. Для свежих данных обновите проверку."
        }
    }
}

struct FileReview8: View {
    @ObservedObject var h: Hub
    @ObservedObject var lab: Tidy8
    @ObservedObject var store: CleanupStore
    @State private var show = false
    @State private var proposed = [ReviewItem8]()
    @State private var limit = 50
    var rows: [ReviewItem8] {
        (store.audit?.review8 ?? []).filter { $0.kind == lab.kind }.sorted {
            $0.item.size == $1.item.size ? $0.id < $1.id : $0.item.size > $1.item.size
        }
    }
    var body: some View {
        Picker("Разбор", selection: $lab.kind) {
            ForEach(TidyKind8.allCases) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden()
        if lab.kind == .photos {
            PhotosView(f: h.finder)
        } else {
            Paper("Проверка хранилища", "internaldrive") {
                HStack {
                    if store.scanning {
                        ProgressView().controlSize(.small); Text(store.activity.step); Spacer()
                        Button("Остановить") { store.cancel() }
                    } else {
                        Hint(
                            store.audit.map { "Последняя проверка • " + stamp($0.checkedOn) }
                                ?? "Одна проверка для всех вкладок, кроме фото.")
                        Spacer()
                        Act(store.audit == nil ? "Проверить всё" : "Обновить всё", "magnifyingglass", true) {
                            store.start()
                        }.disabled(store.moving)
                    }
                }
                if !lab.message.isEmpty { Text(lab.message).foregroundStyle(Color.accentMS) }
            }
            if lab.kind == .change {
                changes
            } else {
                if lab.kind == .tools {
                    Paper("Docker Desktop", "shippingbox") {
                        HStack {
                            Act("Оценить место", "gauge.with.dots.needle.67percent") { lab.checkDocker() }.disabled(
                                lab.askingDocker)
                            if lab.askingDocker { ProgressView().controlSize(.small) }
                            Spacer()
                            Button("Открыть Docker") {
                                NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Docker.app"))
                            }
                            .disabled(!FileManager.default.fileExists(atPath: "/Applications/Docker.app"))
                        }
                        Hint(
                            "Команда docker system df для локального Docker Desktop. Размер и пригодное для очистки место. Управляйте образами, контейнерами и томами в Docker."
                        )
                        if !lab.docker.isEmpty {
                            Text(lab.docker).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
                candidates
            }
        }
    }
    var changes: some View {
        Paper("Куда пропало место", "chart.bar.xaxis") {
            if let prior = lab.previous, let latest = lab.snapshots.last {
                let items = latest.changes(prior)
                RowInfo(
                    "Сравнение проверок", stamp(prior.date) + " → " + stamp(latest.date), "Изменений • \(items.count)")
                if latest.denied > 0 || prior.denied > 0 {
                    Hint("Часть папок недоступна. Различия в правах доступа могут влиять на объёмы.")
                }
                if items.isEmpty { Hint("В сопоставимых папках объём не изменился.") }
                ForEach(items.prefix(30)) { change in
                    HStack {
                        RowInfo(change.name, change.id, "", change.size > 0 ? "arrow.up.right" : "arrow.down.right")
                        Text((change.size > 0 ? "+" : "−") + bytes(abs(change.size))).foregroundStyle(
                            change.size > 0 ? Color.orange : Color.healthy
                        ).monospacedDigit()
                        Button("В Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([
                                URL(fileURLWithPath: change.id, isDirectory: true)
                            ])
                        }
                    }
                }
            } else {
                Hint(
                    lab.snapshots.isEmpty
                        ? "Запустите первую проверку. После следующей увидите, какие папки выросли или уменьшились."
                        : "Первый снимок готов. Повторите проверку, когда на диске изменится объём данных.")
            }
            Hint(
                "Сопоставляем до 800 крупнейших папок от 1 МиБ, видимых в обеих проверках. Вложенные папки могут пересекаться. При включённой истории пути и объёмы хранятся на Mac до 35 дней."
            )
        }
    }
    var explanation: String {
        switch lab.kind {
        case .old:
            "Файлы из «Загрузок» без свежих отметок добавления, изменения или доступа за 90 дней. Проверьте содержимое вручную."
        case .tools:
            "Закройте Xcode, npm и сборки перед очисткой. Следующая сборка может занять больше времени и потребовать интернета. Проекты и архивы Xcode исключены."
        default:
            "Личные папки без содержимого в «Документах», «Загрузках», на рабочем столе и в медиапапках. Скрытые каталоги и пакеты пропускаются."
        }
    }
    var candidates: some View {
        let visible = rows
        let picked = visible.filter { lab.selection.contains($0.id) }
        return Paper(lab.kind.rawValue, "folder") {
            Hint(explanation)
            if let audit = store.audit, !audit.sections.isEmpty {
                HStack {
                    Text("Найдено • \(visible.count)").fontWeight(.semibold)
                    Spacer()
                    Button("Снять выбор") { lab.selection = [] }.disabled(picked.isEmpty)
                    Act("В Корзину • \(picked.count)", "trash", danger: true) {
                        proposed = picked; show = true
                    }.disabled(picked.isEmpty || store.moving || store.scanning)
                }
                LazyVStack(spacing: 10) {
                    ForEach(visible.prefix(limit)) { row in
                        HStack {
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { lab.selection.contains(row.id) },
                                    set: { value in
                                        if value { lab.selection.insert(row.id) } else { lab.selection.remove(row.id) }
                                    })
                            ).labelsHidden().toggleStyle(.checkbox)
                            RowInfo(
                                row.url.lastPathComponent, row.note + "\n" + row.id,
                                row.kind == .empty ? "" : bytes(row.item.size))
                            Button("В Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.url]) }
                        }
                    }
                    if visible.count > limit { Button("Показать ещё") { limit += 50 } }
                }
            }
        }.onChange(of: lab.kind) {
            limit = 50; lab.selection = []
        }
        .alert("Переместить выбранное в Корзину?", isPresented: $show) {
            Button("Отмена", role: .cancel) {}
            Button("В Корзину", role: .destructive) { lab.move(proposed, store: store) }
        } message: {
            Text(
                "Объектов • \(proposed.count)   " + bytes(proposed.reduce(0) { $0 + $1.item.size }) + "\n"
                    + proposed.prefix(5).map { $0.url.lastPathComponent }.joined(separator: "\n")
                    + (proposed.count > 5 ? "\n…" : ""))
        }
    }
}
