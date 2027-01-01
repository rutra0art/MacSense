import AVFoundation
import AppKit
import ApplicationServices
import CoreAudio
import Darwin
import Foundation
import IOKit
import Network

let gb = 1_000_000_000.0
let gib = 1_073_741_824.0
let day: TimeInterval = 86400
let dash = "—"
let testing = ProcessInfo.processInfo.arguments.contains("--self-test")
func num(_ n: Double, _ precision: Int = 1) -> String {
    String(format: "%.\(precision)f", n).replacingOccurrences(of: ".", with: ",")
}
func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
func stamp(_ d: Date, _ format: String = "dd.MM · HH:mm") -> String {
    let key = "MacSense.stamp." + format
    let cache = Thread.current.threadDictionary
    if let known = cache[key] as? DateFormatter { return known.string(from: d) }
    let f = DateFormatter()
    f.locale = Locale(identifier: "ru_RU")
    f.timeZone = .autoupdatingCurrent
    f.dateFormat = format
    cache[key] = f
    return f.string(from: d)
}
func runCommand(_ path: String, _ args: [String], timeout: Double = 12) -> Data? {
    let p = Process()
    let out = Pipe()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    var e = ProcessInfo.processInfo.environment
    // Keep English month names and decimal points, but let ps emit UTF-8 paths unescaped.
    e["LC_ALL"] = (path == "/bin/ps" || path == "/usr/bin/sfltool") ? "en_US.UTF-8" : "C"
    p.environment = e
    do { try p.run() } catch { return nil }
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    killer.cancel()
    return p.terminationStatus == 0 ? data : nil
}
func output(_ path: String, _ args: [String]) -> String? {
    guard let d = runCommand(path, args) else { return nil }
    return String(decoding: d, as: UTF8.self)
}
func profile(_ name: String) -> [[String: Any]]? {
    guard let d = runCommand("/usr/sbin/system_profiler", ["-json", name], timeout: 20),
        let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    else { return nil }
    return obj[name] as? [[String: Any]]
}
func sysName(_ key: String) -> String {
    var count = 0
    sysctlbyname(key, nil, &count, nil, 0)
    guard count > 0 else { return "Mac" }
    var buf = [CChar](repeating: 0, count: count)
    guard sysctlbyname(key, &buf, &count, nil, 0) == 0 else { return "Mac" }
    return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}
