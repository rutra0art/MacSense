import SwiftUI
import AppKit

struct Moment: Codable, Identifiable {
    var id = UUID()
    let date: Date
    let kind: String
    let points: [Sample]
    var after: [Sample] = []
    var checked: Date?
    static func compact(_ samples: [Sample], at date: Date) -> [Sample] {
        samples.filter { $0.date <= date && date.timeIntervalSince($0.date) <= 180 }.suffix(16).map {
            var value = $0; value.apps = nil; return value
        }
    }
}
struct Pattern4: Identifiable {
    let title: String
    let detail: String
    let icon: String
    var id: String { title }
}
enum PersonalStats {
    static func hours(_ samples: [Sample], level: Int, cpu: Double, now: Date = Date()) -> Double? {
        var duration = 0.0, used = 0
        for (a, b) in zip(samples, samples.dropFirst()) {
            let time = b.date.timeIntervalSince(a.date)
            guard a.date >= now.addingTimeInterval(-7 * day), b.date <= now,
                b.discontinuity != true, a.ac == false, b.ac == false, time > 0, time < 480,
                let load = b.cpu, abs(load - cpu) <= 15, let start = a.battery, let end = b.battery,
                (0...100).contains(start), (0...start).contains(end)
            else { continue }
            duration += time; used += start - end
        }
        guard level > 0, duration >= 1800, used >= 3 else { return nil }
        return Double(level) * duration / (3600 * Double(used))
    }
    static func highlights(_ log: Diary, now: Date = Date()) -> [Pattern4] {
        var result = [Pattern4]()
        let samples = log.samples
        let comp = Comparison(samples, split: now.addingTimeInterval(-7 * day), span: 7 * day)
        if let change = comp.powerChange, abs(change) >= 10, comp.previous.power.lost >= 5, comp.recent.power.lost >= 5
        {
            result.append(
                .init(
                    title: change > 0 ? "Расход вырос на \(num(change,0)) %" : "Расход снизился на \(num(-change,0)) %",
                    detail:
                        "Семь дней к предыдущим семи • \(num(comp.previous.power.rate ?? 0)) → \(num(comp.recent.power.rate ?? 0)) п. п./ч",
                    icon: "battery.50percent"))
        }
        if let last = samples.last, now.timeIntervalSince(last.date) < 600 {
            var histories = [String: [Int64]]()
            for point in samples.dropLast().suffix(2016) where point.date >= now.addingTimeInterval(-7 * day) {
                for app in point.apps ?? [] { histories[app.bundle, default: []].append(app.memory) }
            }
            for app in last.apps ?? [] {
                let prior = histories[app.bundle] ?? []
                if prior.count >= 12, let base = Diary.median(prior.map { Double($0) }), base > 0,
                    Double(app.memory) >= base * 1.6, Double(app.memory) - base >= 134217728
                {
                    result.append(
                        .init(
                            title: "\(app.name) • в \(num(Double(app.memory)/base)) раза больше памяти",
                            detail:
                                "Обычно \(bytes(Int64(base))) по \(prior.count) замерам, последний замер \(bytes(app.memory)).",
                            icon: "memorychip"))
                }
            }
        }
        let notes = log.notes.filter { now.timeIntervalSince($0.date) <= 14 * day }
        var counts = [String: Int]()
        let plugs = notes.filter { $0.icon == "cable.connector" && $0.text.hasPrefix("Подключено · ") }
        for sound in notes where sound.icon == "speaker.wave.2" {
            if let device = plugs.last(where: { $0.date <= sound.date && sound.date.timeIntervalSince($0.date) < 120 })
            {
                counts[device.text.replacingOccurrences(of: "Подключено · ", with: ""), default: 0] += 1
            }
        }
        for (device, count) in counts.sorted(by: { $0.key < $1.key }) where count >= 2 {
            result.append(
                .init(
                    title: "\(device) • менялся выход звука",
                    detail: "\(count) раз за 14 дней в течение двух минут после подключения USB.",
                    icon: "speaker.wave.2"))
        }
        return result
    }
    static func connections(_ date: Date, notes: [Note]) -> [Note] {
        Array(
            notes.filter { n in
                let age = date.timeIntervalSince(n.date)
                return age >= 0
                    && ((n.icon == "app" && age <= day)
                        || (["cable.connector", "speaker.wave.2", "bolt", "sunrise", "thermometer.medium"].contains(
                            n.icon) && age <= 900))
            }.suffix(5))
    }
}
struct CrashDigest: Identifiable {
    let name: String
    let date: Date
    let code: String
    let detail: String
    let file: URL
    let bundle: String?
    var id: String { file.path }
    static func parse(_ raw: String, file: URL, fallback: Date) -> Self? {
        let lines = raw.split(separator: "\n", maxSplits: 1)
        func object(_ s: Substring) -> [String: Any]? {
            try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]
        }
        let meta = lines.first.flatMap(object) ?? [:]
        let payload = lines.count == 2 ? object(lines[1]) : nil
        let content = payload ?? object(raw[...]) ?? meta
        let exc = content["exception"] as? [String: Any]
        let term = content["termination"] as? [String: Any]
        let title = content["procName"] as? String ?? meta["app_name"] as? String ?? meta["name"] as? String
        let flag = exc?["type"] as? String ?? term?["namespace"] as? String
        let signal = exc?["signal"] as? String
        let ext = file.pathExtension.lowercased()
        let hang = ["hang", "spin"].contains(ext)
        func value(_ key: String) -> String? {
            raw.split(separator: "\n").first(where: { $0.hasPrefix(key) }).map {
                String($0.dropFirst(key.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        guard hang || flag != nil || ext == "crash" else { return nil }
        let name = title ?? value("Process:") ?? file.deletingPathExtension().lastPathComponent
        let code = hang ? "HANG" : flag ?? value("Exception Type:") ?? "Завершение"
        let detail: String
        if code.contains("BAD_ACCESS") {
            detail = "Процесс обратился к недоступной области памяти. Проверьте обновления приложения и расширений."
        } else if code.contains("RESOURCE") {
            detail = "Превышен лимит ресурсов. Сравните память и CPU перед событием."
        } else if hang || code.contains("WATCHDOG") {
            detail = "Долгий ответ приложения. Сопоставьте время с нагрузкой и подключениями."
        } else if code.contains("DYLD") {
            detail = "Загрузчик не смог подключить библиотеку. Проверьте совместимость сборки."
        } else if signal == "SIGABRT" {
            detail = "Программа прервала работу. Для выяснения причины нужен стек вызовов из отчёта."
        } else {
            detail =
                "Причину однозначно определить не удалось. Если ошибка повторится, сохраните отчёт для разработчика."
        }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS Z"
        let stamp = (content["captureTime"] as? String) ?? (meta["timestamp"] as? String) ?? ""
        let bundle =
            meta["bundleID"] as? String ?? (content["bundleInfo"] as? [String: Any])?["CFBundleIdentifier"] as? String
        return Self(
            name: String(name.prefix(72)), date: formatter.date(from: stamp) ?? fallback,
            code: String((code + (signal.map { " • " + $0 } ?? "")).prefix(100)), detail: detail, file: file,
            bundle: bundle)
    }
    static func repeated(_ reports: [Self], notes: [Note]) -> [Pattern4] {
        var counts = [String: Int]()
        for report in reports {
            var labels = Set<String>()
            for note in notes {
                let elapsed = report.date.timeIntervalSince(note.date)
                guard elapsed >= 0 else { continue }
                if let bundle = report.bundle, elapsed <= day, note.icon == "app",
                    note.text.hasPrefix("Версия " + bundle + " · ")
                {
                    labels.insert(report.name + " • в течение суток после смены версии")
                }
                if elapsed <= 900, note.icon == "cable.connector", note.text.hasPrefix("Подключено · ") {
                    labels.insert(
                        report.name + " • до 15 минут после подключения "
                            + String(note.text.dropFirst("Подключено · ".count)))
                }
            }
            for label in labels { counts[label, default: 0] += 1 }
        }
        return counts.filter { $0.value > 1 }.map {
            Pattern4(
                title: $0.key, detail: "Совпадений в выбранных отчётах • \($0.value)",
                icon: "arrow.triangle.2.circlepath")
        }.sorted { $0.title < $1.title }
    }
    static func load(_ folder: URL) throws -> [Self] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles])
        let files = urls.compactMap { url -> (URL, Date)? in
            guard ["ips", "hang", "spin", "crash"].contains(url.pathExtension.lowercased()),
                let stamp = FileStamp(url), stamp.size <= 8_000_000
            else { return nil }
            return (url, stamp.modified)
        }.sorted { $0.1 > $1.1 }
        return files.prefix(35).compactMap { item in
            autoreleasepool {
                guard let raw = try? String(contentsOf: item.0, encoding: .utf8) else { return nil }
                return parse(raw, file: item.0, fallback: item.1)
            }
        }
    }
}
@MainActor final class MemoryController: ObservableObject {
    @Published var reports = [CrashDigest]()
    @Published var scanState = ""
    @Published var reading = false
    @Published var pending: Moment?
    @Published var planned: Date?
    var lastLag = Date.distantPast
    var lastAudio: String?
    var monitor: Task<Void, Never>?
    var checkTask: Task<Void, Never>?
    var scanTask: Task<Void, Never>?
    private var reportTask: Task<Void, Never>?
    @Published var automatic = false
    var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
    }
    func observeReports(_ on: Bool, _ h: Hub) {
        reportTask?.cancel(); automatic = false
        guard on, !testing, h.plus.has(.crashes) else { return }
        automatic = true
        let directory = folder
        reportTask = Task { [weak self, weak h] in
            var known = Set<String>()
            var initial = true
            var last: Date?
            while !Task.isCancelled {
                let previous = last
                let result = await Task.detached(priority: .utility) { () -> (Date?, [CrashDigest]?) in
                    let modified = try? directory.resourceValues(forKeys: [.contentModificationDateKey])
                        .contentModificationDate
                    if modified != nil && previous == modified { return (modified, nil) }
                    return (modified, try? CrashDigest.load(directory))
                }.value
                guard !Task.isCancelled, let self, let h else { return }
                if let rows = result.1 {
                    self.reports = rows
                    if !initial {
                        let new = rows.filter { !known.contains($0.id) && abs($0.date.timeIntervalSinceNow) < 600 }
                        if let entry = new.first {
                            h.toast("Новый системный отчёт • " + entry.name)
                            h.notify("Новый системный отчёт", "Откройте «Мой Mac» → «Вылеты».")
                        }
                        if h.log.collect, h.plus.capture, h.plus.has(.cases), !new.isEmpty {
                            for entry in new.reversed() {
                                let title = "Отчёт • " + entry.name + " • " + entry.code
                                self.capture(h, kind: title, date: entry.date)
                                h.note("exclamationmark.triangle", title)
                            }
                            h.save()
                        }
                    }
                    known = Set(rows.map(\.id)); initial = false; last = result.0
                    self.scanState = "Автопроверка • найдено \(rows.count)"
                } else if result.0 == nil || previous != result.0 {
                    self.scanState = "Нет доступа к папке отчётов. Автопроверка остановлена."; self.automatic = false;
                    return
                }
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
            }
        }
    }
    func configure(_ h: Hub) {
        monitor?.cancel()
        if !h.log.collect || !h.plus.capture || !h.plus.has(.cases) { cancelCheck(); lastAudio = nil }
        guard !testing, h.log.collect, h.plus.has(.cases), h.plus.capture else { return }
        monitor = Task { [weak self, weak h] in
            while !Task.isCancelled {
                let active = NSApp.isActive
                let start = DispatchTime.now().uptimeNanoseconds
                do { try await Task.sleep(for: .seconds(active ? 2 : 20)) } catch { return }
                guard let self, let h else { return }
                let delay = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 - 2
                let now = Date()
                if active, delay >= 3, now > h.awakeUntil, NSApp.modalWindow == nil,
                    now.timeIntervalSince(self.lastLag) > 300, NSApp.isActive
                {
                    self.lastLag = now
                    let kind = "Задержка интерфейса MacSense • \(num(delay)) с"
                    self.capture(h, kind: kind, date: now)
                    h.note("hourglass", kind); h.save()
                }
            }
        }
    }
    func pulse(_ h: Hub) {
        guard h.log.collect, h.plus.has(.cases), h.plus.capture else { return }
        if let now = SoundRoute.current(false)?.uid {
            if let prev = lastAudio, now != prev { h.note("speaker.wave.2", "Изменился звуковой выход"); h.save() }
            lastAudio = now
        }
    }
    func capture(_ h: Hub, kind: String, date: Date) {
        guard h.log.collect, h.plus.has(.cases), h.plus.capture else { return }
        let points = Moment.compact(h.graph, at: date)
        var saved = h.log.records ?? []
        saved.append(Moment(date: date, kind: kind, points: points))
        h.log.records = Array(saved.suffix(80))
    }
    func begin(_ h: Hub, reason: String = "Проверка результата") {
        guard !testing, h.plus.has(.cases), h.log.collect, pending == nil else { return }
        let now = Date()
        let points = Moment.compact(h.graph, at: now)
        guard !points.isEmpty else { h.toast("Сначала обновите показатели."); return }
        pending = Moment(date: now, kind: reason, points: points)
        planned = now.addingTimeInterval(60)
        checkTask = Task { [weak self, weak h] in
            for wait in [20, 20, 20] {
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                h?.update()
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, let h, var result = self.pending, h.log.collect else { return }
            self.pending = nil; self.planned = nil
            let delta = Date().timeIntervalSince(result.date)
            let after = h.graph.filter { $0.date.timeIntervalSince(result.date) >= 15 }
            guard delta < 95, !after.isEmpty, h.awakeUntil < result.date else {
                h.toast("Серия прервалась. Повторите проверку."); return
            }
            result.after = Array(after.suffix(10)); result.checked = Date()
            h.log.records = Array(((h.log.records ?? []) + [result]).suffix(80))
            h.note("checkmark.circle", "Сравнение до и после • " + result.kind); h.save()
            h.toast("Сравнение готово в разделе «Мой Mac».")
        }
    }
    func read(_ folder: URL) {
        guard !reading, !testing else { return }
        reading = true; reports = []; scanState = ""
        scanTask = Task {
            let result = await Task.detached(priority: .utility) { try? CrashDigest.load(folder) }.value
            guard !Task.isCancelled else { return }
            reading = false; reports = result ?? []
            scanState =
                result == nil
                ? "Папка недоступна. Выберите папку с отчётами вручную." : "Найдено отчётов • \(reports.count)"
        }
    }
    func cancelCheck() { checkTask?.cancel(); pending = nil; planned = nil }
    func stop() {
        reportTask?.cancel(); automatic = false; monitor?.cancel(); cancelCheck(); scanTask?.cancel(); reading = false
    }
    func clear() { stop(); reports = []; scanState = ""; lastAudio = nil }
}
