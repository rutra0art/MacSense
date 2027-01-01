import SwiftUI

struct ScaleInput {
    let width: Double
    let height: Double
    let percent: Double?
    static func parse(_ raw: String, base: PanelMode) -> Self? {
        let text = raw.lowercased().filter { !$0.isWhitespace }.replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "×", with: "x").replacingOccurrences(of: "х", with: "x")
        let tokens = text.split(separator: "x", omittingEmptySubsequences: false)
        if tokens.count == 2, let w = Int(tokens[0]), let h = Int(tokens[1]), (320...16384).contains(w),
            (200...16384).contains(h)
        {
            return Self(width: Double(w), height: Double(h), percent: nil)
        }
        let number = text.hasSuffix("%") ? String(text.dropLast()) : text
        guard let n = Double(number), n.isFinite, (25...400).contains(n) else { return nil }
        return Self(width: Double(base.width) * 100 / n, height: Double(base.height) * 100 / n, percent: n)
    }
    func match(_ list: [PanelMode], base: PanelMode) -> PanelMode? {
        let exact = list.filter { Double($0.width) == width && Double($0.height) == height }
        if let m = exact.first(where: { $0.retina == base.retina }) ?? exact.first { return m }
        func distance(_ mode: PanelMode) -> Double {
            let dx = Double(mode.width) / width - 1, dy = Double(mode.height) / height - 1
            let ratio = Double(mode.width) / Double(mode.height) - width / height
            return dx * dx + dy * dy + ratio * ratio * 4 + (mode.retina == base.retina ? 0 : 0.1)
        }
        return list.min { distance($0) < distance($1) }
    }
    func exact(_ mode: PanelMode) -> Bool {
        abs(Double(mode.width) - width) < 1 && abs(Double(mode.height) - height) < 1
    }
}
struct CustomScale: View {
    @ObservedObject var panel: DisplayDesk
    let data: ScreenData
    @State private var value = ""
    var base: PanelMode { data.choices.first { $0.standard } ?? data.native ?? data.mode }
    var body: some View {
        let input = ScaleInput.parse(value, base: base)
        let option = input?.match(data.rates, base: base)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text("Свой масштаб")
                TextField("110 % или 1470 × 956", text: $value).textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 206).onSubmit { if let option { panel.chooseSize(option.key) } }
                    .accessibilityIdentifier("display.custom")
                Button("Выбрать") { if let option { panel.chooseSize(option.key) } }.disabled(option == nil)
                Spacer()
                Text("100 % = " + base.dimensions).foregroundStyle(.secondary).font(.callout)
            }
            if let option, let input {
                let ratio = 100 * Double(base.width) / Double(option.width)
                Text(
                    (input.exact(option) ? "Поддерживается • " : "Ближайший режим • ") + option.label + " • "
                        + num(ratio) + " %" + (option.key == panel.target?.key ? " • выбран" : "")
                )
                .font(.callout.weight(.medium)).foregroundStyle(Color.accentMS)
            } else if !value.isEmpty {
                Hint("Введите масштаб от 25 до 400 % или разрешение в формате ширина × высота.")
            }
        }
    }
}
