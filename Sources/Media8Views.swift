import AppKit
import SwiftUI

struct Media8Panel: View {
    @ObservedObject var h: Hub
    @ObservedObject var lab: Media8
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Picker("Медиа", selection: $lab.section) {
                ForEach(Media8Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).accessibilityIdentifier("media8.sections")
            switch lab.section {
            case .clipboard:
                if h.plus.mode == .show {
                    Paper("Буфер скрыт", "eye.slash") { Hint("В режиме презентации история очищена и отключена.") }
                } else if h.prefs.has(.clipboard) {
                    ClipPanel8(h: h, lab: lab)
                } else {
                    Paper("Буфер отключён", "doc.on.clipboard") {
                        Act("Выбрать модули", "slider.horizontal.3") { h.overlay = .configure }
                    }
                }
            case .editor: EditorPanel8(lab: lab)
            case .convert: ConvertPanel8(lab: lab)
            }
        }
    }
}

private struct ClipPanel8: View {
    @ObservedObject var h: Hub
    @ObservedObject var lab: Media8
    @State private var confirm = false
    var body: some View {
        Paper("Изображения и файлы", "photo.on.rectangle") {
            Hint(
                "В памяти MacSense остаются до 15 записей общим объёмом до 64 МБ. Для файлов храним только пути. История выключается и очищается при выходе."
            )
            HStack {
                Act("Добавить из буфера", "plus", true) { lab.read(h, manual: true) }
                    .accessibilityIdentifier("media8.clipboard.read")
                Act("Перейти к тексту", "textformat") {
                    h.extra = nil; h.jump(.clipboard)
                }
                Spacer()
                Status("\(lab.clips.count) / 15")
            }
            HStack {
                Toggle(
                    "Запоминать до выхода",
                    isOn: Binding(
                        get: { lab.listening },
                        set: { if $0 { confirm = true } else { lab.clearClips() } }
                    )
                ).toggleStyle(.switch).controlSize(.small)
                Spacer()
                Button("Очистить и выключить") { lab.clearClips() }
            }
            if lab.listening { Exclusions8(kit: h.toolkit) }
            if !lab.clipNote.isEmpty { Hint(lab.clipNote) }
            ForEach(lab.clips) { clip in
                ListLine()
                HStack(spacing: 10) {
                    if let image = clip.thumbnail {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                            .frame(width: 62, height: 45).clipShape(.rect(cornerRadius: 5))
                    } else {
                        Image(systemName: "doc.on.doc").font(.title2).foregroundStyle(Color.accentMS).frame(width: 62)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(clip.title).lineLimit(1).truncationMode(.middle)
                        Text(clip.detail + " • " + stamp(clip.date, "HH:mm")).foregroundStyle(.secondary).font(.caption)
                    }
                    Spacer()
                    if case .png(let data) = clip.payload {
                        Button("Править") { lab.open(.clipboard(data)) }
                    } else if case .files(let urls) = clip.payload {
                        Button("В Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                    }
                    Button("Копировать") { lab.copy(clip) }
                    Button {
                        lab.clips.removeAll { $0.id == clip.id }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("Убрать из истории")
                }
            }
        }.alert("Запоминать изображения и пути к файлам?", isPresented: $confirm) {
            Button("Отмена", role: .cancel) {}
            Button("Включить до выхода") { lab.listen(h) }
        } message: {
            Text(
                "MacSense проверяет буфер раз в секунду. Защищённые форматы и исключённые приложения пропускаются. Фильтр может ошибаться. Перед копированием личных данных отключите историю."
            )
        }
    }
}

private struct Exclusions8: View {
    @ObservedObject var kit: UtilityKit
    var body: some View {
        DisclosureGroup("Исключить приложения") {
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.processIdentifier != getpid()
            }
            ForEach(apps, id: \.processIdentifier) { app in
                if let id = app.bundleIdentifier {
                    Toggle(
                        app.localizedName ?? id,
                        isOn: Binding(
                            get: { kit.excluded.contains(id) },
                            set: { selected in
                                kit.objectWillChange.send()
                                if selected { kit.excluded.insert(id) } else { kit.excluded.remove(id) }
                            }
                        )
                    ).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Hint("Исключения общие с историей текста. Проверяем приложение, активное в момент чтения буфера.")
        }
    }
}

private struct EditorPanel8: View {
    @ObservedObject var lab: Media8
    var body: some View {
        Paper("Редактор снимков", "pencil.and.outline") {
            HStack {
                Act("Открыть", "photo", lab.image == nil) { lab.selectImage() }
                    .accessibilityIdentifier("media8.editor.open")
                if let image = lab.image {
                    Act("Отменить", "arrow.uturn.backward") { lab.undo() }.disabled(!lab.canUndo)
                    Act("Сохранить PNG", "square.and.arrow.down", true) { lab.saveImage() }
                    Spacer()
                    Text("\(image.width) × \(image.height)").font(.caption).foregroundStyle(.secondary)
                    Button {
                        lab.closeImage()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Закрыть снимок")
                } else if !lab.drawing {
                    Hint(
                        "Выберите снимок или откройте изображение из истории буфера. Оригинал останется без изменений.")
                }
            }.disabled(lab.drawing)
            if let image = lab.image {
                Picker("Инструмент", selection: $lab.tool) {
                    ForEach(Mark8.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if lab.tool == .text {
                    TextField("Текст на снимке", text: $lab.label).textFieldStyle(.roundedBorder)
                }
                if lab.tool == .arrow || lab.tool == .text || lab.tool == .blur {
                    HStack(spacing: 12) {
                        if lab.tool != .blur {
                            Picker("Цвет", selection: $lab.ink) {
                                ForEach(Ink8.allCases, id: \.self) { ink in
                                    Text(ink.rawValue).tag(ink)
                                }
                            }.fixedSize()
                        }
                        Slider(value: $lab.size, in: 8...160, step: 1) {
                            Text(lab.tool == .blur ? "Размытие" : "Размер")
                        }
                        Text("\(Int(lab.size))").monospacedDigit().frame(width: 30)
                    }
                }
                Hint(lab.tool.hint)
                Canvas8(lab: lab, image: image).allowsHitTesting(!lab.drawing)
            }
            if !lab.imageNote.isEmpty { Hint(lab.imageNote) }
            if let url = lab.saved {
                Act("Показать в Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }
}

private struct Canvas8: View {
    @ObservedObject var lab: Media8
    let image: CGImage
    @GestureState private var drag: DragGesture.Value?
    var body: some View {
        GeometryReader { geo in
            let factor = min(geo.size.width / CGFloat(image.width), geo.size.height / CGFloat(image.height))
            let width = CGFloat(image.width) * factor
            let height = CGFloat(image.height) * factor
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable().frame(width: width, height: height)
                if let drag {
                    preview(drag, factor)
                }
            }
            .frame(width: width, height: height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).updating($drag) { value, state, _ in state = value }
                    .onEnded { value in
                        guard factor > 0 else { return }
                        func pixel(_ p: CGPoint) -> CGPoint {
                            CGPoint(x: min(max(0, p.x), width) / factor, y: min(max(0, p.y), height) / factor)
                        }
                        lab.apply(
                            Edit8(
                                tool: lab.tool, start: pixel(value.startLocation), end: pixel(value.location),
                                ink: lab.ink, label: lab.label, size: lab.size))
                    }
            )
            .accessibilityLabel("Снимок. " + lab.tool.hint)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 340).background(Color.paperMS, in: RoundedRectangle(cornerRadius: 8))
    }
    @ViewBuilder func preview(_ drag: DragGesture.Value, _ factor: CGFloat) -> some View {
        let a = drag.startLocation, b = drag.location
        if lab.tool == .arrow {
            Path { p in
                p.move(to: a); p.addLine(to: b)
            }
            .stroke(Color(cgColor: lab.ink.color), lineWidth: max(1, lab.size * factor * 0.21))
        } else if lab.tool == .text {
            Text(lab.label).font(.system(size: max(1, lab.size * factor), weight: .bold))
                .foregroundStyle(Color(cgColor: lab.ink.color)).fixedSize().offset(x: a.x, y: a.y)
        } else {
            Rectangle().fill(lab.tool == .cover ? Color.black : Color.accentMS.opacity(0.2))
                .overlay(Rectangle().stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                .frame(width: abs(b.x - a.x), height: abs(b.y - a.y))
                .offset(x: min(a.x, b.x), y: min(a.y, b.y))
        }
    }
}

private struct ConvertPanel8: View {
    @ObservedObject var lab: Media8
    var body: some View {
        Paper("Конвертер видео и аудио", "waveform.and.film") {
            Hint("Выберите файл на Mac и укажите папку для новой копии. Преобразование выполняется на устройстве.")
            HStack {
                Act("Выбрать файл", "folder", lab.input == nil) { lab.selectMedia() }
                    .accessibilityIdentifier("media8.convert.open")
                if let input = lab.input {
                    Text(input.lastPathComponent).lineLimit(1).truncationMode(.middle)
                }
            }.disabled(lab.converting)
            Picker("Формат", selection: $lab.format) {
                ForEach(Format8.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).disabled(lab.converting)
            if lab.format.video {
                Picker("Качество", selection: $lab.quality) {
                    ForEach(Quality8.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).disabled(lab.converting)
            }
            Hint(lab.format.hint)
            if lab.converting {
                HStack {
                    ProgressView(value: lab.progress)
                    Text(lab.progress.formatted(.percent)).monospacedDigit()
                    Button("Отменить") { lab.cancelConversion() }
                }
            } else if lab.input != nil {
                Act("Преобразовать в " + lab.format.rawValue, "arrow.triangle.2.circlepath", true) { lab.convert() }
            }
            if !lab.conversionNote.isEmpty { Hint(lab.conversionNote) }
            if let result = lab.output {
                HStack {
                    RowInfo(result.url.lastPathComponent, "", "", "checkmark.circle")
                    Act("Показать в Finder", "folder") { NSWorkspace.shared.activateFileViewerSelecting([result.url]) }
                }
            }
        }
    }
}
