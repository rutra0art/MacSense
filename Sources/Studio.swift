import AppKit
import SwiftUI
import ApplicationServices
import Translation
import Vision
@preconcurrency import AVFoundation

enum WordFilter: String, CaseIterable, Identifiable {
    case plain = "Без стилей", lines = "В одну строку", upper = "ПРОПИСНЫЕ", lower = "строчные", list = "Без повторов"
    var id: String { rawValue }
    func format(_ text: String) -> String {
        switch self {
        case .plain: return text
        case .lines: return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        case .upper: return text.uppercased()
        case .lower: return text.lowercased()
        case .list:
            var set = Set<String>()
            return text.components(separatedBy: .newlines).filter { !$0.isEmpty && set.insert($0).inserted }.joined(
                separator: "\n")
        }
    }
}
enum MediaTools {
    static func readText(_ url: URL) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let available = (try? request.supportedRecognitionLanguages()) ?? []
        let selected = ["ru-RU", "en-US"].filter { available.contains($0) }
        if !selected.isEmpty { request.recognitionLanguages = selected }
        try VNImageRequestHandler(url: url).perform([request])
        let words = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        guard !words.isEmpty else { throw LabFailure("Текст не найден. Попробуйте увеличить область.") }
        return words
    }
    static func compress(_ url: URL, into dir: URL) async throws -> (URL, String) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720),
            session.supportedFileTypes.contains(.mp4)
        else { throw LabFailure("Видео не поддерживается.") }
        session.shouldOptimizeForNetworkUse = true
        try await session.export(to: tmp, as: .mp4)
        try Task.checkCancellation()
        guard let original = FileStamp(url)?.size, let final = FileStamp(tmp)?.size, final > 0 else {
            throw LabFailure("Проверьте доступ к файлу.")
        }
        if final >= original { return (url, "Оригинал компактнее. Оставили исходный файл • " + bytes(original)) }
        let target = dir.appendingPathComponent("MacSense-\(UUID().uuidString.prefix(8)).mp4")
        try FileManager.default.copyItem(at: tmp, to: target)
        return (target, "\(bytes(original)) → \(bytes(final)). Оригинал сохранён.")
    }
}
@MainActor final class Studio: ObservableObject {
    @Published var text = ""
    @Published var info = ""
    @Published var movieInfo = ""
    @Published var movie: URL?
    @Published var recording = false
    @Published var processing = false
    @Published var reading = false
    @Published var duration = 30
    private var capture: Process?
    private var temporaryImage: URL?
    private var job: Task<Void, Never>?
    private var generation = UUID()
    func clearText() { text = ""; info = ""; generation = UUID() }
    func stop() {
        if let capture, capture.isRunning { capture.interrupt() }
        job?.cancel(); clearText()
        if let temporaryImage { try? FileManager.default.removeItem(at: temporaryImage) }
    }
    func recognize(_ url: URL, temporary: Bool = false) {
        guard !reading, !testing else { return }
        let token = generation
        reading = true; info = "Распознаём текст…"
        Task {
            defer {
                reading = false; if temporary { try? FileManager.default.removeItem(at: url); temporaryImage = nil }
            }
            do {
                let value = try await Task.detached(priority: .userInitiated) { try MediaTools.readText(url) }.value
                guard token == generation else { return }
                text = value; info = "Готово. Проверьте текст перед вставкой."
            } catch { if token == generation { info = error.localizedDescription } }
        }
    }
    func selectImage() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url { recognize(url) }
    }
    func pickMovie() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.movie]
        guard panel.runModal() == .OK, let url = panel.url, let target = chooseFolder4("Сохранить сжатую копию") else {
            return
        }
        transcode(url, target)
    }
    func transcode(_ url: URL, _ target: URL) {
        guard !testing, !processing else { return }
        processing = true; movie = url; movieInfo = "Подбираем размер копии…"
        job = Task {
            defer { processing = false }
            do {
                let result = try await MediaTools.compress(url, into: target)
                movie = result.0; movieInfo = result.1
            } catch { movieInfo = "Сжатие не удалось. " + error.localizedDescription }
        }
    }
    func screen(video: Bool) {
        guard !testing, capture == nil, !processing, !reading else { return }
        let url: URL
        if video {
            guard let folder = chooseFolder4("Сохранить запись и выбрать область") else { return }
            url = folder.appendingPathComponent("Запись MacSense \(UUID().uuidString.prefix(10)).mov")
        } else {
            url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            temporaryImage = url
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = video ? ["-i", "-v", "-V\(duration)", url.path] : ["-i", "-s", "-x", url.path]
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] task in
            let ok = task.terminationStatus == 0
            Task { @MainActor in
                guard let self else { return }
                self.capture = nil; self.recording = false
                MacSenseApp.instance?.show()
                let available = (FileStamp(url)?.size ?? 0) > 0
                if video {
                    if available {
                        self.transcode(url, url.deletingLastPathComponent())
                    } else {
                        self.movieInfo = "Запись отменена или недоступна. Проверьте разрешение на запись экрана."
                    }
                } else if available && ok {
                    self.recognize(url, temporary: true)
                } else {
                    self.info = "Выделение отменено или запись экрана недоступна.";
                    try? FileManager.default.removeItem(at: url); self.temporaryImage = nil
                }
            }
        }
        capture = proc; recording = video
        if video {
            movieInfo = "Выделите область и начните запись. Остановка в строке меню или по таймеру."; movie = nil
        }
        MacSenseApp.instance?.window.orderOut(nil)
        do { try proc.run() } catch {
            capture = nil; recording = false
            if video { movieInfo = error.localizedDescription } else { info = error.localizedDescription }
            MacSenseApp.instance?.show()
        }
    }
    func finish() { if let capture, capture.isRunning { capture.interrupt() } }
    func fromBoard(_ kit: UtilityKit) {
        guard !testing else { return }
        let pb = NSPasteboard.general, owner = kit.front?.bundleIdentifier ?? ""
        let types = (pb.types ?? []).map(\.rawValue)
        guard !kit.excluded.contains(owner), Clip.allowed("Текст", types: types, owner: owner),
            let value = pb.string(forType: .string), Clip.allowed(value, types: types, owner: owner)
        else { info = "Текст недоступен или пропущен фильтром приватности."; return }
        text = value; info = ""
    }
    func insert(_ app: NSRunningApplication) {
        guard !testing, !app.isTerminated, !text.isEmpty, AXIsProcessTrusted() else {
            info = "Для прямой вставки нужен универсальный доступ. Можно скопировать результат."; return
        }
        let target = AXUIElementCreateApplication(app.processIdentifier)
        var element: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, kAXFocusedUIElementAttribute as CFString, &element) == .success,
            let element, CFGetTypeID(element) == AXUIElementGetTypeID()
        else { info = "Выберите поле ввода в приложении."; return }
        let field = element as! AXUIElement
        var role: CFTypeRef?, sub: CFTypeRef?
        AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &sub)
        guard let role = role as? String, [kAXTextAreaRole, kAXTextFieldRole].contains(role),
            (sub as? String) != kAXSecureTextFieldSubrole,
            AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success
        else {
            info = "Поле не поддерживает прямую вставку. Скопируйте результат."; return
        }
        info = "Вставлено."; app.activate()
    }
}

