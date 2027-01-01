import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum Media8Section: String, CaseIterable {
    case clipboard = "Буфер", editor = "Редактор снимков", convert = "Видео и аудио"
}

enum Payload8: Sendable, Equatable {
    case files([URL]), png(Data)
    var cost: Int {
        switch self {
        case .files(let urls): urls.reduce(0) { $0 + $1.absoluteString.utf8.count }
        case .png(let data): data.count
        }
    }
}

struct Clip8: Identifiable, Sendable {
    let id = UUID()
    let date = Date()
    let payload: Payload8
    var thumbnail: CGImage?
    var title: String
    var detail: String

    static func allowed(_ owners: [String], types: [String], excluding: Set<String>) -> Bool {
        guard !owners.isEmpty else { return false }
        return owners.allSatisfy {
            !$0.isEmpty && !excluding.contains($0) && Clip.allowed("проверка", types: types, owner: $0)
        }
    }

    static func files(_ paths: [String]) throws -> Self {
        let urls = try paths.map { path in
            guard path.utf8.count < 8192, let url = URL(string: path), url.isFileURL,
                ["", "localhost"].contains(url.host?.lowercased() ?? ""),
                url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, url.port == nil,
                url.path.hasPrefix("/"), !url.path.contains("\0"), !url.lastPathComponent.isEmpty
            else { throw LabFailure("Поддерживаются только локальные пути к файлам.") }
            return url
        }
        guard let first = urls.first, urls.count <= 32 else { throw LabFailure("Выберите до 32 файлов за раз.") }
        let title = first.lastPathComponent + (urls.count == 1 ? "" : " и ещё \(urls.count - 1)")
        return Self(payload: .files(urls), title: title, detail: "Ссылки на файлы • \(urls.count)")
    }

    @concurrent static func image(_ data: Data) async throws -> Self {
        let decoded = try Image8.load(data)
        try Task.checkCancellation()
        let png = try Image8.png(decoded)
        guard png.count <= 32_000_000 else { throw LabFailure("Размер PNG превышает 32 МБ.") }
        return Self(
            payload: .png(png), thumbnail: try Image8.load(png, thumbnail: 132),
            title: "\(decoded.width) × \(decoded.height)", detail: "PNG • \(bytes(Int64(png.count)))")
    }
}

@MainActor final class Media8: ObservableObject {
    @Published var section: Media8Section = .clipboard
    @Published private(set) var listening = false
    @Published var clips: [Clip8] = []
    @Published var clipNote = ""
    private var change = 0
    private var timer: Timer?
    private var clipJob: Task<Void, Never>?

    @Published var tool: Mark8 = .arrow
    @Published var ink: Ink8 = .red
    @Published var label = ""
    @Published var size: CGFloat = 40
    @Published private(set) var image: CGImage?
    @Published private(set) var imageNote = ""
    @Published private(set) var saved: URL?
    @Published private(set) var drawing = false
    private var previous: [CGImage] = []
    private var renderJob: Task<Void, Never>?
    private var edited = false
    var canUndo: Bool { !previous.isEmpty }

    @Published var format: Format8 = .mp4
    @Published var quality: Quality8 = .original
    @Published private(set) var input: URL?
    @Published private(set) var output: JobOutput?
    @Published private(set) var progress: Double = 0
    @Published private(set) var converting = false
    @Published private(set) var conversionNote = ""
    private var exportJob: Task<Void, Never>?
    var busy: Bool { converting || drawing }

    func stop() {
        clearClips()
        resetImage()
        exportJob?.cancel()
        input = nil
        output = nil
        conversionNote = ""
    }

    func clearClips() {
        timer?.invalidate()
        timer = nil
        clipJob?.cancel()
        clipJob = nil
        listening = false
        clips = []
        clipNote = ""
    }

    func listen(_ h: Hub) {
        guard !testing, !listening, h.plus.mode != .show, h.prefs.has(.clipboard) else { return }
        change = NSPasteboard.general.changeCount
        listening = true
        let tick = Timer(timeInterval: 1, repeats: true) { [weak self, weak h] _ in
            Task { @MainActor in
                guard let self, let h else { return }
                self.read(h, manual: false)
            }
        }
        tick.tolerance = 0.2
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
    }

    func remember(_ clip: Clip8) {
        clips.removeAll { $0.payload == clip.payload }
        clips.insert(clip, at: 0)
        while clips.count > 15 || clips.reduce(0, { $0 + $1.payload.cost }) > 64_000_000 {
            clips.removeLast()
        }
        clipNote = ""
    }

