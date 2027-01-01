import SwiftUI
import Charts

/// Decorative wave on the status banner. Measurements are drawn only by ActivityPlot.
struct SignalArt: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            guard w > 0 && h > 0 else { return }
            for i in 0...34 {
                var path = Path()
                let a = Double(i) / 34
                for x in stride(from: 0.0, through: w + 2, by: 2.0) {
                    let t = x / w
                    let envelope = sin(t * Double.pi * 0.68)
                    let base = 0.63 + (a - 0.5) * 0.40 + 0.04 * sin(8 * t + a)
                    let phase = (t * 2.7 + 0.58 * a) * Double.pi
                    let wave = 0.32 * envelope * sin(phase) - 0.09 * cos(17 * t - 2 * a)
                    let pt = CGPoint(x: x, y: h * (base + wave))
                    if x == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                let tone = Color(red: 0.52 - 0.25 * a, green: 0.84 + 0.14 * a, blue: 1)
                context.stroke(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [
                            .clear, tone.opacity(0.13), tone.opacity(0.36 + 0.32 * a), Color.white.opacity(0.52),
                        ]), startPoint: .zero, endPoint: CGPoint(x: w, y: 0)), lineWidth: i % 6 == 0 ? 1.15 : 0.68)
            }
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}
struct MainStatus: View {
    @ObservedObject var h: Hub
    var body: some View {
        let warnings = h.warnings
        let first = warnings.first
        let ready = h.live.sampled != nil
        let restore = h.recovery?.canApply == true
        let title =
            first?.title
            ?? (restore ? "Рабочее место изменилось" : ready ? "Mac работает стабильно" : "Проверяем ваш Mac")
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Image(
                        systemName: first != nil
                            ? "exclamationmark.triangle.fill" : restore ? "sunrise.fill" : "checkmark.circle.fill"
                    )
                    .foregroundStyle(first != nil ? Color.orange : Color.mintMS)
                    Text(
                        first != nil
                            ? "Предупреждения • \(warnings.count)"
                            : restore ? "После пробуждения" : ready ? "Без предупреждений" : "Сбор данных"
                    )
                    .font(.system(size: 12.5, weight: .medium))
                    if let date = h.live.sampled {
                        Text("•  " + stamp(date, "HH:mm:ss")).font(.system(size: 12, weight: .medium)).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                Text(title).font(.system(size: 25, weight: .semibold, design: .rounded)).lineLimit(2)
                    .minimumScaleFactor(0.85)
                if let first {
                    Text(first.advice).font(.system(size: 13)).lineLimit(3).foregroundStyle(.white.opacity(0.89))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 11) {
                    Button {
                        h.overlay = .guide(h.primarySymptom)
                    } label: {
                        Label(first == nil ? "Диагностика" : "Разобраться", systemImage: "stethoscope")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(
                                Color(red: 0.08, green: 0.18, blue: 0.4)
                            )
                            .padding(.horizontal, 15).frame(height: 33).background(.white, in: Capsule())
                    }.buttonStyle(.plain).accessibilityIdentifier("diagnosis")
                    Button {
                        h.page = restore ? .devices : first?.page ?? .history
                    } label: {
                        HStack(spacing: 7) {
                            Text(restore ? "Восстановление" : first?.page.rawValue ?? "Что изменилось")
                            Image(systemName: "arrow.right").font(.caption)
                        }.font(.system(size: 13, weight: .medium))
                    }.buttonStyle(.plain).padding(.leading, 4)
                }.padding(.top, 3)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: 174, height: 12)
        }.padding(.horizontal, 23).padding(.vertical, 19).foregroundStyle(.white)
            .background(alignment: .trailing) {
                GeometryReader { g in
                    ZStack(alignment: .trailing) {
                        LinearGradient(
                            colors: h.prefs.tint.tints, startPoint: .leading, endPoint: .trailing)
                        RadialGradient(
                            colors: [.cyan.opacity(0.33), .clear], center: UnitPoint(x: 0.89, y: 0.94), startRadius: 0,
                            endRadius: g.size.width * 0.31)
                        SignalArt().frame(width: g.size.width * 0.58)
                    }
                }
            }.clipShape(.rect(cornerRadius: 21))
    }
}
struct DashboardChart: View {
    let points: [Sample]
    let memory: Double
    let open: () -> Void
    @State private var ram = false
    var body: some View {
        Paper {
            HStack {
                Label("Активность", systemImage: "waveform.path.ecg").font(.system(size: 16, weight: .semibold))
                Spacer()
                Picker("График", selection: $ram) {
                    Text("CPU").tag(false); Text("Память").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 142)
            }
            ActivityPlot(points: Array(points.suffix(48)), key: ram ? \.ram : \.cpu, maxY: ram ? max(1, memory) : 100)
            HStack {
                Text(ram ? "Занято памяти, ГБ" : "Загрузка CPU, %").foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("Процессы →", action: open).buttonStyle(.plain).foregroundStyle(Color.accentMS)
            }
        }
    }
}
struct OverviewChanges: View {
    @ObservedObject var h: Hub
    var body: some View {
        Paper {
            HStack {
                Label("Последние изменения", systemImage: "clock.arrow.circlepath").font(
                    .system(size: 16, weight: .semibold))
                Spacer()
                Button("Вся история →") { h.page = .history }.buttonStyle(.plain).foregroundStyle(Color.accentMS)
            }
            if !h.log.collect { Hint("Запись истории на паузе. Её можно включить в разделе «Приватность».") }
            if let c = h.analysis.periods[3], let line = c.headline {
                Button {
                    h.page = .history
                } label: {
                    Label(line + " за три дня", systemImage: "chart.xyaxis.line")
                }.buttonStyle(.plain)
            }
            if h.log.notes.isEmpty && h.log.collect {
                Hint(
                    "Здесь появятся изменения подключений, питания и версий приложений. Выберите событие, чтобы сравнить показатели до и после него."
                )
            }
            ForEach(Array(h.log.notes.suffix(3).reversed())) { event in
                Button {
                    h.selectedEvent = event.id
                    h.page = .history
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: event.icon).foregroundStyle(Color.accentMS).frame(width: 22)
                        Text(event.text).lineLimit(1)
                        Spacer()
                        Text(stamp(event.date)).font(.callout).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}
