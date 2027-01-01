import SwiftUI
import AppKit
import QuickLook

struct ShelfView: View {
    @ObservedObject var h: Hub
    @ObservedObject var f: WorkFiles
    @State private var peek: URL?
    var body: some View {
        Paper("Временная полка", "tray.2") {
            VStack(spacing: 8) {
                Image(systemName: "arrow.down.doc").font(.system(size: 34)).foregroundStyle(h.prefs.tint.solid)
                Text("Перетащите файлы из Finder сюда").font(.headline)
                Text("Потом потяните за имя файла, чтобы перенести его в другое приложение.").font(.callout)
                    .foregroundStyle(.secondary)
                Act("Выбрать файлы", "plus", true) { f.pick() }
            }.padding(.vertical, 22).frame(maxWidth: .infinity)
                .background(h.prefs.tint.solid.opacity(0.06), in: .rect(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16).stroke(
                        h.prefs.tint.solid.opacity(0.5), style: .init(lineWidth: 1.3, dash: [6, 5]))
                }
                .dropDestination(for: URL.self, isEnabled: true) { urls, _ in f.stash(urls) }
            Hint(
                "На полке до 80 ссылок до выхода из MacSense. Удаление с полки не меняет исходный файл. При перетаскивании в другую программу действие определяет получатель."
            )
            if !f.shelf.isEmpty {
                HStack {
                    Text("На полке • \(f.shelf.count)").font(.headline); Spacer(); Button("Очистить") { f.shelf = [] }
                }
                ForEach(f.shelf, id: \.self) { url in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(
                            width: 26, height: 26)
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path).padding(
                            .trailing, 139)
                        Spacer()
                    }.padding(9).background(.primary.opacity(0.045), in: .rect(cornerRadius: 10))
                        .onDrag { NSItemProvider(object: url as NSURL) }
                        .overlay(alignment: .trailing) {
                            HStack {
                                Button("Просмотр") { peek = url };
                                Button {
                                    f.shelf.removeAll { $0 == url }
                                } label: {
                                    Image(systemName: "xmark")
                                }.help("Убрать с полки")
                            }.padding(.trailing, 8)
                        }
                }
            }
        }.quickLookPreview($peek)
    }
}
struct DownloadsView: View {
    @ObservedObject var f: WorkFiles
    @State private var history = false
    @State private var search = ""
    @State private var confirm = false
    @State private var undoing = false
    @State private var review = [RenameItem]()
    @State private var limit = 60
    @State private var peek: URL?
    var rows: [Received] {
        let all = history ? f.session : f.files
        let result = all.filter { search.isEmpty || $0.url.lastPathComponent.localizedCaseInsensitiveContains(search) }
        switch f.order {
        case .date: return result
        case .name:
            return result.sorted {
                $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
        case .size: return result.sorted { $0.stamp.size > $1.stamp.size }
        }
    }
    var body: some View {
        Paper("Порядок в загрузках", "arrow.down.circle") {
            HStack {
                Act("Загрузки", "arrow.down.circle", true) {
                    if let url = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                        f.read(url)
                    }
                }
                Act("Другая папка", "folder") { if let u = chooseFolder4("Открыть папку") { f.read(u) } }
                if let dir = f.dir { Button("Обновить") { f.read(dir) } }
                Spacer()
                if f.busy { ProgressView().controlSize(.small) }
                if !f.undo.isEmpty {
                    Button("Вернуть файлы") {
                        undoing = true; review = f.undo; confirm = true
                    }
                }
            }.disabled(f.busy)
            if let dir = f.dir {
                Text(dir.path).font(.caption).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                Toggle("Обновлять список и предпросмотр при изменениях до выхода", isOn: $f.observe)
                HStack {
                    Picker("Список", selection: $history) {
                        Text("Папка").tag(false); Text("История сеанса").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 226)
                    TextField("Поиск по имени", text: $search).textFieldStyle(.roundedBorder)
                    Picker("Порядок", selection: $f.order) { ForEach(Order4.allCases) { Text($0.rawValue).tag($0) } }
                        .labelsHidden().frame(width: 156)
                }
                if !history {
                    HStack {
                        Button("Выбрать видимые") {
                            f.checked = Set(rows.prefix(limit).map(\.id)); f.preview = []
                        }
                        Button("Снять выбор") {
                            f.checked = []; f.preview = []
                        }
                        Spacer()
                        Act("Разобрать • \(f.checked.count)", "list.bullet.indent") { f.plan() }.disabled(
                            f.checked.isEmpty)
                        if !f.preview.isEmpty {
                            Act("Переместить", "arrow.right", true) {
                                undoing = false; review = f.preview; confirm = true
                            }
                        }
                    }.disabled(f.busy)
                }
            }
            if !f.state.isEmpty { Text(f.state).font(.callout.weight(.medium)) }
            Hint(
                "Одна папка без подпапок и незавершённых загрузок. История содержит до 500 замеченных за сеанс файлов. Используем дату добавления, если она доступна, иначе дату изменения."
            )
            if !history && !f.preview.isEmpty {
                Text("План перемещения • \(f.preview.count)").font(.headline)
                LazyVStack(alignment: .leading) {
                    ForEach(f.preview) { item in
                        RowInfo(
                            item.old.lastPathComponent, "", item.new.deletingLastPathComponent().lastPathComponent,
                            "arrow.right")
                    }
                }
            }
            let shown = rows
            LazyVStack(spacing: 7) {
                ForEach(shown.prefix(limit), id: \.stamp.identity) { item in
                    HStack {
                        if !history {
                            Toggle(
                                "Выбрать",
                                isOn: Binding(
                                    get: { f.checked.contains(item.id) },
                                    set: { on in
                                        if on { f.checked.insert(item.id) } else { f.checked.remove(item.id) }
                                        f.preview = []
                                    })
                            ).labelsHidden().disabled(f.busy)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Text(stamp(item.added) + " • " + item.bucket).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(bytes(item.stamp.size)).monospacedDigit()
                        Button {
                            peek = item.url
                        } label: {
                            Image(systemName: "eye")
                        }.help("Быстрый просмотр")
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([item.url])
                        } label: {
                            Image(systemName: "folder")
                        }.help("Показать в Finder")
                    }.padding(.vertical, 3)
                }
                if shown.count > limit { Button("Ещё") { limit += 60 } }
            }
        }.quickLookPreview($peek).alert(
            undoing ? "Вернуть перемещённые файлы?" : "Переместить файлы по категориям?", isPresented: $confirm
        ) {
            Button("Отмена", role: .cancel) {}
            Button("Подтвердить") { f.move(undoing, review) }
        } message: {
            Text(
                "Количество файлов • \(review.count). Новые папки останутся после отмены. На синхронизируемом диске изменения отразятся и на других устройствах."
            )
        }
    }
}
struct Thumb4: View {
    let photo: Photo8
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            Color.secondary.opacity(0.08)
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
        }.frame(width: 116, height: 86).clipShape(.rect(cornerRadius: 10)).task(id: photo.id) {
            image = nil
            let result = await Task.detached(priority: .utility) {
                photo.current ? PhotoKey.thumbnail(photo.url, limit: 260) : nil
            }.value
            if !Task.isCancelled { image = result }
        }
    }
}
struct PhotosView: View {
    @ObservedObject var f: WorkFiles
    @State private var review: PhotoTrash8?
    var body: some View {
        Paper("Похожие фотографии", "photo.stack") {
            HStack {
                Act("Сравнить в папке", "folder", true) {
                    if let folder = chooseFolder4("Сравнить фото") { f.pictures(folder) }
                }.disabled(f.photoBusy)
                if f.photoBusy {
                    ProgressView().controlSize(.small); if f.scan != nil { Button("Остановить") { f.cancel() } }
                }
                Spacer()
                if let url = f.output {
                    Button("Показать PDF") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                Act("В альбом PDF • \(f.picked.count)", "doc.on.doc") { f.pdf() }.disabled(
                    !(2...40).contains(f.picked.count) || f.photoBusy)
            }
            Hint(
                "Сравниваем до 500 недавних изображений в папке. Файлы без локальной копии и ссылки пропускаем. Синхронизируемые файлы защищены от удаления. Рекомендуем снимок по разрешению и чёткости краёв. Оценка может ошибаться. Нажмите на фото для просмотра. Для PDF отметьте от 2 до 40 снимков."
            )
            if !f.photoNote.isEmpty { Text(f.photoNote).font(.headline) }
        }
        LazyVStack(spacing: 14) {
            ForEach(Array(f.groups.enumerated()), id: \.element.first?.id) { index, group in
                if let first = group.first {
                    PhotoGroup8(f: f, index: index, group: group, suggested: first, review: $review)
                }
            }
        }
        .sheet(item: $review) { plan in
            PhotoReview8(plan: plan) { f.trashPhotos(plan) }
        }
    }
}

private struct PhotoGroup8: View {
    @ObservedObject var f: WorkFiles
    let index: Int
    let group: [Photo8]
    let suggested: Photo8
    @Binding var review: PhotoTrash8?
    @State private var choice: Photo8?
    @State private var peek: URL?
    var keep: Photo8 { choice ?? suggested }
    var body: some View {
        Paper("Группа \(index + 1) • \(group.count)", "photo") {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(group) { item in
                        VStack(spacing: 7) {
                            Button {
                                if item.current {
                                    peek = item.url
                                } else {
                                    f.photoNote = "Файл изменился. Снова сравните папку."
                                }
                            } label: {
                                Thumb4(photo: item)
                            }.buttonStyle(.plain)
                            Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                .help(item.url.lastPathComponent)
                            Text(item.details).font(.caption).foregroundStyle(.secondary)
                            Text("Чёткость • \(Int(item.sharpness.rounded()))").font(.caption).foregroundStyle(
                                .secondary)
                            Text(item.id == suggested.id ? "Рекомендуем" : " ").font(.caption.bold()).foregroundStyle(
                                Color.healthy)
                            Button {
                                choice = item
                            } label: {
                                Label(
                                    item.id == keep.id ? "Оставляем" : "Оставить",
                                    systemImage: item.id == keep.id ? "checkmark.circle.fill" : "circle")
                            }.disabled(f.photoBusy)
                            Toggle(
                                "В PDF",
                                isOn: Binding(
                                    get: { f.picked.contains(item.url) },
                                    set: { on in if on { f.picked.insert(item.url) } else { f.picked.remove(item.url) }
                                    }
                                )
                            ).toggleStyle(.checkbox)
                        }
                        .frame(width: 151).padding(.vertical, 9)
                        .background(
                            item.id == keep.id ? Color.accentMS.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 12))
                    }
                }.padding(.bottom, 7)
            }
            HStack {
                Text("Оставляем «\(keep.url.lastPathComponent)»").lineLimit(1).truncationMode(.middle)
                Spacer()
                if group.contains(where: { $0.state.previewOnly }) {
                    Hint("Синхронизация • только просмотр")
                } else {
                    Act("Проверить остальные • \(group.count - 1)", "eye") {
                        review = PhotoTrash8(group: group, keep: keep)
                    }.disabled(f.photoBusy)
                }
            }
        }.quickLookPreview($peek)
    }
}