    func read(_ h: Hub, manual: Bool) {
        guard !testing, manual || listening else { return }
        guard h.plus.mode != .show, h.prefs.has(.clipboard) else { clearClips(); return }
        let pb = NSPasteboard.general
        let observedChange = pb.changeCount
        if !manual && observedChange == change { return }
        change = observedChange
        clipJob?.cancel()
        if manual {
            clipNote =
                "Нет подходящего изображения или файла. Защищённые форматы и исключённые приложения пропускаются."
        }
        let owner = NSWorkspace.shared.frontmostApplication
        var sources = [owner?.bundleIdentifier ?? ""]
        if owner?.processIdentifier == getpid() { sources.append(h.toolkit.front?.bundleIdentifier ?? "") }
        let types = (pb.types ?? []).map(\.rawValue)
        guard Clip8.allowed(sources, types: types, excluding: h.toolkit.excluded),
            let items = pb.pasteboardItems, let item = items.first, items.count <= 32,
            items.allSatisfy({ Clip8.allowed(sources, types: $0.types.map(\.rawValue), excluding: h.toolkit.excluded) })
        else { return }
        if item.types.contains(.fileURL) {
            let paths = items.compactMap { $0.string(forType: .fileURL) }
            guard paths.count == items.count, let clip = try? Clip8.files(paths), pb.changeCount == observedChange
            else { return }
            remember(clip)
            return
        }
        let formats: [NSPasteboard.PasteboardType] = [
            .png, .tiff, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier),
        ]
        guard items.count == 1, let type = formats.first(where: { item.types.contains($0) }),
            let data = item.data(forType: type), pb.changeCount == observedChange
        else { return }
        if manual { clipNote = "Готовим миниатюру…" }
        clipJob = Task {
            do {
                let clip = try await Clip8.image(data)
                guard !Task.isCancelled, h.plus.mode != .show, h.prefs.has(.clipboard),
                    Clip8.allowed(sources, types: types, excluding: h.toolkit.excluded)
                else { return }
                remember(clip)
            } catch {
                if manual && !Task.isCancelled { clipNote = error.localizedDescription }
            }
        }
    }

    func copy(_ clip: Clip8) {
        guard !testing else { return }
        let pb = NSPasteboard.general
        let ok: Bool
        switch clip.payload {
        case .files(let urls):
            guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                clipNote = "Некоторые файлы перемещены или недоступны."
                return
            }
            pb.clearContents()
            ok = pb.writeObjects(urls as [NSURL])
        case .png(let data):
            pb.clearContents()
            ok = pb.setData(data, forType: .png)
        }
        change = pb.changeCount
        clipNote = ok ? "Скопировано. Теперь можно вставить через ⌘V." : "Буфер обмена недоступен."
    }

    func confirmReplace() -> Bool {
        guard !drawing else { return false }
        if testing { return !edited }
        guard edited && saved == nil else { return true }
        let alert = NSAlert()
        alert.messageText = "Закрыть снимок без сохранения?"
        alert.informativeText = "Правки останутся только в памяти до закрытия снимка."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Не сохранять")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func closeImage() { if confirmReplace() { resetImage() } }
    private func resetImage() {
        renderJob?.cancel()
        renderJob = nil
        previous = []
        image = nil
        label = ""
        imageNote = ""
        edited = false
        saved = nil
        drawing = false
    }
    func selectImage() {
        guard !testing, !drawing else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
        panel.prompt = "Открыть снимок"
        if panel.runModal() == .OK, let url = panel.url { edit(url) }
    }
    func edit(_ url: URL) { open(.file(url)) }
    func open(_ source: ImageSource8) {
        guard confirmReplace() else { return }
        section = .editor
        render("Открываем снимок…") {
            let loaded = try await Image8.open(source)
            try Task.checkCancellation()
            self.previous = []
            self.image = loaded
            self.label = ""
            self.saved = nil
            self.edited = false
            self.imageNote = ""
            self.size = max(14, min(112, CGFloat(max(loaded.width, loaded.height)) / 42))
        }
    }
    private func render(_ message: String, operation: @escaping @MainActor () async throws -> Void) {
        guard !drawing else { return }
        drawing = true
        imageNote = message
        renderJob = Task {
            defer { if !Task.isCancelled { drawing = false; renderJob = nil } }
            do { try await operation() } catch { if !Task.isCancelled { imageNote = error.localizedDescription } }
        }
    }

    func apply(_ edit: Edit8) {
        guard let image, !drawing else { return }
        render("Применяем правку…") {
            let result = try await Image8.draw(edit, on: image)
            try Task.checkCancellation()
            self.previous.append(image)
            while self.previous.count > 12
                || self.previous.count > 1
                    && self.previous.reduce(
                        0,
                        {
                            $0 + $1.bytesPerRow * $1.height
                        }) > 240_000_000
            { self.previous.removeFirst() }
            self.image = result
            self.edited = true
            self.saved = nil
            self.imageNote = ""
        }
    }
    func undo() {
        guard !drawing, let prior = previous.popLast() else { return }
        image = prior
        saved = nil
        imageNote = ""
    }
    func saveImage() {
        guard !testing, let image, !drawing, let folder = chooseFolder4("Сохранить PNG в этой папке") else { return }
        let url = folder.appendingPathComponent("Снимок MacSense \(UUID().uuidString.prefix(8)).png")
        render("Сохраняем PNG…") {
            try await Image8.save(image, to: url)
            try Task.checkCancellation()
            self.saved = url
            self.imageNote = "Копия сохранена. Все правки включены в PNG."
        }
    }

    func selectMedia() {
        guard !testing, !converting else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        input = url
        output = nil
        conversionNote = ""
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .audio), format.video {
            format = .m4a
        }
    }
    func convert() {
        guard !testing, !converting, let input, let folder = chooseFolder4("Сохранить новую копию") else { return }
        let plan = Conversion8(source: input, format: format, quality: quality)
        progress = 0
        output = nil
        converting = true
        conversionNote = "Готовим \(format.rawValue)…"
        exportJob = Task { [self] in
            defer { converting = false; exportJob = nil }
            do {
                let result = try await plan.run(in: folder) { [weak self] value in
                    self?.progress = min(max(value, 0), 1)
                }
                if self.input != nil { output = result; conversionNote = result.message }
            } catch {
                if self.input != nil {
                    conversionNote =
                        Task.isCancelled
                        ? "Преобразование отменено." : "Не удалось преобразовать файл. " + error.localizedDescription
                }
            }
        }
    }
    func cancelConversion() {
        conversionNote = "Отменяем преобразование…"
        exportJob?.cancel()
    }
}
