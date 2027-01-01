import SwiftUI
import AppKit
import AVFoundation
import CoreAudio
import CoreMediaIO
import ApplicationServices

struct AppTraffic: Identifiable {
    let name: String
    let received: Int64
    let sent: Int64
    var id: String { name }
    var total: Int64 { received + sent }
    static func parse(_ text: String) -> [Self]? {
        var samples = 0
        var rows = [String: (Int64, Int64)]()
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix(",bytes_in,bytes_out") { samples += 1; rows = [:]; continue }
            guard samples > 1 else { continue }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 4, let a = Int64(fields[fields.count - 3]), let b = Int64(fields[fields.count - 2]),
                a >= 0, b >= 0, a + b > 0
            else { continue }
            let raw = fields.dropLast(3).joined(separator: ",")
            let name: String
            if let idx = raw.lastIndex(of: "."), Int(raw[raw.index(after: idx)...]) != nil {
                name = String(raw[..<idx])
            } else {
                name = raw
            }
            let current = rows[name] ?? (0, 0)
            rows[name] = (current.0 + a, current.1 + b)
        }
        guard samples >= 2 else { return nil }
        return rows.map { Self(name: $0.key, received: $0.value.0, sent: $0.value.1) }.sorted { $0.total > $1.total }
    }
    static func measure() -> [Self]? {
        guard
            let raw = output(
                "/usr/bin/nettop", ["-n", "-P", "-x", "-d", "-L", "2", "-s", "1", "-J", "bytes_in,bytes_out"])
        else { return nil }
        return parse(raw)
    }
}
struct Health4: Identifiable {
    let name: String
    let state: String
    let info: String
    var id: String { name }
    static func backupDate(_ s: String) -> Date? {
        let text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = text.range(of: #"\d{4}-\d{2}-\d{2}-\d{6}"#, options: .regularExpression) else { return nil }
        let fmt = DateFormatter(); fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.dateFormat = "yyyy-MM-dd-HHmmss"
        return fmt.date(from: String(text[range]))
    }
    static func drive(_ url: URL, name: String) -> Self {
        guard let data = runCommand("/usr/sbin/diskutil", ["info", "-plist", url.path], timeout: 6),
            let row = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return Self(name: name, state: "Нет данных", info: "Проверьте подключение накопителя.") }
        let value = row["SMARTStatus"] as? String
        let status: String
        switch value {
        case "Verified": status = "S.M.A.R.T. в норме"
        case "Failing": status = "S.M.A.R.T. • ошибка"
        default: status = "S.M.A.R.T. недоступен"
        }
        let info = [
            row["BusProtocol"] as? String, row["FilesystemName"] as? String,
            (row["SolidState"] as? Bool) == true ? "SSD" : nil,
            (row["TotalSize"] as? NSNumber).map { bytes($0.int64Value) },
        ].compactMap { $0 }.joined(separator: " • ")
        return Self(name: name, state: status, info: info)
    }
    static func check() -> ([Self], String) {
        let stampText = output("/usr/bin/tmutil", ["latestbackup", "-t"]) ?? ""
        let backup = backupDate(stampText)
        let state = output("/usr/bin/tmutil", ["status"]) ?? ""
        let activity =
            state.contains("Running = 1")
            ? "Идёт резервное копирование."
            : state.contains("Running = 0") ? "Сейчас копирование не выполняется." : "Текущий статус недоступен."
        let snapshots = (output("/usr/bin/tmutil", ["listlocalsnapshotdates", "/"]) ?? "").components(
            separatedBy: .newlines
        ).compactMap(backupDate)
        let local = snapshots.max().map { "\nЛокальный снимок этого Mac • " + stamp($0, "dd.MM.yyyy HH:mm") } ?? ""
        let config = output("/usr/bin/tmutil", ["destinationinfo", "-X"])
        let destination =
            (config?.contains("<key>DestinationID</key>") == true || config?.contains("<key>ID</key>") == true)
            ? "Назначение настроено. " : ""
        var drives = [drive(URL(fileURLWithPath: "/"), name: "Загрузочный диск")]
        for d in ExternalDisk.list().prefix(6) { drives.append(drive(d.url, name: d.name)) }
        let report =
            backup.map { "Последняя доступная копия • " + stamp($0, "dd.MM.yyyy HH:mm") }
            ?? "Дата копии недоступна. Проверьте её в настройках Time Machine."
        return (drives, destination + activity + "\n" + report + local)
    }
}
struct DeviceUse: Equatable {
    let camera: Bool?
    let mic: Bool?
    static func cameraState() -> Bool? {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var addr = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal), mElement: 0)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size >= 4 else { return nil }
        var list = Array(repeating: CMIOObjectID(0), count: Int(size) / 4)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &addr, 0, nil, size, &used, &list) == noErr else { return nil }
        addr.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
        var ready = false
        for id in list {
            var value: UInt32 = 0
            if CMIOObjectGetPropertyData(id, &addr, 0, nil, 4, &used, &value) == noErr {
                ready = true
                if value > 0 { return true }
            }
        }
        return ready ? false : nil
    }
    static func microphone() -> Bool? {
        let inputs = Routes4.devices().filter { Routes4.streams($0, input: true) }
        var ready = false
        for id in inputs {
            var value: UInt32 = 0
            if SoundRoute.property(id, kAudioDevicePropertyDeviceIsRunningSomewhere, &value) {
                ready = true
                if value > 0 { return true }
            }
        }
        return ready ? false : nil
    }
}
@MainActor final class Inspection: ObservableObject {
    @Published var backup = ""
    @Published var health = [Health4]()
    @Published var checking = false
    @Published var traffic = [AppTraffic]()
    @Published var flowInfo = ""
    @Published var measuring = false
    @Published var reading: DeviceUse?
    @Published var watching = false
    @Published var events = [String]()
    var timer: Task<Void, Never>?
    private var generation = UUID()
    func drives() {
        guard !testing, !checking else { return }
        checking = true; let id = generation
        Task {
            let result = await Task.detached(priority: .utility) { Health4.check() }.value
            guard id == generation else { return }
            health = result.0; backup = result.1; checking = false
        }
    }
    func flows() async {
        guard !testing, !measuring else { return }
        let id = generation
        measuring = true
        let result = await Task.detached(priority: .utility) { AppTraffic.measure() }.value
        guard id == generation else { return }
        traffic = result ?? []
        measuring = false
        flowInfo =
            result == nil
            ? "macOS не предоставила сведения по процессам."
            : stamp(Date(), "HH:mm:ss")
                + (traffic.isEmpty ? " • нет трафика" : " • активных процессов \(traffic.count)")
    }
    func observe(_ on: Bool) {
        timer?.cancel(); watching = on && !testing; reading = nil
        guard watching else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                let stat = await Task.detached(priority: .utility) {
                    DeviceUse(camera: DeviceUse.cameraState(), mic: DeviceUse.microphone())
                }.value
                if Task.isCancelled { return }
                if let self, self.reading != stat {
                    self.reading = stat
                    self.events.insert(
                        stamp(Date(), "HH:mm:ss") + "   •   Камера " + self.label(stat.camera) + "   •   Аудиовход "
                            + self.label(stat.mic), at: 0)
                    self.events = Array(self.events.prefix(30))
                }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }
    func label(_ value: Bool?) -> String { value.map { $0 ? "активно" : "свободно" } ?? "нет данных" }
    func stop() {
        generation = UUID(); checking = false; measuring = false; observe(false); events = []; traffic = [];
        flowInfo = ""; backup = ""; health = []
    }
}

