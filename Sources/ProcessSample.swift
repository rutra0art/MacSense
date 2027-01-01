import AppKit
import Darwin

struct ProcessList: Codable, Identifiable {
    var id = UUID()
    var name: String
    var members = Set<String>()
}
enum ProcessOrder: String, CaseIterable, Identifiable {
    case cpu = "CPU", memory = "Память", time = "Запуск", name = "Имя", pid = "PID"
    var id: Self { self }
    func ordered(_ rows: [TaskStat], descending: Bool) -> [TaskStat] {
        rows.sorted { a, b in
            if self == .time, (a.started == nil) != (b.started == nil) { return a.started != nil }
            let x = descending ? b : a, y = descending ? a : b
            switch self {
            case .cpu: if x.cpu != y.cpu { return x.cpu < y.cpu }
            case .memory: if x.memory != y.memory { return x.memory < y.memory }
            case .time: if x.started != y.started { return (x.started ?? .distantPast) < (y.started ?? .distantPast) }
            case .name:
                let comparison = x.name.localizedStandardCompare(y.name);
                if comparison != .orderedSame { return comparison == .orderedAscending }
            case .pid: return x.id < y.id
            }
            return a.id < b.id
        }
    }
}
enum ProcessSample {
    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    static func decode(_ line: Substring) -> TaskStat? {
        let t = line.split(maxSplits: 10, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard t.count == 11, let pid = Int(t[0]), let ppid = Int(t[1]), let cpu = Double(t[3]), cpu.isFinite,
            let kb = Int64(t[4]), kb >= 0, kb < Int64.max / 1024
        else { return nil }
        var start: Date?
        let time = t[8].split(separator: ":").compactMap { Int($0) }
        if time.count == 3, let m = months.firstIndex(of: String(t[6])), let d = Int(t[7]), let y = Int(t[9]) {
            start = Calendar(identifier: .gregorian).date(
                from: DateComponents(year: y, month: m + 1, day: d, hour: time[0], minute: time[1], second: time[2]))
        }
        let path = t[10].trimmingCharacters(in: .whitespaces)
        var app: URL?
        if path.first == "/", let r = path.range(of: ".app/") {
            app = URL(fileURLWithPath: String(path[..<r.upperBound]), isDirectory: true)
        }
        let name = String(path.split(separator: "/").last ?? "—")
        return TaskStat(
            id: pid, name: name, cpu: cpu, memory: kb * 1024, parent: ppid, started: start, state: String(t[2]),
            ownerURL: app)
    }
    static func read() -> [TaskStat] {
        let raw = output("/bin/ps", ["-Aww", "-o", "pid=,ppid=,state=,%cpu=,rss=,lstart=,comm="]) ?? ""
        var list = [TaskStat]()
        for line in raw.split(separator: "\n") {
            guard var task = decode(line), let pid = pid_t(exactly: task.id) else { continue }
            var data = rusage_info_v6()
            let code = withUnsafeMutablePointer(to: &data) { p in
                p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            if code == 0 { task.energy = data.ri_energy_nj; task.token = data.ri_proc_start_abstime }
            list.append(task)
        }
        return ProcessOrder.cpu.ordered(list, descending: true)
    }
}
struct AppPower: Identifiable {
    let url: URL
    var id: String { url.path }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var nanojoules: Double
    var mWh: Double { nanojoules / 3_600_000_000 }
    func mW(_ span: Double) -> Double { nanojoules / max(0.1, span) / 1_000_000 }
}
struct PowerInterval {
    let date: Date
    let seconds: TimeInterval
    let byApp: [URL: Double]
    static func changes(_ old: [TaskStat], _ now: [TaskStat]) -> [URL: Double] {
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let current = Dictionary(now.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var total = [URL: Double]()
        for p in now {
            guard let prior = before[p.id], prior.name == p.name, prior.token == p.token, prior.started == p.started,
                let start = prior.energy, let end = p.energy, end > start
            else { continue }
            var resolved = p.ownerURL
            var ancestor = p.parent
            for _ in 0..<8 {
                guard resolved == nil, ancestor > 1, let row = current[ancestor], row.id != p.id else { break }
                resolved = row.ownerURL; ancestor = row.parent
            }
            if let url = resolved { total[url, default: 0] += Double(end - start) }
        }
        return total
    }
    static func ranking(_ data: [URL: Double]) -> [AppPower] {
        data.filter { $0.value > 0 }.map { AppPower(url: $0.key, nanojoules: $0.value) }.sorted {
            $0.nanojoules == $1.nanojoules ? $0.id < $1.id : $0.nanojoules > $1.nanojoules
        }
    }
}
@MainActor final class AppPowerMeter: ObservableObject {
    struct Bin { let date: Date; var seconds: Double = 0; var values = [URL: Double]() }
    private var bins = [Bin]()
    private var totals = [URL: Double]()
    private var previous = [TaskStat]()
    private var last: Date?
    private var wasBattery = false
    @Published var instant = [AppPower]()
    @Published var daily = [AppPower]()
    @Published var span: Double = 0
    @Published var duration: Double = 0
    @Published var measuredAt: Date?
    func clearInterval() { previous = []; last = nil; instant = []; span = 0; measuredAt = nil }
    func clear() {
        previous = []; last = nil; bins = []; totals = [:]; daily = []; instant = []; duration = 0; span = 0;
        measuredAt = nil
    }
    func add(_ rows: [TaskStat], date: Date, battery: Bool, history: Bool) {
        defer { previous = rows; last = date; wasBattery = battery }
        if !history || date < (last ?? date) { bins = []; totals = [:]; daily = []; duration = 0 }
        let expired = bins.prefix { date.timeIntervalSince($0.date) >= day }
        if !expired.isEmpty {
            for bin in expired {
                for (url, n) in bin.values {
                    let rest = (totals[url] ?? 0) - n
                    totals[url] = rest > 0 ? rest : nil
                }
                duration = max(0, duration - bin.seconds)
            }
            bins.removeFirst(expired.count)
            daily = PowerInterval.ranking(totals)
        }
        let elapsed = date.timeIntervalSince(last ?? date)
        guard elapsed >= 0.25, elapsed < 100, wasBattery == battery else {
            instant = []; span = 0; measuredAt = nil; return
        }
        let values = PowerInterval.changes(previous, rows)
        instant = PowerInterval.ranking(values); span = elapsed; measuredAt = date
        guard battery, history else { return }
        if bins.last.map({ date.timeIntervalSince($0.date) >= 60 }) ?? true { bins.append(Bin(date: date)) }
        let index = bins.count - 1
        bins[index].seconds += elapsed
        duration += elapsed
        for (u, v) in values { bins[index].values[u, default: 0] += v; totals[u, default: 0] += v }
        daily = PowerInterval.ranking(totals)
    }
}
