import SwiftUI
import AppKit
import UniformTypeIdentifiers
import IOKit.pwr_mgt

@MainActor final class NoSleep: ObservableObject {
    @Published var minutes = 60
    @Published var screen = false
    @Published var end: Date?
    @Published var message = ""
    private var ids = [IOPMAssertionID]()
    private var timeout: Task<Void, Never>?
    func begin() {
        guard !testing, end == nil, (1...720).contains(minutes) else { return }
        let types =
            screen
            ? [kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionTypePreventUserIdleDisplaySleep]
            : [kIOPMAssertionTypePreventUserIdleSystemSleep]
        for type in types {
            var token = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "MacSense — временно без сна" as CFString,
                &token)
            guard result == kIOReturnSuccess else { stop(); message = "macOS отклонила запрос."; return }
            ids.append(token)
        }
        let seconds = minutes * 60
        message = ""
        end = Date().addingTimeInterval(Double(seconds))
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.stop()
        }
    }
    func stop() {
        timeout?.cancel(); timeout = nil
        for id in ids { IOPMAssertionRelease(id) }
        ids = []; end = nil
    }
}
struct AwakePanel: View {
    @ObservedObject var model: NoSleep
    var body: some View {
        Paper("Временно не засыпать", "cup.and.saucer.fill") {
            HStack(spacing: 24) {
                Image(systemName: model.end == nil ? "moon.stars" : "sun.max.fill").font(.system(size: 43))
                    .foregroundStyle(Color.accentMS).frame(width: 90, height: 90).background(
                        Color.accentMS.opacity(0.08), in: .rect(cornerRadius: 23))
                VStack(alignment: .leading, spacing: 9) {
                    if let end = model.end {
                        TimelineView(.periodic(from: Date(), by: 1)) { t in
                            let left = max(0, Int(end.timeIntervalSince(t.date)))
                            Text(String(format: "%02d:%02d:%02d", left / 3600, (left / 60) % 60, left % 60)).font(
                                .largeTitle.bold()
                            ).monospacedDigit()
                        }
                        Text((model.screen ? "Экран и Mac" : "Mac") + " до " + stamp(end, "HH:mm"))
                    } else {
                        Picker("Длительность", selection: $model.minutes) {
                            ForEach([15, 30, 60, 120, 240, 480, 720], id: \.self) { m in
                                Text(m < 60 ? "\(m) минут" : "\(m/60) ч").tag(m)
                            }
                        }.frame(width: 230)
                        Toggle("Оставить экран включённым", isOn: $model.screen)
                    }
                }
                Spacer()
                if model.end == nil {
                    Act("Начать", "play.fill", true) { model.begin() }
                } else {
                    Act("Остановить", "stop") { model.stop() }
                }
            }
            Hint(
                "Таймер временно запрещает автоматический сон от бездействия. Закрытие крышки и команда сна работают по-прежнему. Режим выключится по таймеру или при выходе из приложения. На батарее заряд будет расходоваться быстрее."
            )
            if !model.message.isEmpty { Hint(model.message) }
        }
    }
}
@MainActor final class DocumentBench: ObservableObject {
    @Published var files = [Extra: [URL]]()
    @Published var task: PDFJob = .merge
    @Published var pages = ""
    @Published var active: Extra?
    @Published var status = [Extra: String]()
    @Published var results = [Extra: URL]()
    private var job: Task<JobOutput, Error>?
    private var sharing: NSSharingService?
    func select(_ kind: Extra) {
        guard !testing, active == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.allowsMultipleSelection = kind == .share || (kind == .pdf && task == .merge)
        if kind == .pdf { panel.allowedContentTypes = [.pdf] }
        if kind == .archive {
            panel.allowedContentTypes = ["zip", "rar", "7z"].compactMap { UTType(filenameExtension: $0) }
        }
        guard panel.runModal() == .OK else { return }
        var choices = (kind == .pdf && task == .merge) ? files[kind] ?? [] : []
        for url in panel.urls where !choices.contains(url) { choices.append(url) }
        files[kind] = choices; status[kind] = nil; results[kind] = nil
    }
    func airDrop() {
        guard !testing, let urls = files[.share], !urls.isEmpty else { return }
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            status[.share] = "AirDrop недоступен. Проверьте Wi-Fi, Bluetooth и настройки получателя."; return
        }
        sharing = service; service.perform(withItems: urls)
        status[.share] = "Получатель и статус передачи показаны в окне AirDrop."
    }
    func run(_ kind: Extra) {
        guard !testing, active == nil, let sources = files[kind], let first = sources.first else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = kind == .share ? "Скопировать сюда" : "Создать здесь"
        panel.message =
            kind == .share
            ? "Выберите папку получателя на подключённом сетевом диске. Будут отправлены все файлы из списка."
            : "Создадим новую подпапку для результата. Исходные файлы останутся на месте."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        if kind == .share, (try? folder.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) != false {
            status[kind] = "Папка находится на этом Mac. Подключите сетевую папку через Finder и выберите её."; return
        }
        active = kind; status[kind] = nil; results[kind] = nil
        let mode = task, text = pages
        let worker = Task.detached(priority: .userInitiated) {
            switch kind {
            case .pdf: return try mode.perform(sources, pages: text, to: folder)
            case .share: return try LocalDelivery.copy(sources, to: folder)
            default: return try Unpack.extract(first, to: folder)
            }
        }
        job = worker
        Task {
            do {
                let result = try await worker.value; status[kind] = result.message; results[kind] = result.url
            } catch is CancellationError { status[kind] = "Операция отменена." } catch {
                status[kind] = error.localizedDescription
            }
            active = nil; job = nil
        }
    }
    func cancel() { job?.cancel() }
}
struct DocumentPanel: View {
    @ObservedObject var bench: DocumentBench
    let kind: Extra
    var header: String { kind == .pdf ? "Инструменты PDF" : kind == .archive ? "Распаковать архив" : "Передача файлов" }
    var body: some View {
        let files = bench.files[kind] ?? []
        let merge = kind == .pdf && bench.task == .merge
        Paper(
            header,
            kind == .pdf ? "doc.richtext" : kind == .archive ? "archivebox" : "antenna.radiowaves.left.and.right"
        ) {
            if kind == .pdf {
                Picker("Операция", selection: $bench.task) {
                    ForEach(PDFJob.allCases) { item in Text(item.rawValue).tag(item) }
                }.labelsHidden().pickerStyle(.segmented).disabled(bench.active != nil)
                    .onChange(of: bench.task) {
                        if let first = files.first { bench.files[kind] = [first] }; bench.status[kind] = nil;
                        bench.results[kind] = nil
                    }
                if bench.task == .split {
                    TextField("Страницы, например 1, 3-5. Пустое поле — все страницы", text: $bench.pages)
                        .textFieldStyle(.roundedBorder)
                    Hint("Каждая выбранная страница станет отдельным PDF.")
                } else {
                    Hint(
                        merge
                            ? "Добавьте документы и расставьте их в нужном порядке. До 40 файлов, 1500 страниц и 512 МБ."
                            : "Создаём версию для экрана со сжатием изображений. Итоговый размер зависит от содержимого PDF."
                    )
                }
            } else if kind == .archive {
                Hint(
                    "ZIP, 7Z и RAR. Распакуем в отдельную папку, не заменяя файлы. До 8 ГиБ и 25 000 записей. Ссылки, пароли и многотомные архивы не поддерживаются."
                )
            } else {
                Hint(
                    "Для устройств Apple откройте AirDrop и выберите получателя. Для другого компьютера подключите общую папку в Finder через ⌘K, затем выберите её в MacSense. Проверьте, кому доступна папка."
                )
            }
            Button {
                bench.select(kind)
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: kind == .archive ? "doc.zipper" : "doc.badge.plus").font(.system(size: 27))
                    Text(
                        files.isEmpty
                            ? "Выбрать " + (kind == .archive ? "архив" : kind == .pdf ? "PDF" : "файлы")
                            : (merge ? "Добавить PDF" : "Выбрать другие")
                    ).font(.headline)
                }.frame(maxWidth: .infinity).padding(.vertical, 24).background(
                    Color.accentMS.opacity(0.06), in: .rect(cornerRadius: 14)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14).stroke(
                        Color.accentMS.opacity(0.38), style: StrokeStyle(lineWidth: 1, dash: [6, 5])))
            }.buttonStyle(.plain).foregroundStyle(Color.accentMS).disabled(bench.active != nil)
            if !files.isEmpty {
                ForEach(Array(files.enumerated()), id: \.element) { idx, url in
                    HStack {
                        Text("\(idx+1)").monospacedDigit().foregroundStyle(.secondary)
                        NativeBadge(url: url, size: 24)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                        Spacer()
                        if merge {
                            Button {
                                bench.files[kind]?.swapAt(idx, idx - 1)
                            } label: {
                                Image(systemName: "arrow.up")
                            }.disabled(idx == 0)
                            Button {
                                bench.files[kind]?.swapAt(idx, idx + 1)
                            } label: {
                                Image(systemName: "arrow.down")
                            }.disabled(idx + 1 == files.count)
                        }
                        Button {
                            bench.files[kind]?.remove(at: idx)
                        } label: {
                            Image(systemName: "xmark")
                        }.help("Убрать из списка")
                    }.disabled(bench.active != nil)
                }
                HStack {
                    if bench.active == kind {
                        ProgressView().controlSize(.small); Text("Выполняется…");
                        Button("Остановить") { bench.cancel() }
                    } else {
                        if kind == .share {
                            Act("AirDrop", "airplayaudio", true) { bench.airDrop() }.disabled(bench.active != nil)
                        }
                        Act(
                            kind == .share
                                ? "В сетевую папку…" : kind == .archive ? "Распаковать…" : bench.task.rawValue + "…",
                            "folder", kind != .share
                        ) { bench.run(kind) }.disabled(bench.active != nil || (merge && files.count < 2))
                    }
                }
            }
            if let message = bench.status[kind] { Hint(message) }
            if let result = bench.results[kind] {
                Act("Открыть результат", "folder") { NSWorkspace.shared.open(result) }
            }
        }
    }
}
