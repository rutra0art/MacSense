import AppKit
import CoreWLAN
import SwiftUI

struct FlowSample {
    var received: Double = 0
    var sent: Double = 0
    var total: Double { received + sent }
    static func parse(_ output: String, minimumFrames: Int = 2) -> [Int: Self] {
        var sample = [Int: Self]()
        var frames = 0
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix(",bytes_in,bytes_out") {
                frames += 1; sample.removeAll(keepingCapacity: true); continue
            }
            let v = line.split(separator: ",")
            guard frames >= minimumFrames, v.count >= 3,
                let pid = v[v.count - 3].split(separator: ".").last.flatMap({ Int($0) }),
                let down = Double(v[v.count - 2]), let up = Double(v[v.count - 1]), down >= 0, up >= 0, down + up > 0
            else { continue }
            sample[pid] = Self(received: down, sent: up)
        }
        return sample
    }
}
struct SpeedReading: Codable {
    var down: Double
    var up: Double
    var rpm: Double?
    static func parse(_ data: Data) -> Self? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func numeric(_ key: String) -> Double? {
            if let number = json[key] as? NSNumber, number.doubleValue.isFinite { return number.doubleValue }
            return nil
        }
        guard let d = numeric("dl_throughput"), let u = numeric("ul_throughput"), d >= 0, u >= 0, d + u > 0 else {
            return nil
        }
        return Self(
            down: d / 1_000_000, up: u / 1_000_000, rpm: numeric("responsiveness") ?? numeric("dl_responsiveness"))
    }
}
struct Consumer: Identifiable {
    let id: String
    var name: String
    var application: URL?
    var flow: FlowSample
    var owner: TaskStat?
    var relay = false
    static func networkService(_ app: URL) -> Bool {
        let name = app.deletingPathExtension().lastPathComponent.lowercased()
        if ["vpn", "proxy", "tunnel", "wireguard", "tailscale", "happ", "outline", "v2ray", "clash"].contains(where: {
            name.contains($0)
        }) {
            return true
        }
        guard app.path.hasPrefix("/Applications/") || app.path.hasPrefix(NSHomeDirectory() + "/Applications/") else {
            return false
        }
        let fm = FileManager.default
        for folder in ["Contents/PlugIns", "Contents/Library/SystemExtensions"] {
            let extensions =
                (try? fm.contentsOfDirectory(at: app.appendingPathComponent(folder), includingPropertiesForKeys: nil))
                ?? []
            for item in extensions where item.pathExtension == "appex" || item.pathExtension == "systemextension" {
                guard let info = Bundle(url: item)?.infoDictionary else { continue }
                let type = (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String
                if type?.contains("networkextension") == true || info["NetworkExtension"] != nil { return true }
            }
        }
        return false
    }
}
struct LocalCheck {
    var power: Bool?
    var radio: RadioSignal?
    var rows = [Consumer]()
    var available = false
    var finished = Date()
    var total: Double { rows.reduce(0) { $0 + $1.flow.total } * 8 / 1_000_000 }
    static func read() -> Self {
        let wifi = CWWiFiClient.shared().interface()?.powerOn()
        let signal = RadioSignal.current()
        guard
            let output = output(
                "/usr/bin/nettop", ["-P", "-L", "2", "-d", "-x", "-J", "bytes_in,bytes_out", "-s", "1"])
        else { return Self(power: wifi, radio: signal) }
        let raw = FlowSample.parse(output)
        let processes = ProcessSample.read()
        let users = Dictionary(processes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var apps = [String: Consumer]()
        for (pid, flow) in raw {
            guard let p = users[pid] else { continue }
            let url = p.ownerURL, key = url?.path ?? "pid" + String(pid)
            var consumer =
                apps[key]
                ?? Consumer(
                    id: key, name: url?.deletingPathExtension().lastPathComponent ?? p.name, application: url,
                    flow: FlowSample())
            consumer.flow.received += flow.received
            consumer.flow.sent += flow.sent
            apps[key] = consumer
        }
        let current = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        for app in current {
            guard let key = app.bundleURL?.path, apps[key] != nil, let process = users[Int(app.processIdentifier)]
            else { continue }
            let relay = app.bundleURL.map(Consumer.networkService) ?? false
            apps[key]?.relay = relay
            if !relay && app.processIdentifier != getpid() && app.bundleIdentifier != "com.apple.finder" {
                apps[key]?.owner = process
            }
            apps[key]?.name = app.localizedName ?? process.name
        }
        return Self(
            power: wifi, radio: signal, rows: apps.values.sorted { $0.flow.total > $1.flow.total },
            available: output.components(separatedBy: ",bytes_in,bytes_out").count >= 3)
    }
    func advice(connected: Bool?, viaWifi: Bool) -> String {
        if connected == false {
            return power == false
                ? "Wi-Fi выключен. Включите его или подключите кабель."
                : "Нет сетевого маршрута. Проверьте подключение в настройках сети."
        }
        if viaWifi, let radio, radio.rssi < -70 {
            return "Слабый сигнал Wi-Fi. Подойдите ближе к роутеру или подключите Ethernet, затем повторите проверку."
        }
        if let busy = rows.first(where: { $0.owner != nil && $0.flow.total > 125000 }) {
            return "Приложение «" + busy.name
                + "» активно передаёт данные. Если оно сейчас не нужно, приостановите загрузку или запросите выход. Затем сравните нагрузку."
        }
        if rows.contains(where: { $0.relay && $0.flow.total > 125000 }) {
            return
                "VPN или сетевой фильтр может передавать данные других программ. Проверьте загрузки в этих программах, оставив защиту включённой."
        }
        if !available {
            return "macOS не предоставила расход трафика по процессам. Проверьте скорость соединения отдельно."
        }
        return
            "Сейчас заметной фоновой передачи у открытых программ нет. Для проверки пропускной способности запустите замер скорости."
    }
}
@MainActor final class ConnectionCoach: ObservableObject {
    var completed: ((SpeedReading) -> Void)?
    @Published var check: LocalCheck?
    @Published var previous: Double?
    @Published var measuring = false
    @Published var looking = false
    @Published var speed: SpeedReading?
    @Published var prior: SpeedReading?
    @Published var message = ""
    private var speedProcess: Process?
    private var operation = UUID()
    func examine() {
        guard !testing, !looking, !measuring else { return }
        looking = true; message = ""
        Task {
            let report = await Task.detached(priority: .utility) { LocalCheck.read() }.value
            previous = check?.total
            check = report; looking = false
        }
    }
    func enableWifi() {
        guard !testing, let device = CWWiFiClient.shared().interface(), !device.powerOn() else { return }
        do { try device.setPower(true); examine() } catch {
            message = "Не удалось включить Wi-Fi. Откройте настройки сети."
        }
    }
    func cancel() {
        operation = UUID()
        if let speedProcess, speedProcess.isRunning { speedProcess.terminate() }
        speedProcess = nil; measuring = false; message = "Замер остановлен."
    }
    func measure() {
        guard !testing, !measuring, !looking else { return }
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
        p.arguments = ["-c", "-M", "12"]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { message = "Не удалось запустить системный тест скорости."; return }
        let ticket = UUID()
        operation = ticket; speedProcess = p; measuring = true; message = ""
        let timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(35)) } catch { return }
            if let self, self.operation == ticket && self.measuring {
                self.cancel(); self.message = "Превышено время замера."
            }
        }
        Task {
            let value = await Task.detached(priority: .utility) { () -> SpeedReading? in
                let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                return p.terminationStatus == 0 ? SpeedReading.parse(bytes) : nil
            }.value
            timeout.cancel()
            guard ticket == operation else { return }
            speedProcess = nil; measuring = false
            if let value {
                prior = speed; speed = value; completed?(value);
                message = "Последний замер • " + stamp(Date(), "HH:mm:ss")
            } else {
                message = "Тест не получил обе скорости. Проверьте доступ к сети и повторите."
            }
        }
    }
}
struct ConnectionPanel: View {
    @ObservedObject var h: Hub
    @ObservedObject var coach: ConnectionCoach
    @State private var speedPrompt = false
    var body: some View {
        Paper("Скорость и фоновые загрузки", "speedometer") {
            HStack {
                Act(coach.check == nil ? "Улучшить соединение" : "Проверить ещё раз", "wand.and.stars", true) {
                    coach.examine()
                }.disabled(coach.looking || coach.measuring)
                    .accessibilityIdentifier("network.improve")
                if coach.looking { ProgressView().controlSize(.small) }
                Spacer()
                if coach.measuring {
                    ProgressView().controlSize(.small)
                    Button("Остановить замер") { coach.cancel() }
                } else {
                    Button("Измерить скорость") { speedPrompt = true }.disabled(coach.looking || h.netOK == false)
                }
            }
            if let check = coach.check {
                Hint(check.advice(connected: h.netOK, viaWifi: h.net == "Wi-Fi"))
                if h.netOK == false && check.power == false { Button("Включить Wi-Fi") { coach.enableWifi() } }
                if let signal = check.radio, h.net == "Wi-Fi" {
                    RowInfo(
                        "Сигнал Wi-Fi", signal.quality + " • " + String(signal.rssi) + " дБм",
                        num(signal.rate, 0) + " Мбит/с по Wi-Fi", "wifi")
                }
                if check.available {
                    RowInfo(
                        "Трафик приложений",
                        coach.previous.map { "Раньше " + num($0, 2) + " Мбит/с" } ?? stamp(check.finished, "HH:mm:ss"),
                        num(check.total, 2) + " Мбит/с", "arrow.up.arrow.down")
                    ForEach(check.rows.prefix(7)) { r in
                        HStack {
                            AppBadge8(h: h, url: r.application, size: 24, fallback: "gearshape")
                            Text(r.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(
                                "↓ " + num(r.flow.received * 8 / 1e6, 2) + "   ↑ " + num(r.flow.sent * 8 / 1e6, 2)
                                    + " Мбит/с"
                            ).monospacedDigit()
                            if let p = r.owner { QuitAppControl(process: p, h: h).frame(width: 22) }
                        }
                    }
                    Hint(
                        "Трафик за секунду включает локальную сеть. При работе через VPN возможен двойной учёт. Выход из выбранного приложения требует подтверждения."
                    )
                }
            } else {
                Hint(
                    "MacSense проверит Wi-Fi и покажет, какие приложения занимают канал. Можно освободить его и повторить проверку. Измерение скорости запускается отдельно."
                )
            }
            if let speed = coach.speed {
                Divider()
                RowInfo(
                    "Загрузка", coach.prior.map { "Было " + num($0.down) + " Мбит/с" } ?? "Получение данных",
                    num(speed.down) + " Мбит/с", "arrow.down")
                RowInfo(
                    "Отдача", coach.prior.map { "Было " + num($0.up) + " Мбит/с" } ?? "Отправка данных",
                    num(speed.up) + " Мбит/с", "arrow.up")
                if let rpm = speed.rpm {
                    RowInfo("Отзывчивость", "Число обращений в минуту", num(rpm, 0) + " RPM", "timer")
                }
            }
            if !coach.message.isEmpty { Hint(coach.message) }
        }
        .alert("Запустить тест пропускной способности?", isPresented: $speedPrompt) {
            Button("Отмена", role: .cancel) {}
            Button("Измерить") { coach.measure() }
        } message: {
            Text(
                (h.limited ? "Включён режим экономии трафика. " : "")
                    + "Системный тест networkQuality подключится к серверам проверки Apple. До 12 секунд будет активно загружать и отправлять тестовые данные. Возможен большой расход трафика и замедление звонков."
            )
        }
    }
}
