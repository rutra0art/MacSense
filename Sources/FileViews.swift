import SwiftUI
import AppKit
import QuickLook

struct ConversionPanel: View {
    @ObservedObject var lab: FileLab
    var body: some View {
        Paper("Конвертер", "doc.richtext") {
            Hint(
                "Изображения в PNG, JPG, HEIC или PDF. Текст и RTF в PDF, RTF или TXT. Из PDF можно извлечь текст или вывести страницы в PNG и JPG. Оригиналы останутся на месте."
            )
            HStack {
                Act("Выбрать файлы", "folder") { lab.choose(convert: true) }
                Spacer()
                if !lab.formats.isEmpty && !lab.convertFiles.isEmpty {
                    Picker("Формат", selection: $lab.format) {
                        ForEach(lab.formats) { format in Text(format.name).tag(format) }
                    }.frame(width: 164)
                    Act("Конвертировать", "arrow.right", true) { lab.convert() }
                }
            }.disabled(lab.busy)
            if lab.busy { ProgressView().controlSize(.small) }
            if !lab.convertNote.isEmpty { Hint(lab.convertNote) }
            if let url = lab.exports { Button("Открыть папку результата") { NSWorkspace.shared.open(url) } }
            if !lab.convertFiles.isEmpty {
                Text("Выбрано файлов • \(lab.convertFiles.count)").font(.headline)
                ForEach(lab.convertFiles.prefix(25), id: \.path) { file in
                    RowInfo(file.lastPathComponent, "", file.pathExtension.uppercased(), "doc")
                }
            }
            Hint(
                "Для многостраничной картинки берётся первый кадр. Экспорт PDF в текст требует текстового слоя. При преобразовании форматирование и метаданные могут измениться."
            )
        }
    }
}
struct RenamePanel: View {
    @ObservedObject var lab: FileLab
    @State private var confirm = false
    @State private var backwards = false
    var body: some View {
        Paper("Пакетное переименование", "character.cursor.ibeam") {
            HStack {
                Act("Выбрать файлы", "folder") { lab.choose(convert: false) }
                Text("Выбрано • \(lab.names.count)").foregroundStyle(.secondary)
                Spacer()
                if !lab.undo.isEmpty {
                    Button("Вернуть прежние имена") {
                        backwards = true; confirm = true
                    }
                }
            }
            HStack {
                TextField("Префикс", text: $lab.prefix)
                TextField("Найти в имени", text: $lab.find)
                TextField("Заменить на", text: $lab.replace)
            }.textFieldStyle(.roundedBorder)
            Toggle("Добавить порядковый номер перед названием", isOn: $lab.numbered)
            HStack {
                Act("Предпросмотр", "eye") { lab.plan() }.disabled(lab.names.isEmpty)
                if !lab.renames.isEmpty {
                    Act("Переименовать", "pencil", true) {
                        backwards = false; confirm = true
                    }
                }
            }
            if !lab.renameNote.isEmpty { Hint(lab.renameNote) }
            Hint(
                "Расширения сохраняются. Совпадающие имена блокируют операцию. Можно отменить последнее переименование, пока приложение открыто и файлы не менялись."
            )
            LazyVStack(alignment: .leading, spacing: 9) {
                ForEach(lab.renames) { row in
                    HStack {
                        Text(row.old.lastPathComponent).lineLimit(1).truncationMode(.middle).help(row.old.path)
                        Spacer()
                        Image(systemName: "arrow.right")
                        Text(row.new.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(
                            row.new.path)
                    }
                }
            }
        }.onChange(of: lab.prefix) { lab.renames = [] }
            .onChange(of: lab.find) { lab.renames = [] }
            .onChange(of: lab.replace) { lab.renames = [] }
            .onChange(of: lab.numbered) { lab.renames = [] }
            .alert(backwards ? "Вернуть имена?" : "Применить новые имена?", isPresented: $confirm) {
                Button("Отмена", role: .cancel) {}
                Button("Применить") { lab.apply(backwards) }
            } message: {
                Text(
                    "Изменятся имена файлов • \(backwards ? lab.undo.count:lab.renames.count). В синхронизируемой папке изменения будут видны и на других устройствах."
                )
            }
    }
}
struct ShotsPanel: View {
    @ObservedObject var h: Hub
    @ObservedObject var lab: FileLab
    @State private var preview: URL?
    var body: some View {
        Paper("Снимки экрана", "camera.viewfinder") {
            HStack {
                Act("Выбрать папку", "folder", true) { lab.selectFolder() }
                Toggle("Все изображения", isOn: $lab.includeAll).onChange(of: lab.includeAll) { lab.refresh() }
                Spacer()
                if lab.loadingShots { ProgressView().controlSize(.small) }
                Button("Обновить") { lab.refresh() }.disabled(lab.folder == nil)
            }
            Hint(
                "Выберите папку со снимками. Ищем стандартные названия скриншотов в самой папке и сортируем по дате. Для переименованных снимков включите показ всех изображений."
            )
            if let folder = lab.folder {
                RowInfo(
                    folder.lastPathComponent, "Найдено \(lab.shots.count) • выбрано \(lab.selected.count)",
                    bytes(lab.shots.filter { lab.selected.contains($0.id) }.reduce(0) { $0 + $1.size }), "photo")
            }
            if !lab.selected.isEmpty {
                HStack {
                    if h.prefs.has(.rename) { Act("Переименовать", "pencil") { transfer(false) } }
                    if h.prefs.has(.convert) {
                        Act("Конвертировать", "doc.richtext") { transfer(true) }.disabled(lab.busy)
                    }
                    Button("Снять выбор") { lab.selected = [] }
                }
            }
            LazyVStack(spacing: 12) {
                ForEach(lab.shots) { row in
                    HStack {
                        Toggle(
                            row.url.lastPathComponent,
                            isOn: Binding(
                                get: { lab.selected.contains(row.id) },
                                set: { on in if on { lab.selected.insert(row.id) } else { lab.selected.remove(row.id) }
                                })
                        )
                        .toggleStyle(.checkbox).lineLimit(1)
                        Spacer()
                        Text(stamp(row.modified)).font(.caption).foregroundStyle(.secondary)
                        Text(bytes(row.size)).monospacedDigit()
                        Button {
                            h.media8.edit(row.url)
                            h.openExtra(.media)
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .accessibilityLabel("Редактировать снимок").disabled(h.media8.busy)
                        Button {
                            preview = row.url
                        } label: {
                            Image(systemName: "eye")
                        }.accessibilityLabel("Просмотреть")
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([row.url])
                        } label: {
                            Image(systemName: "folder")
                        }.accessibilityLabel("В Finder")
                    }
                }
            }
        }.quickLookPreview($preview)
    }
    func transfer(_ convert: Bool) {
        lab.assign(lab.shots.filter { lab.selected.contains($0.id) }.map(\.url), convert: convert)
        h.jump(convert ? .convert : .rename)
    }
}
