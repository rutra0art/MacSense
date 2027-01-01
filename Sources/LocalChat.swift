import SwiftUI
import FoundationModels

@MainActor extension Hub {
    func answer(_ text: String) -> (String, Page) {
        let v = live
        let words = text.lowercased()
        func has(_ terms: [String]) -> Bool { terms.contains { words.contains($0) } }
        if has(["ноч", "пробуж", "спал", "сна", "спит", "сон"]) {
            if let s = overnight.first {
                let difference = s.loss.map { String(-$0) + " п. п." } ?? "неизвестно"
                return (
                    "Самый долгий ночной сон длился \(Int(s.elapsed/60)) мин. Фоновых выходов \(s.background.count). Изменение заряда за этот период • "
                        + difference + ".", .energy
                )
            }
            return ("Нужен завершённый период сна. Обновите журнал после пробуждения.", .energy)
        }
        if has(["заряд", "батар", "аккум", "садит", "энерг", "разряд"]) {
            guard let b = v.battery else { return ("Mac не передал данные батареи.", .energy) }
            var info = "\(b.state) • \(b.percent) %. "
            if let recent = analysis.periods[3]?.recent.power, let rate = recent.rate {
                info += "Средняя скорость разряда за три дня составила \(num(rate)) п. п./ч."
                if let top = recent.ranked.first {
                    info +=
                        " При снижении заряда чаще лидировал по CPU процесс \(top.name). Это совпадение, прямой замер энергии недоступен."
                }
            } else {
                info += "Для оценки нужны 20 минут записи при работе от батареи."
            }
            return (info, .energy)
        }
        if has(["мест", "папк", "диск", "хранилищ", "файл"]) {
            var info = v.disk.map { "Свободно \(num($0.0)) из \(num($0.1)) ГБ." } ?? "Нет данных о диске."
            if let snapshot = watch.saved, let first = snapshot.before(0), let last = snapshot.points.last {
                info += " Изменение выбранной папки с последнего снимка • " + bytes(last.total - first.total) + "."
            } else {
                info += " В «Утилитах» можно включить наблюдение за одной папкой."
            }
            return (info, .files)
        }
        if has(["wi-fi", "wifi", "вайф", "сеть", "интернет", "скорост"]) {
            var info = "Маршрут • " + net + "."
            if let flow = toolkit.transfers.last {
                info +=
                    " Текущий приём \(num(flow.down,2)) Мбит/с, отправка \(num(flow.up,2)) Мбит/с. Это текущий трафик."
            }
            return (info + " Внешнюю доступность можно проверить отдельно.", .network)
        }
        if has(["окн", "экран", "usb", "монитор", "звук"]) {
            return (
                "Дисплеев \(display.count), USB-устройств \(v.usb?.count ?? 0). "
                    + (afterSleep ?? "После сна смогу проверить, какие устройства вернулись."), .devices
            )
        }
        if has(["памя", "ram", "оператив", "утеч"]) {
            var info = "Занято " + (v.mem.map { num($0) + " ГБ" } ?? dash) + " из " + num(ram, 0) + " ГБ."
            if let app = pilot.grows.first {
                info += " Выросла память процесса \(app.current.name) • +\(bytes(app.delta))."
            } else if let top = v.tasks.max(by: { $0.memory < $1.memory }) {
                info += " Больше всего занимает \(top.name) • \(bytes(top.memory))."
            }
            return (info + " Учитывайте, что процессы используют общие страницы памяти.", .load)
        }
        if has(["гре", "шум", "нагруз", "медл", "тормоз", "процесс", "завис", "cpu", "температур"]) {
            let cpu = v.cpu.map { num($0, 0) + " %" } ?? dash
            var info = "Нагрузка CPU • \(cpu). Тепловой уровень • \(v.thermalText.lowercased())."
            if let t = v.tasks.first { info += " Сейчас лидирует \(t.name) • \(num(t.cpu,0)) % одного ядра." }
            return (info + " Для недавней задержки откройте «Последние 10 минут».", .load)
        }
        if has(["измен", "нового", "обновл"]) {
            return (
                log.notes.last.map {
                    "Последнее событие • " + stamp($0.date) + ". " + $0.text + ". Сравните замеры до и после него."
                } ?? "Пока нет событий для сравнения.", .history
            )
        }
        if let warning = warnings.first { return (warning.title + ". " + warning.advice, warning.page) }
        return (
            "Сейчас активных предупреждений нет. Спросите о расходе батареи, памяти, сети, сне, диске или нагреве.",
            .overview
        )
    }
    func ask(_ raw: String, withModel: Bool) {
        let question = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))
        guard !question.isEmpty, !pilot.busy else { return }
        let (reply, destination) = answer(question)
        pilot.messages.append(PilotMessage(person: true, body: question))
        pilot.messages = Array(pilot.messages.suffix(39))
        guard withModel, Assistant.ready, !testing else {
            pilot.messages.append(PilotMessage(person: false, body: reply, page: destination)); return
        }
        let numeric =
            "CPU \(live.cpu ?? -1) %, memory \(live.mem ?? -1) GiB, free disk \(live.disk?.0 ?? -1) GB, charge \(live.battery?.percent ?? -1) %, thermal state \(live.thermal) (0 normal, 3 critical), warnings \(warnings.count). Negative metric means unavailable."
        let thread = pilot.messages.filter(\.person).suffix(3).map(\.body).joined(separator: "\n")
        pilot.busy = true
        pilot.chatTask = Task {
            let model = SystemLanguageModel.default
            let language = model.supportsLocale(Locale(identifier: "ru")) ? "Russian" : "English"
            let session = LanguageModelSession(
                model: model,
                instructions:
                    "Help with the user's latest Mac status question. Respond in \(language) in up to three short sentences. Use only supplied measurements. Never claim access to other data. Do not instruct changes or give commands. State uncertainty about causes."
            )
            var result = reply
            do { result = try await session.respond(to: numeric + "\nUser questions:\n" + thread).content } catch {}
            guard !Task.isCancelled else { return }
            self.pilot.messages.append(PilotMessage(person: false, body: result, page: destination));
            self.pilot.busy = false
        }
    }
}
struct ChatPanel: View {
    @ObservedObject var h: Hub
    @ObservedObject var p: PilotHistory
    @State private var question = ""
    @State private var useAI = false
    var body: some View {
        Paper("Спросить MacSense", "bubble.left.and.bubble.right") {
            HStack {
                Status(useAI && Assistant.ready ? "Локальная модель Apple" : "Локальные правила", true)
                if Assistant.ready { Toggle("Модель Apple", isOn: $useAI) }
                Spacer()
                Button("Очистить") { p.clearChat() }.disabled(p.messages.isEmpty)
            }
            Hint(
                (Assistant.ready ? Assistant.status() + ". " : "")
                    + "Работает без интернета. Чат живёт в памяти до выхода и не выполняет команды.")
            HStack {
                ForEach(["Почему тормозит Mac?", "Как прошла ночь?", "Куда уходит память?"], id: \.self) { q in
                    Button(q) { h.ask(q, withModel: useAI) }.disabled(p.busy)
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        if p.messages.isEmpty {
                            Text("Задайте вопрос о показателях этого Mac.").foregroundStyle(.secondary).padding(
                                .top, 30)
                        }
                        ForEach(p.messages) { message in
                            HStack {
                                if message.person { Spacer(minLength: 54) }
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(message.body).textSelection(.enabled).fixedSize(
                                        horizontal: false, vertical: true)
                                    if let page = message.page {
                                        Button("Открыть «" + page.rawValue + "» →") { h.page = page }.buttonStyle(
                                            .plain
                                        ).foregroundStyle(Color.accentMS)
                                    }
                                }.padding(13).background(
                                    (message.person ? h.prefs.tint.solid : Color.primary).opacity(
                                        message.person ? 0.13 : 0.052), in: .rect(cornerRadius: 13))
                                if !message.person { Spacer(minLength: 54) }
                            }.id(message.id)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 210).onChange(of: p.messages.last?.id) {
                    if let id = p.messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            HStack {
                TextField("Вопрос о вашем Mac", text: $question).textFieldStyle(.roundedBorder).onSubmit { send() }
                if p.busy { ProgressView().controlSize(.small) }
                Act("Спросить", "arrow.up", true) { send() }.disabled(
                    p.busy || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
    func send() { guard !p.busy else { return }; h.ask(question, withModel: useAI); question = "" }
}