private struct PhotoReview8: View {
    let plan: PhotoTrash8
    let submit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var peek: URL?
    @State private var changed = false

    func line(_ photo: Photo8) -> some View {
        HStack {
            Button {
                if photo.current { peek = photo.url } else { changed = true }
            } label: {
                Thumb4(photo: photo)
            }.buttonStyle(.plain)
            RowInfo(photo.url.lastPathComponent, photo.details)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Останется в папке").font(.title2.bold())
            line(plan.keep)
            Divider()
            Text("В Корзину • \(plan.others.count) • \(bytes(plan.total))").font(.headline)
            Hint("Похожие снимки могут отличаться. Проверьте каждый файл перед подтверждением.")
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(plan.others) { photo in line(photo) }
                }
            }.frame(height: 232)
            if changed { Hint("Файлы изменились. Сравните папку заново.") }
            HStack {
                Button("Назад") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Переместить в Корзину…", role: .destructive) { confirm = true }.disabled(changed)
            }
        }
        .padding(22).frame(width: 540)
        .quickLookPreview($peek)
        .alert("Переместить снимки в Корзину?", isPresented: $confirm) {
            Button("Отмена", role: .cancel) {}
            Button("В Корзину", role: .destructive) {
                dismiss(); submit()
            }
        } message: {
            Text("Будет перемещено \(plan.others.count). В папке останется «\(plan.keep.url.lastPathComponent)».")
        }
    }
}
