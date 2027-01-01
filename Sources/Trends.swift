import AppKit
import CoreGraphics
import Foundation
import IOKit

struct GPUReading {
    static func utilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator)
                == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var readings = [Double]()
        while true {
            let item = IOIteratorNext(iterator)
            guard item != 0 else { break }
            defer { IOObjectRelease(item) }
            guard
                let stats = IORegistryEntryCreateCFProperty(
                    item, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                    as? [String: Any],
                let number = (stats["Device Utilization %"] as? NSNumber)?.doubleValue, (0...100).contains(number)
            else { continue }
            readings.append(number)
        }
        return readings.max()
    }
}
struct SpeedPoint: Codable, Identifiable {
    var date = Date()
    var reading: SpeedReading
    var id: Date { date }
}
struct UsageTotals: Codable {
    var seconds: Double = 0
    var energy: Double = 0
    var download: Double = 0
    var upload: Double = 0
    var traffic: Double { download + upload }
    mutating func add(_ value: Self) {
        seconds += value.seconds; energy += value.energy; download += value.download; upload += value.upload
    }
}
struct UsagePeriod: Codable {
    var date: Date
    var onBattery = 0.0
    var values = [String: UsageTotals]()
}
struct LifePoint: Codable, Identifiable {
    var date: Date
    var health: Int
    var cycles: Int?
    var id: Date { date }
}
struct TrackBook: Codable {
    var speeds = [SpeedPoint]()
    var health = [LifePoint]()
    var periods = [UsagePeriod]()
    var timeEnabled = false
    var trafficEnabled = false
    mutating func trim(_ date: Date) {
        periods.removeAll { $0.date < date.addingTimeInterval(-32 * day) || $0.date > date }
        health = Array(health.suffix(366))
        speeds = Array(speeds.suffix(150))
    }
    mutating func recordHealth(_ raw: String?, cycles: Int?, at date: Date) {
        guard let raw, let value = Int(raw.filter(\.isNumber)), (1...100).contains(value) else { return }
        if let prev = health.last, Calendar.current.isDate(date, inSameDayAs: prev.date) { health.removeLast() }
        health.append(LifePoint(date: date, health: value, cycles: cycles))
        health = Array(health.suffix(366))
    }
    mutating func append(_ batch: [String: UsageTotals], battery: Double, at date: Date) {
        guard !batch.isEmpty || battery > 0 else { return }
        let hour = Calendar.current.dateInterval(of: .hour, for: date)?.start ?? date
        if periods.last?.date != hour { trim(date); periods.append(UsagePeriod(date: hour)) }
        let index = periods.count - 1
        periods[index].onBattery += battery
        for (name, row) in batch { periods[index].values[name, default: UsageTotals()].add(row) }
    }
    func summary(since: Date) -> UsagePeriod {
        var result = UsagePeriod(date: since)
        for bin in periods where bin.date >= since {
            result.onBattery += bin.onBattery
            for (key, value) in bin.values { result.values[key, default: UsageTotals()].add(value) }
        }
        return result
    }
}
struct TrafficMark {
    let name: String
    let token: UInt64
    let value: FlowSample
    static func snapshot(_ text: String, _ tasks: [TaskStat]) -> [Int: TrafficMark] {
        let data = FlowSample.parse(text, minimumFrames: 1)
        var marks = [Int: TrafficMark]()
        for task in tasks {
            guard let flow = data[task.id], task.token != 0 else { continue }
            marks[task.id] = Self(
                name: task.ownerURL?.deletingPathExtension().lastPathComponent ?? task.name, token: task.token,
                value: flow)
        }
        return marks
    }
    static func measure(_ tasks: [TaskStat]) -> [Int: TrafficMark] {
        guard let data = runCommand("/usr/bin/nettop", ["-P", "-L", "1", "-x", "-J", "bytes_in,bytes_out"], timeout: 5)
        else { return [:] }
        return snapshot(String(decoding: data, as: UTF8.self), tasks)
    }
    static func differences(_ old: [Int: Self], _ new: [Int: Self]) -> [String: UsageTotals] {
        var result = [String: UsageTotals]()
        for (pid, mark) in new {
            guard let before = old[pid], before.token == mark.token, before.name == mark.name else { continue }
            let down = mark.value.received - before.value.received, up = mark.value.sent - before.value.sent
            guard down >= 0, up >= 0, down + up > 0 else { continue }
            result[mark.name, default: UsageTotals()].add(UsageTotals(download: down, upload: up))
        }
        return result
    }
}
@MainActor final class UsageTracker: ObservableObject {
    @Published var book = TrackBook()
    private var time: Date?
    private var priorName: String?
    private var network: [Int: TrafficMark] = [:]
    private var netTime: Date?
    private var healthTime: Date?
    var healthDue: Bool { Date().timeIntervalSince(healthTime ?? .distantPast) > 4 * 3600 }
    func updateHealth(_ raw: String?, cycles: Int?, collect: Bool) {
        healthTime = Date()
        if collect { book.recordHealth(raw, cycles: cycles, at: Date()) }
    }
    func pause() { time = nil; priorName = nil; network = [:]; netTime = nil }
    func reset() { pause(); book = TrackBook(); healthTime = nil }
    func due(_ date: Date) -> Bool { book.trafficEnabled && date.timeIntervalSince(netTime ?? .distantPast) >= 28 }
    static func focused() -> String? {
        let source = CGEventSourceStateID.combinedSessionState
        let idle =
            [CGEventType.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown, .leftMouseDragged].map {
                CGEventSource.secondsSinceLastEventType(source, eventType: $0)
            }.min() ?? 999
        guard idle < 120, let app = NSWorkspace.shared.frontmostApplication, app.activationPolicy == .regular else {
            return nil
        }
        return app.localizedName
    }
    func collect(_ date: Date, battery: Bool, meter: AppPowerMeter, marks: [Int: TrafficMark]?) {
        let gap = date.timeIntervalSince(time ?? date)
        var delta = [String: UsageTotals]()
        let valid = gap > 0 && gap < 100
        let active = book.timeEnabled ? Self.focused() : nil
        if valid, let earlier = priorName, active == earlier { delta[earlier, default: UsageTotals()].seconds += gap }
        time = date; priorName = active
        let batteryRead = valid && battery && meter.measuredAt == date
        if batteryRead {
            for entry in meter.instant { delta[entry.name, default: UsageTotals()].energy += entry.mWh }
        }
        if let marks, book.trafficEnabled {
            if let netTime, date.timeIntervalSince(netTime) < 105 {
                for (key, row) in TrafficMark.differences(network, marks) {
                    delta[key, default: UsageTotals()].add(row)
                }
            }
            network = marks; netTime = date
        }
        book.append(delta, battery: batteryRead ? meter.span : 0, at: date)
    }
}
struct PingPoint: Identifiable, Sendable {
    var date = Date()
    var delay: Double?
    var id: Date { date }
    static func parse(_ output: String) -> Self? {
        if let range = output.range(of: "time=") ?? output.range(of: "time<"),
            let value = Double(output[range.upperBound...].prefix(while: { $0.isNumber || $0 == "." })), value.isFinite,
            value >= 0
        {
            return Self(delay: value)
        }
        if output.contains("0 packets received") || output.contains("Request timeout") { return Self(delay: nil) }
        return nil
    }
    static func read(_ target: String) -> Self? {
        guard target == "1.1.1.1" || target == "8.8.8.8" else { return nil }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/sbin/ping")
        process.arguments = ["-n", "-c", "1", "-W", "1800", "-t", "3", target]
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        process.environment = ["LC_ALL": "C"]
        do { try process.run() } catch { return nil }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(String(decoding: bytes, as: UTF8.self))
    }
    static func unstable(_ rows: [Self]) -> Bool {
        let part = Array(rows.suffix(12))
        return part.count >= 6
            && (part.filter { $0.delay == nil }.count >= 3 || part.filter { ($0.delay ?? 0) > 200 }.count >= 4)
    }
}
@MainActor final class PingMonitor: ObservableObject {
    @Published var destination = "1.1.1.1"
    @Published var points = [PingPoint]()
    @Published var running = false
    @Published var alert = false
    @Published var error = ""
    private var job: Task<Void, Never>?
    private var notified = Date.distantPast
    func start(_ h: Hub) {
        guard !running, !testing else { return }
        points = []; running = true; error = ""
        let target = destination
        job = Task { [weak h] in
            var failures = 0
            while !Task.isCancelled {
                let p: PingPoint?
                if h?.netOK == false {
                    p = PingPoint(delay: nil)
                } else {
                    p = await Task.detached(priority: .utility) { PingPoint.read(target) }.value
                }
                guard !Task.isCancelled else { return }
                if let p {
                    failures = 0
                    if let last = points.last, p.date.timeIntervalSince(last.date) > 45 { points = [] }
                    points = Array((points + [p]).suffix(120))
                    if alert, PingPoint.unstable(points), p.date.timeIntervalSince(notified) > 600 {
                        notified = p.date
                        h?.toast("Повторные потери пакетов или высокая задержка. Проверьте раздел «Интернет».")
                        h?.notify(
                            "Нестабильное соединение",
                            "Несколько контрольных пакетов задержались или остались без ответа.")
                    }
                } else {
                    failures += 1;
                    if failures >= 3 {
                        error = "Системная проверка недоступна. Попробуйте другую точку."; stop(); return
                    }
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
    func stop() { job?.cancel(); job = nil; running = false }
}