struct DriveView: View {
    @ObservedObject var i: Inspection
    var body: some View {
        Paper("Резервная копия Time Machine", "clock.arrow.circlepath") {
            HStack {
                Act("Проверить копию и диски", "arrow.clockwise", true) { i.drives() }.disabled(i.checking)
                if i.checking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Настройки Time Machine") { openSettings("com.apple.Time-Machine-Settings.extension") }
            }
            if !i.backup.isEmpty { Text(i.backup).font(.headline) }
            Hint(
                "Дата внешней копии может быть недоступна из-за ограничений macOS. Локальные снимки хранятся на этом же Mac. Восстановление файлов не проверяется."
            )
        }
        Paper("Состояние накопителей", "internaldrive") {
            if i.health.isEmpty { Text("Загрузочный диск и до шести подключённых томов").font(.headline) }
            ForEach(i.health.indices, id: \.self) { idx in
                let item = i.health[idx]
                RowInfo(item.name, item.info, item.state, "externaldrive")
            }
            Hint(
                "Показаны данные, которые macOS вернула через diskutil. Часть переходников USB не передаёт S.M.A.R.T. Общая оценка не гарантирует сохранность данных."
            )
            Button("Открыть Дисковую утилиту") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Disk Utility.app"))
            }
        }
    }
}
struct FlowView: View {
    @ObservedObject var i: Inspection
    @State private var continuous = false
    var body: some View {
        Paper("Сетевая активность программ", "arrow.up.arrow.down") {
            HStack {
                Act("Замер за секунду", "play", true) { Task { await i.flows() } }.disabled(i.measuring || continuous)
                Toggle("Повторять на этой странице", isOn: $continuous)
                if i.measuring { ProgressView().controlSize(.small) }
                Spacer()
                if !i.traffic.isEmpty {
                    Button("Очистить") {
                        i.traffic = []; i.flowInfo = ""
                    }
                }
            }
            Hint(
                "Суммарные байты по процессам за интервал nettop. Включает локальные соединения. Адреса и содержимое соединений не запрашиваются. В журнал данные не записываются."
            )
            if !i.flowInfo.isEmpty { Text(i.flowInfo).font(.callout) }
            if !i.traffic.isEmpty {
                HStack {
                    Text("Процесс"); Spacer(); Text("Получено").frame(width: 110); Text("Отправлено").frame(width: 110)
                }.font(.callout).foregroundStyle(.secondary)
                ForEach(i.traffic.prefix(40)) { flow in
                    HStack {
                        Text(flow.name).fontWeight(.medium).lineLimit(1)
                        Spacer(); Text(bytes(flow.received)).frame(width: 110); Text(bytes(flow.sent)).frame(width: 110)
                    }.monospacedDigit()
                    ProgressView(value: Double(flow.total), total: Double(i.traffic.first?.total ?? 1))
                        .progressViewStyle(.linear)
                }
            }
        }.task(id: continuous) {
            while continuous && !Task.isCancelled {
                await i.flows()
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }.onDisappear { continuous = false }
    }
}
struct AccessView: View {
    @ObservedObject var h: Hub
    @ObservedObject var i: Inspection
    func access(_ key: String, _ name: String, _ value: String) -> some View {
        HStack {
            Text(name).fontWeight(.medium); Spacer(); Text(value).foregroundStyle(.secondary)
            Button("Проверить в macOS") { openSettings("com.apple.preference.security?Privacy_" + key) }
        }
    }
    func state(_ medium: AVMediaType) -> String {
        switch AVCaptureDevice.authorizationStatus(for: medium) {
        case .authorized: return "Разрешено"
        case .denied: return "Запрещено"
        case .restricted: return "Ограничено"
        default: return "Нет запроса"
        }
    }
    var body: some View {
        let _ = h.permissionTick
        Paper("Камера и аудиовход", "video") {
            Toggle("Наблюдать до выхода из MacSense", isOn: Binding(get: { i.watching }, set: { i.observe($0) }))
                .disabled(testing)
            if let current = i.reading {
                HStack {
                    RowInfo("Камера", i.label(current.camera), "", "video")
                    RowInfo("Аудиовход", i.label(current.mic), "", "mic")
                }
            }
            Hint(
                "Опрашиваем устройства раз в четыре секунды без записи звука или изображения. У комбинированного устройства воспроизведение тоже может дать сигнал активности. Программу, использующую устройство, проверяйте в Пункте управления macOS."
            )
            if !i.events.isEmpty {
                DisclosureGroup("Изменения за сеанс • \(i.events.count)") {
                    ForEach(Array(i.events.enumerated()), id: \.offset) { entry in
                        Text(entry.element).font(.callout).monospacedDigit()
                    }
                    Button("Очистить отметки") { i.events = [] }
                }
            }
        }
        Paper("Разрешения приложений", "lock.shield") {
            Hint(
                "Показан статус MacSense. Списки разрешений всех приложений и их изменение доступны в настройках macOS."
            )
            access("Camera", "Камера", state(.video))
            access("Microphone", "Микрофон", state(.audio))
            access("Accessibility", "Универсальный доступ", AXIsProcessTrusted() ? "Разрешено" : "Нет доступа")
            access(
                "ScreenCapture", "Экран и системный звук",
                testing ? dash : CGPreflightScreenCaptureAccess() ? "Разрешено" : "Нет доступа")
            access("FilesAndFolders", "Файлы и папки", "По отдельным папкам")
        }
    }
}