struct WordsView: View {
    @ObservedObject var h: Hub
    @ObservedObject var s: Studio
    @State private var translation = false
    @State private var to: NSRunningApplication?
    @State private var previous: String?
    @State private var confirm = false
    var body: some View {
        Paper("Текст с экрана и изображения", "text.viewfinder") {
            HStack {
                Act("Выделить область", "viewfinder", true) { s.screen(video: false) }
                Act("Из файла", "photo") { s.selectImage() }
                Act("Из буфера", "doc.on.clipboard") { s.fromBoard(h.toolkit) }
                if s.reading { ProgressView().controlSize(.small) }
                Spacer()
                Button("Очистить") {
                    s.clearText(); previous = nil
                }
            }.disabled(s.reading || s.recording)
            Hint(
                "Для выделения понадобится доступ к записи экрана. Esc отменяет выбор. Текст распознаётся локально и остаётся в этом поле до очистки или выхода."
            )
            TextEditor(text: $s.text).font(.body).frame(minHeight: 116, maxHeight: 240).scrollContentBackground(.hidden)
                .padding(10).background(.primary.opacity(0.055), in: .rect(cornerRadius: 11)).accessibilityLabel(
                    "Рабочий текст")
            HStack {
                Menu("Преобразовать") {
                    ForEach(WordFilter.allCases) { op in
                        Button(op.rawValue) {
                            previous = s.text; s.text = op.format(s.text)
                        }
                    }
                }.frame(width: 145)
                if let original = previous {
                    Button("Вернуть") {
                        s.text = original; previous = nil
                    }
                }
                Button("Перевод") { translation = true }
                    .translationPresentation(isPresented: $translation, text: s.text) { value in
                        previous = s.text; s.text = value
                    }
                Spacer()
                Button("Копировать") {
                    h.toolkit.copy(Clip(text: s.text)); s.info = "Скопирован обычный текст."
                }
                Button("Вставить в окно…") {
                    if let app = h.toolkit.front {
                        to = app; confirm = true
                    } else {
                        s.info = "Сначала выберите поле ввода в другом приложении."
                    }
                }
            }.disabled(s.text.isEmpty || s.reading)
            if !s.info.isEmpty { Text(s.info).font(.callout) }
            Hint(
                "Вставка заменит выделенный текст в последнем приложении. Нужен универсальный доступ. Возможности перевода зависят от языков macOS."
            )
        }.alert("Вставить текст в «\(to?.localizedName ?? dash)»?", isPresented: $confirm) {
            Button("Отмена", role: .cancel) {}
            Button("Вставить") { if let to { s.insert(to) } }
        } message: {
            Text("Обычный текст заменит выделение в активном поле этого приложения.")
        }
    }
}
struct MovieView: View {
    @ObservedObject var s: Studio
    var body: some View {
        Paper("Записать область экрана", "record.circle") {
            HStack {
                Picker("Ограничение", selection: $s.duration) {
                    ForEach([15, 30, 60, 120, 300, 600], id: \.self) { value in
                        Text(value < 60 ? "\(value) с" : "\(value/60) мин").tag(value)
                    }
                }.frame(width: 218).disabled(s.recording)
                Spacer()
                if s.recording {
                    Act("Завершить", "stop.circle", true) { s.finish() }
                } else {
                    Act("Выбрать область и записать", "record.circle", true) { s.screen(video: true) }.disabled(
                        s.processing || s.reading)
                }
            }
            Hint(
                "Выберите папку, затем выделите область в системном интерфейсе. В запись попадает всё видимое внутри неё, включая уведомления. Микрофон и звук выключены. Чтобы прервать запись, используйте кнопку остановки в строке меню."
            )
        }
        Paper("Сжатие видео", "film") {
            Text(
                "После записи MacSense автоматически подготовит копию MP4 до 720p. Сохраним её только при уменьшении размера."
            )
            HStack {
                Act("Сжать готовое видео", "folder") { s.pickMovie() }.disabled(s.recording || s.processing)
                if s.processing { ProgressView().controlSize(.small) }
                Spacer()
                if let file = s.movie {
                    Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
            }
            if !s.movieInfo.isEmpty { Hint(s.movieInfo) }
        }
    }
}
