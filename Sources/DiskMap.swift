import SwiftUI
import AppKit

struct SpaceNode: Identifiable, Equatable {
    let id: String
    var name: String
    var size: Int64
    var folder = true
}
struct DiskAtlas {
    var branches = [String: [SpaceNode]]()
    var roots = [SpaceNode]()
    private var stack = [SpaceNode]()
    mutating func enter(_ path: String, level: Int) {
        guard level == stack.count, level < 10, !(stack.last?.name.lowercased().hasSuffix(".app") ?? false) else {
            return
        }
        stack.append(
            SpaceNode(
                id: path, name: path == "/" ? "Загрузочный диск" : String(path.split(separator: "/").last ?? "Диск"),
                size: 0))
    }
    mutating func account(_ amount: Int64) {
        if !stack.isEmpty { stack[stack.count - 1].size += amount }
    }
    mutating func leave(_ level: Int) {
        guard level >= 0, level == stack.count - 1, let finished = stack.popLast(), finished.size > 0 else { return }
        if let parent = stack.last {
            branches[parent.id, default: []].append(finished)
            account(finished.size)
        } else {
            roots.append(finished)
        }
    }
    mutating func finish() {
        while !stack.isEmpty { leave(stack.count - 1) }
    }
    func children(_ item: SpaceNode?) -> [SpaceNode] {
        guard let item else { return roots }
        var children = branches[item.id] ?? []
        let files = item.size - children.reduce(0) { $0 + $1.size }
        if files > 0 {
            children.append(SpaceNode(id: item.id + "\u{0}", name: "Файлы в папке", size: files, folder: false))
        }
        return children.sorted { $0.size == $1.size ? $0.id < $1.id : $0.size > $1.size }
    }
    static func tiles(_ rows: [SpaceNode], _ rect: CGRect) -> [CGRect] {
        guard rows.count > 1 else { return rows.isEmpty ? [] : [rect] }
        let total = rows.reduce(0) { $0 + Double($1.size) }
        var sum = 0.0, index = 0
        repeat { sum += Double(rows[index].size); index += 1 } while index < rows.count - 1 && sum < total * 0.5
        let ratio = CGFloat(total > 0 ? sum / total : 0.5)
        let wide = rect.width > rect.height
        let pair = rect.divided(
            atDistance: (wide ? rect.width : rect.height) * ratio, from: wide ? .minXEdge : .minYEdge)
        return tiles(Array(rows[..<index]), pair.slice) + tiles(Array(rows[index...]), pair.remainder)
    }
}
struct DiskMapPage: View {
    @ObservedObject var store: CleanupStore
    @State private var trail = [SpaceNode]()
    @State private var count = 24
    let colors: [Color] = [.pine, .purple, .teal, .indigo, .blue, .orange, .mint, .cyan, .pink, .green, .secondary]
    func canEnter(_ row: SpaceNode, _ atlas: DiskAtlas) -> Bool {
        row.folder && atlas.branches[row.id]?.isEmpty == false
    }
    func inspect(_ row: SpaceNode, _ atlas: DiskAtlas) {
        if canEnter(row, atlas) {
            trail.append(row); count = 24
        } else if row.folder && !testing {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.id)])
        }
    }
    var body: some View {
        Paper("Карта диска", "rectangle.split.3x3") {
            HStack {
                Hint("Площадь блока соответствует занятому месту. Выберите папку, чтобы посмотреть её содержимое.")
                Spacer()
                if store.scanning {
                    ProgressView().controlSize(.small); Act("Остановить", "stop") { store.cancel() }
                } else {
                    Act(store.audit == nil ? "Проверить всё" : "Обновить всё", "magnifyingglass", true) {
                        store.start()
                    }.disabled(store.moving)
                }
            }
            if store.scanning {
                RowInfo(
                    store.activity.step, "Объектов • " + store.activity.count.formatted(), bytes(store.activity.bytes))
            }
            if let audit = store.audit, !audit.atlas.roots.isEmpty {
                let atlas = audit.atlas
                let base = trail.last ?? (atlas.roots.count == 1 ? atlas.roots.first : nil)
                let rows = atlas.children(base)
                let visible = Array(rows.prefix(11))
                let tiles =
                    rows.count > 11
                    ? visible + [
                        SpaceNode(
                            id: "rest", name: "Остальные", size: rows.dropFirst(11).reduce(0) { $0 + $1.size },
                            folder: false)
                    ] : visible
                HStack {
                    Button {
                        if !trail.isEmpty { trail.removeLast(); count = 24 }
                    } label: {
                        Image(systemName: "arrow.left")
                    }.disabled(trail.isEmpty)
                    Button("Весь Mac") {
                        trail = []; count = 24
                    }.disabled(trail.isEmpty)
                    Text(base?.id ?? "Все тома").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(bytes(base?.size ?? audit.total)).font(.title3.bold())
                }
                GeometryReader { g in
                    let boxes = DiskAtlas.tiles(tiles, CGRect(origin: .zero, size: g.size))
                    ZStack(alignment: .topLeading) {
                        ForEach(tiles.indices, id: \.self) { i in
                            let box = boxes[i], row = tiles[i]
                            Button {
                                inspect(row, atlas)
                            } label: {
                                RoundedRectangle(cornerRadius: 8).fill(colors[i % colors.count].gradient)
                                    .overlay(alignment: .topLeading) {
                                        if box.width > 60 && box.height > 27 {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(row.name).fontWeight(.bold).lineLimit(1).truncationMode(.middle)
                                                if box.height > 51 { Text(bytes(row.size)).font(.caption) }
                                            }.padding(7).foregroundStyle(.white)
                                        }
                                    }.clipped()
                            }.buttonStyle(.plain).frame(width: max(0, box.width - 3), height: max(0, box.height - 3))
                                .offset(x: box.minX, y: box.minY).help(row.name + " • " + bytes(row.size)).disabled(
                                    !row.folder)
                        }
                    }
                }.frame(height: 225)
                Hint(
                    "Снимок на " + stamp(audit.checkedOn) + " • отказов доступа " + audit.denied.formatted()
                        + ". Для глубоких каталогов и пакетов программ показана сумма без дальнейшей разбивки.")
                ForEach(Array(rows.prefix(count).enumerated()), id: \.element.id) { i, row in
                    HStack {
                        RoundedRectangle(cornerRadius: 4).fill(colors[min(i, 11) % colors.count]).frame(
                            width: 12, height: 12)
                        Button(row.name) { inspect(row, atlas) }.buttonStyle(.plain).lineLimit(1).disabled(!row.folder)
                        Spacer()
                        Text(bytes(row.size)).monospacedDigit()
                        if row.folder {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.id)])
                            } label: {
                                Image(systemName: "folder")
                            }.help("Показать в Finder")
                            if canEnter(row, atlas) {
                                Button {
                                    inspect(row, atlas)
                                } label: {
                                    Image(systemName: "chevron.right")
                                }
                            }
                        }
                    }
                }
                if rows.count > count { Button("Показать ещё") { count += 50 } }
            } else if !store.scanning {
                Hint(
                    "Используется общая проверка хранилища. Она включает сравнение содержимого одинаковых по размеру локальных файлов. Файлы не перемещаются."
                )
                if !store.status.isEmpty { Hint(store.status) }
            }
        }.onChange(of: store.audit?.checkedOn) {
            trail = []; count = 24
        }
    }
}