func services(_ kind: String) -> [[String: Any]]? {
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kind), &it) == KERN_SUCCESS else {
        return nil
    }
    defer { IOObjectRelease(it) }
    var arr = [[String: Any]]()
    while true {
        let s = IOIteratorNext(it)
        if s == 0 { break }
        defer { IOObjectRelease(s) }
        var u: Unmanaged<CFMutableDictionary>?
        if IORegistryEntryCreateCFProperties(s, &u, kCFAllocatorDefault, 0) == KERN_SUCCESS,
            let d = u?.takeRetainedValue() as? [String: Any]
        {
            arr.append(d)
        }
    }
    return arr
}
struct Peripheral: Identifiable, Equatable {
    var id: String
    var name: String
    var detail: String
    var icon: String
}
func usbDevices() -> [Peripheral]? {
    guard let rows = services("IOUSBHostDevice") else { return nil }
    let speeds = [
        0: "Low Speed", 1: "Full Speed", 2: "High Speed", 3: "SuperSpeed · 5 Гбит/с", 4: "SuperSpeed Plus · 10 Гбит/с",
        5: "SuperSpeed Plus ×2 · 20 Гбит/с",
    ]
    return rows.enumerated().map { n, b in
        let nm = b["USB Product Name"] as? String ?? b["kUSBProductString"] as? String ?? "USB-устройство"
        let loc = (b["locationID"] as? NSNumber)?.stringValue ?? "\(n)"
        let speed = speeds[b["Device Speed"] as? Int ?? -1] ?? "USB"
        let maker = b["USB Vendor Name"] as? String ?? ""
        return Peripheral(
            id: "\(nm):\(loc):\(n)", name: nm, detail: maker.isEmpty ? speed : "\(maker) · \(speed)",
            icon: "cable.connector")
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}
func missingDevices(_ before: [String], _ after: [String]) -> [String] {
    var rest = after
    return before.filter { name in
        if let i = rest.firstIndex(of: name) {
            rest.remove(at: i)
            return false
        }
        return true
    }
}
func usbChanges(_ before: [Peripheral], _ after: [Peripheral]) -> [String] {
    var rest = after
    var changes = [String]()
    for row in before {
        if let n = rest.firstIndex(where: { $0.name == row.name && $0.detail == row.detail }) {
            rest.remove(at: n)
        } else if let n = rest.firstIndex(where: { $0.name == row.name }) {
            let next = rest.remove(at: n)
            changes.append(row.name + " · " + row.detail + " → " + next.detail)
        } else {
            changes.append("Нет в списке · " + row.name)
        }
    }
    return changes + rest.map { "Появилось · " + $0.name }
}
func bluetooth() -> [Peripheral]? {
    guard let first = profile("SPBluetoothDataType")?.first else { return nil }
    let entries = first["device_connected"] as? [[String: Any]] ?? []
    return entries.flatMap { entry in
        entry.map { pair in
            let d = pair.value as? [String: Any] ?? [:]
            let levels = d.filter { $0.key.contains("batteryLevel") }.compactMap { $0.value as? String }.sorted()
            return Peripheral(
                id: UUID().uuidString, name: pair.key,
                detail: levels.isEmpty ? "Bluetooth" : "Заряд · " + levels.joined(separator: " / "),
                icon: "antenna.radiowaves.left.and.right")
        }
    }
}
struct Battery {
    var percent: Int
    var cycles: Int?
    var ac: Bool
    var charging: Bool
    var watts: Double?
    var adapter: Int?
    var remaining: Int?
    var state: String { charging ? "Идёт зарядка" : ac ? "Питание от сети" : "От батареи" }
    static func read() -> Battery? {
        guard let b = services("AppleSmartBattery")?.first, let p = b["CurrentCapacity"] as? Int else { return nil }
        let current = (b["InstantAmperage"] ?? b["Amperage"]) as? NSNumber
        let volt = b["Voltage"] as? NSNumber
        var power: Double?
        if let m = current?.int32Value, let v = volt?.doubleValue, abs(Double(m)) < 60000, v > 0 {
            power = Double(m) * v / 1_000_000
        }
        let mins = b["TimeRemaining"] as? Int ?? 0
        return Battery(
            percent: p, cycles: b["CycleCount"] as? Int, ac: b["ExternalConnected"] as? Bool ?? false,
            charging: b["IsCharging"] as? Bool ?? false, watts: power,
            adapter: (b["AdapterDetails"] as? [String: Any])?["Watts"] as? Int,
            remaining: (1..<1440).contains(mins) ? mins : nil)
    }
    static func capacity() -> String? {
        let d = profile("SPPowerDataType")?.first?["sppower_battery_health_info"] as? [String: Any]
        return d?["sppower_battery_health_maximum_capacity"] as? String
    }
}
struct TaskStat: Identifiable {
    var id: Int
    var name: String
    var cpu: Double
    var memory: Int64
    var parent = 0
    var started: Date?
    var state = ""
    var ownerURL: URL?
    var energy: UInt64?
    var token: UInt64 = 0
    static func read() -> [Self] { ProcessSample.read() }
}
struct Ticks {
    var busy: UInt64
    var idle: UInt64
    static func read() -> Ticks? {
        var t = host_cpu_load_info()
        var n = mach_msg_type_number_t(MemoryLayout.size(ofValue: t) / MemoryLayout<integer_t>.size)
        let rc = withUnsafeMutablePointer(to: &t) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &n)
            }
        }
        guard rc == KERN_SUCCESS else { return nil }
        let a = t.cpu_ticks
        return Ticks(busy: UInt64(a.0) + UInt64(a.1) + UInt64(a.3), idle: UInt64(a.2))
    }
    func load(_ prev: Ticks?) -> Double? {
        guard let prev, busy >= prev.busy, idle >= prev.idle else { return nil }
        let b = busy - prev.busy
        let total = b + idle - prev.idle
        return total > 0 ? Double(b) * 100 / Double(total) : nil
    }
}
func memInUse() -> Double? {
    var info = vm_statistics64()
    var n = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
    let rc = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n)
        }
    }
    guard rc == KERN_SUCCESS else { return nil }
    let pages =
        Double(info.internal_page_count) + Double(info.wire_count) + Double(info.compressor_page_count)
        - Double(info.purgeable_count)
    return max(0, pages * Double(getpagesize()) / gib)
}
func diskStats() -> (Double, Double)? {
    let path = FileManager.default.homeDirectoryForCurrentUser.path
    guard let m = try? FileManager.default.attributesOfFileSystem(forPath: path),
        let free = m[.systemFreeSize] as? NSNumber, let total = m[.systemSize] as? NSNumber, total.doubleValue > 0
    else { return nil }
    return (free.doubleValue / gb, total.doubleValue / gb)
}
func drives() -> [Peripheral] {
    let keys: [URLResourceKey] = [
        .volumeIsInternalKey, .volumeIsLocalKey, .volumeNameKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey,
    ]
    let urls =
        FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
    return urls.compactMap { u in
        guard let r = try? u.resourceValues(forKeys: Set(keys)), r.volumeIsInternal == false, r.volumeIsLocal == true
        else { return nil }
        return Peripheral(
            id: u.path, name: r.volumeName ?? u.lastPathComponent,
            detail: r.volumeAvailableCapacity.map { "Свободно " + bytes(Int64($0)) } ?? "Подключён",
            icon: "externaldrive")
    }
}
struct Live {
    var temperatures = Thermals()
    var gpu: Double?
    var cpu: Double?
    var mem: Double?
    var thermal = ProcessInfo.processInfo.thermalState.rawValue
    var disk: (Double, Double)?
    var battery: Battery?
    var tasks: [TaskStat] = []
    var usb: [Peripheral]?
    var external: [Peripheral] = []
    var sampled: Date?
    var thermalText: String {
        ["Норма", "Умеренная", "Высокая", "Критическая"].indices.contains(thermal)
            ? ["Норма", "Умеренная", "Высокая", "Критическая"][thermal] : dash
    }
    static func grab(_ prev: Ticks?, _ deep: Bool, previous: Live, processes: Bool = false, accessories: Bool = true)
        -> (Live, Ticks?)
    {
        var start = prev
        if start == nil {
            start = Ticks.read()
            Thread.sleep(forTimeInterval: 0.35)
        }
        var v = previous
        var tick = Ticks.read()
        if tick?.load(start) == nil {
            start = tick ?? start
            Thread.sleep(forTimeInterval: 0.55)
            tick = Ticks.read()
        }
        v.cpu = tick?.load(start)
        v.mem = memInUse()
        v.thermal = ProcessInfo.processInfo.thermalState.rawValue
        v.disk = diskStats()
        v.battery = Battery.read()
        v.temperatures = Thermals.read()
        v.gpu = GPUReading.utilization()
        if accessories || deep { v.usb = usbDevices() }
        if deep || processes { v.tasks = TaskStat.read() }
        if deep { v.external = drives() }
        v.sampled = Date()
        return (v, tick)
    }
}
struct SleepEvent: Identifiable {
    var id = UUID()
    var date: Date
    var kind: String
    var cause: String
    var charge: Int?
    var title: String { kind == "Sleep" ? "Сон" : kind == "DarkWake" ? "Фоновый выход" : "Пробуждение" }
    var reason: String {
        let s = cause.lowercased()
        if s.contains("lid") { return "Крышка ноутбука" }
        if s.contains("sleepservice") || s.contains("sleep service") { return "Фоновое обслуживание" }
        if s.contains("maintenance") { return "Обслуживание системы" }
        if s.contains("hid activity") { return "Устройство ввода" }
        if s.contains("idle sleep") { return "Бездействие" }
        if s.contains("software sleep") { return "Команда сна" }
        if s.contains("rtc") { return "Системный таймер" }
        if s.contains("network") { return "Сетевая активность" }
        if s.contains("usb") { return "Событие USB" }
        return cause.isEmpty ? "Причина не указана" : String(cause.prefix(58))
    }
    static func parse(_ raw: String, since: Date) -> [Self] {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var result = [Self]()
        for l in raw.split(separator: "\n").reversed() {
            if l.utf8.count < 32 { continue }
            let tail = l.dropFirst(26).drop(while: { $0.isWhitespace })
            if !tail.hasPrefix("Sleep ") && !tail.hasPrefix("DarkWake ") && !tail.hasPrefix("Wake ") { continue }
            let s = String(tail)
            guard s.contains("Entering Sleep state") || s.contains("Wake from") || s.contains("Wake to FullWake") else {
                continue
            }
            guard let d = fmt.date(from: String(l.prefix(25))) else { continue }
            if d < since { break }
            let kind = String(s.prefix(while: { !$0.isWhitespace }))
            let cause =
                s.components(separatedBy: "due to ").dropFirst().first?.components(separatedBy: " Using ").first?
                .components(separatedBy: ":TCP").first?.trimmingCharacters(in: CharacterSet(charactersIn: " '")) ?? ""
            let charge = s.components(separatedBy: "Charge:").dropFirst().first.flatMap {
                Int($0.prefix(while: { $0.isNumber }))
            }
            result.append(Self(date: d, kind: kind, cause: cause, charge: charge))
        }
        return result
    }
    // Only keep sleep and wake transitions. pmset can emit tens of MB of unrelated assertions.
    struct Filter {
        private var partial = [UInt8]()
        private(set) var kept = Data()
        private var tooLong = false
        mutating func append(_ chunk: Data) {
            chunk.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
                guard var start = buf.baseAddress else { return }
                let end = start + buf.count
                while start < end {
                    let newline = memchr(start, 10, end - start)
                    let limit = newline.map { UnsafeRawPointer($0) } ?? end
                    let count = limit - start
                    if partial.count + count > 32768 { tooLong = true }
                    if !tooLong { partial.append(contentsOf: UnsafeRawBufferPointer(start: start, count: count)) }
                    if newline != nil { finishLine() }
                    start = limit + 1
                }
            }
        }
        mutating func finishLine() {
            defer { partial.removeAll(keepingCapacity: true); tooLong = false }
            guard !tooLong, partial.count >= 32 else { return }
            let tail = partial.dropFirst(26).drop { $0 == 32 || $0 == 9 }
            if tail.starts(with: "Wake ".utf8) || tail.starts(with: "Sleep ".utf8)
                || tail.starts(with: "DarkWake ".utf8)
            {
                kept.append(contentsOf: partial); kept.append(10)
            }
        }
    }
    static func recent() -> [Self]? {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g", "log"]
        p.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        var filter = Filter()
        do {
            try p.run()
            let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12, execute: timeout)
            defer { timeout.cancel() }
            while let data = try pipe.fileHandleForReading.read(upToCount: 65536), !data.isEmpty {
                filter.append(data)
            }
            filter.finishLine()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { return nil }
            return parse(String(decoding: filter.kept, as: UTF8.self), since: Date().addingTimeInterval(-2 * day))
        } catch { if p.isRunning { p.terminate() }; return nil }
    }
    static func blockers() -> [String] {
        let s = output("/usr/bin/pmset", ["-g", "assertions"]) ?? ""
        let names = s.components(separatedBy: "\n").compactMap { l -> String? in
            guard l.contains("pid "),
                l.contains("PreventUserIdleSystemSleep") || l.contains("PreventSystemSleep ")
                    || l.contains("PreventUserIdleDisplaySleep"),
                let n = l.components(separatedBy: "(").dropFirst().first?.components(separatedBy: ")").first
            else { return nil }
            return n
        }
        return Array(Set(names)).sorted()
    }
}
struct AutoEntry: Identifiable, Hashable {
    var url: URL
    var name: String
    var type: String
    var condition: String
    var application: URL?
    var id: String { url.path }
    static func read() -> [Self] {
        var list = [Self]()
        for (dir, t) in [
            (NSHomeDirectory() + "/Library/LaunchAgents", "Ваш профиль"), ("/Library/LaunchAgents", "Все пользователи"),
            ("/Library/LaunchDaemons", "Системная служба"),
        ] {
            let urls =
                (try? FileManager.default.contentsOfDirectory(
                    at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            for u in urls where u.pathExtension == "plist" {
                let d = NSDictionary(contentsOf: u) as? [String: Any] ?? [:]
                let mode: String
                if d.isEmpty {
                    mode = "Не удалось прочитать"
                } else if d["Disabled"] as? Bool == true {
                    mode = "Пометка Disabled"
                } else if d["KeepAlive"] as? Bool == true {
                    mode = "Поддерживает работу"
                } else if d["RunAtLoad"] as? Bool == true {
                    mode = "При загрузке"
                } else if d["StartInterval"] != nil || d["StartCalendarInterval"] != nil {
                    mode = "По расписанию"
                } else {
                    mode = "По условию"
                }
                let path = (d["Program"] as? String) ?? (d["ProgramArguments"] as? [String])?.first
                let identifier = (d["AssociatedBundleIdentifiers"] as? [String])?.first ?? (d["Label"] as? String)
                let app =
                    path.flatMap(LaunchApp.container)
                    ?? identifier.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                list.append(
                    Self(
                        url: u, name: d["Label"] as? String ?? u.deletingPathExtension().lastPathComponent, type: t,
                        condition: mode, application: app))
            }
        }
        return list.sorted { $0.name < $1.name }
    }
}
struct Found: Identifiable {
    var url: URL
    var size: Int64
    var date: Date?
    var id: String { url.path }
    static func scan(folder: URL, cutoff: Date, minMB: Int) -> ([Self], Int, Int, Bool) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey, .isDirectoryKey,
        ]
        var skip = 0
        var seen = 0
        var files = [Self]()
        let types: Set<String> = ["dmg", "pkg", "zip", "rar", "7z", "tar", "gz", "xip", "iso"]
        guard
            let it = fm.enumerator(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in
                    skip += 1
                    return true
                })
        else { return ([], 0, 1, false) }
        var truncated = false
        for case let url as URL in it {
            if Task.isCancelled || seen >= 100000 {
                truncated = true
                break
            }
            seen += 1
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else {
                skip += 1
                continue
            }
            if v.isSymbolicLink == true
                || (v.isUbiquitousItem == true && v.ubiquitousItemDownloadingStatus == .notDownloaded)
            {
                if v.isDirectory == true { it.skipDescendants() }
                skip += 1
                continue
            }
            guard v.isRegularFile == true, let sz = v.fileSize else { continue }
            if sz >= minMB * 1_000_000
                || (types.contains(url.pathExtension.lowercased())
                    && (v.contentModificationDate ?? .distantFuture) < cutoff)
            {
                files.append(Self(url: url, size: Int64(sz), date: v.contentModificationDate))
            }
        }
        return (files.sorted { $0.size > $1.size }, seen, skip, truncated)
    }
}
