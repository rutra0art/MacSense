import AppKit
import SwiftUI

struct QuickSearch: View {
    @ObservedObject var h: Hub
    @State var query = ""
    @State private var cursor = 0
    @FocusState private var focus: Bool
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let hits = SearchHit.results(query, notes: h.log.notes)
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.accentMS).font(.title2)
                TextField("Команда, вопрос или раздел", text: $query).focused($focus).textFieldStyle(.plain)
                    .font(.title3).accessibilityIdentifier("search.query")
                    .onSubmit { if hits.indices.contains(cursor) { h.select(hits[cursor]) } }
                    .onChange(of: query) { cursor = 0 }
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            if hits.isEmpty {
                ContentUnavailableView(
                    "Совпадений нет", systemImage: "magnifyingglass",
                    description: Text("Попробуйте «батарея», «очистка» или «звук»."))
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(hits.enumerated()), id: \.element.id) { index, item in
                                Button {
                                    h.select(item)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(
                                            systemName: item.command?.icon ?? item.section?.icon
                                                ?? (item.symptom != nil ? "stethoscope" : item.page.icon)
                                        )
                                        .foregroundStyle(Color.accentMS).frame(width: 30)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.title).font(.headline).lineLimit(1)
                                            Text(item.detail).foregroundStyle(.secondary).font(.callout).lineLimit(1)
                                        }
                                        Spacer()
                                        if index == cursor { Image(systemName: "return").foregroundStyle(.secondary) }
                                    }.padding(10).background(
                                        index == cursor ? Color.accentMS.opacity(0.12) : .clear,
                                        in: .rect(cornerRadius: 11)
                                    ).contentShape(Rectangle())
                                }.buttonStyle(.plain).id(index).accessibilityIdentifier("result." + item.id)
                                    .onHover { if $0 { cursor = index } }
                            }
                        }.padding(10)
                    }.onChange(of: cursor) { reader.scrollTo(cursor) }
                        .onChange(of: query) { reader.scrollTo(0, anchor: .top) }
                }
            }
            Divider()
            HStack {
                Text("↑ ↓  Выбор      ↵  Открыть")
                Spacer()
                Text("Команды, разделы и события")
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 12)
        }.frame(width: 600, height: 456)
            .onAppear { focus = true }
            .onKeyPress(.downArrow) {
                cursor = min(max(0, hits.count - 1), cursor + 1); return .handled
            }
            .onKeyPress(.upArrow) {
                cursor = max(0, cursor - 1); return .handled
            }
    }
}
struct CompactWidget: View {
    @ObservedObject var h: Hub
    let open: (Page) -> Void
    let diagnose: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                BrandMark(size: 28)
                Text("MacSense").font(.system(size: 17, weight: .bold, design: .rounded))
                Spacer()
                Button {
                    MacSenseApp.instance?.toggleMeter()
                } label: {
                    Image(systemName: "macwindow").foregroundStyle(Color.accentMS)
                }.buttonStyle(.plain).help("Плавающий монитор").accessibilityLabel("Плавающий монитор")
                if h.loading { ProgressView().controlSize(.small) }
                Button {
                    h.check()
                } label: {
                    Image(systemName: "arrow.clockwise").foregroundStyle(Color.accentMS)
                        .frame(width: 28, height: 28).background(Color.accentMS.opacity(0.10), in: Circle())
                }.buttonStyle(.plain)
                    .disabled(h.loading).accessibilityLabel("Проверить Mac").accessibilityIdentifier("widget.refresh")
            }
            let v = h.live
            if let issue = h.warnings.first {
                Button {
                    open(issue.page)
                } label: {
                    Label(issue.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.amberMS)
                        .lineLimit(2).multilineTextAlignment(.leading).font(.callout.bold())
                }.buttonStyle(.plain)
            } else if h.recovery?.canApply == true {
                Button {
                    open(.devices)
                } label: {
                    Label("Восстановить после сна", systemImage: "sunrise.fill")
                        .font(.callout.weight(.medium)).foregroundStyle(Color.accentMS)
                }.buttonStyle(.plain)
            } else {
                Label(
                    v.sampled == nil ? "Получаем показатели" : "Нет предупреждений",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.callout.weight(.medium)).foregroundStyle(Color.healthy)
            }
            VStack(spacing: 13) {
                bar("Процессор", "cpu", v.cpu.map { num($0, 0) + " %" } ?? dash, (v.cpu ?? 0) / 100, .load, .accentMS)
                bar("Память", "memorychip", v.mem.map { num($0) + " ГБ" } ?? dash, (v.mem ?? 0) / h.ram, .load, .purple)
                if let b = v.battery {
                    bar("Батарея", "battery.75percent", "\(b.percent) %", Double(b.percent) / 100, .energy, .healthy)
                }
                bar(
                    "Свободно", "internaldrive", v.disk.map { num($0.0, 0) + " ГБ" } ?? dash,
                    v.disk.map { $0.1 > 0 ? $0.0 / $0.1 : 0 } ?? 0, .files, .orange)
            }.padding(14).background(.primary.opacity(0.04), in: .rect(cornerRadius: 15))
            HStack {
                Act("Обзор", "", true) { open(.overview) }
                Act("Диагностика", action: diagnose)
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }.help("Завершить MacSense").accessibilityLabel("Завершить MacSense")
            }
        }.padding(18).frame(width: 336).tint(Color.accentMS)
    }
    func bar(_ label: String, _ icon: String, _ value: String, _ amount: Double, _ page: Page, _ color: Color)
        -> some View
    {
        Button {
            open(page)
        } label: {
            VStack(spacing: 7) {
                HStack {
                    Image(systemName: icon).frame(width: 17).foregroundStyle(color)
                    Text(label)
                    Spacer()
                    Text(value).monospacedDigit().fontWeight(.semibold)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }
                GeometryReader { geo in
                    Capsule().fill(.primary.opacity(0.08)).overlay(alignment: .leading) {
                        Capsule().fill(color.gradient).frame(width: geo.size.width * min(1, max(0, amount)))
                    }
                }.frame(height: 4)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
