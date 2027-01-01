import AppKit
import SwiftUI

struct LaunchApp: Identifiable, Equatable {
    let url: URL
    var name: String
    var reason: String
    var disposition: String
    var id: String { url.path }
    var priority: Int
    var missing = false
    static func container(_ path: String) -> URL? {
        guard path.hasPrefix("/"), !path.hasPrefix("//") else { return nil }
        let end: String.Index
        if let part = path.range(of: ".app/", options: .caseInsensitive) {
            end = path.index(before: part.upperBound)
        } else if path.lowercased().hasSuffix(".app") {
            end = path.endIndex
        } else {
            return nil
        }
        let url = URL(fileURLWithPath: String(path[..<end]), isDirectory: true).standardizedFileURL
        guard !url.path.hasPrefix("/Volumes/"), !url.path.hasPrefix("/Network/"), !url.path.hasPrefix("/net/") else {
            return nil
        }
        return url
    }
    static func decode(_ source: String, user: uid_t) -> [Self] {
        var records = [[String: String]]()
        var fields = [String: String]()
        var include = false
        func flush() {
            if include, fields["Type"] != nil { records.append(fields) }
            fields = [:]
        }
        for substring in source.split(separator: "\n") {
            let line = substring.trimmingCharacters(in: .whitespaces)
            if let range = line.range(of: "Records for UID ") {
                flush()
                let n = Int(line[range.upperBound...].prefix(while: { $0.isNumber || $0 == "-" }))
                include = n == Int(user) || n == -2 || n == 0
            } else if line.hasPrefix("#") {
                flush()
            } else if let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon])
                if key == "UUID", fields[key] != nil { flush() }
                fields[key] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        flush()
        // A helper's URL can be relative to its application, absent, or appear before its parent.
        func containerURL(_ raw: String?) -> URL? {
            guard let raw else { return nil }
            if raw.hasPrefix("/") { return container(raw) }
            guard let url = URL(string: raw), url.isFileURL,
                url.host == nil || url.host == "" || url.host == "localhost"
            else { return nil }
            return container(url.path)
        }
        var parents = [String: URL]()
        for record in records {
            guard let id = record["Identifier"], let url = containerURL(record["URL"]) else { continue }
            parents[id] = url
        }
        return records.compactMap { record in
            guard let description = record["Type"]?.lowercased(),
                let target = record["Parent Identifier"].flatMap({ parents[$0] }) ?? containerURL(record["URL"])
            else { return nil }
            let kind = String(description.prefix(while: { $0 != "(" })).trimmingCharacters(in: .whitespaces)
            let reason: String, priority: Int
            switch kind {
            case "login item", "legacy login item": reason = "Объект входа"; priority = 4
            case "app": reason = "Регистрация macOS"; priority = 2
            case "agent", "daemon", "background tasks", "legacy agent", "legacy daemon":
                reason = "Фоновое задание"; priority = 3
            default: return nil
            }
            let flags = Set(
                (record["Disposition"] ?? "").lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
            let status =
                flags.contains("disallowed")
                ? "Запрещено"
                : flags.contains("disabled")
                    ? "Выключено"
                    : flags.contains("enabled") && flags.contains("allowed") ? "Включено" : "Статус неизвестен"
            let fallback = target.deletingPathExtension().lastPathComponent
            return Self(
                url: target, name: (kind == "app" ? record["Name"] : nil) ?? fallback, reason: reason,
                disposition: status, priority: priority)
        }
    }
    static func read() -> [Self]? {
        // This system query can take tens of seconds, even for a short list.
        guard let data = runCommand("/usr/bin/sfltool", ["dumpbtm"], timeout: 90) else { return nil }
        let raw = String(decoding: data, as: UTF8.self)
        guard raw.contains("Records for UID") else { return nil }
        return decode(raw, user: getuid()).map { item in
            var result = item
            result.missing = !FileManager.default.fileExists(atPath: item.id)
            return result
        }
    }
    static func combined(_ rows: [Self], agents: [AutoEntry]) -> [Self] {
        var best = [String: Self]()
        var reasons = [String: Set<String>]()
        for row in rows
            + agents.compactMap({ e -> Self? in
                guard let u = e.application else { return nil }
                return Self(
                    url: u, name: u.deletingPathExtension().lastPathComponent, reason: "Служба launchd",
                    disposition: e.condition, priority: 1)
            })
        {
            reasons[row.id, default: []].insert(row.reason)
            let prior = best[row.id]
            if (prior?.priority ?? 0) < row.priority
                || (prior?.priority == row.priority && row.disposition == "Включено")
            {
                best[row.id] = row
            }
        }
        return best.values.map { item in
            var result = item
            if item.missing { result.disposition = "По пути не найдено" }
            result.reason =
                ([item.reason] + (reasons[item.id] ?? []).subtracting([item.reason, "Регистрация macOS"]).sorted())
                .joined(separator: " • ")
            return result
        }.sorted { a, b in
            if a.missing != b.missing { return !a.missing }
            let aOn = a.disposition == "Включено", bOn = b.disposition == "Включено"
            if aOn != bOn { return aOn }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}
@MainActor final class LoginCatalog: ObservableObject {
    @Published var entries = [LaunchApp]()
    @Published var busy = false
    @Published var unavailable = false
    @Published var checked: Date?
    func refresh(_ force: Bool = false) {
        guard !testing, !busy, force || Date().timeIntervalSince(checked ?? .distantPast) > 300 else { return }
        busy = true
        Task {
            let result = await Task.detached(priority: .utility) { LaunchApp.read() }.value
            if let result { entries = result; checked = Date() }
            unavailable = result == nil; busy = false
        }
    }
}
struct LoginApplications: View {
    let h: Hub
    @ObservedObject var catalog: LoginCatalog
    let agents: [AutoEntry]
    @Binding var search: String
    @State private var activeOnly = false
    var body: some View {
        let list = LaunchApp.combined(catalog.entries, agents: agents).filter { app in
            (!activeOnly || app.disposition == "Включено")
                && (search.isEmpty
                    || (app.name + " " + app.reason + " " + app.disposition).localizedCaseInsensitiveContains(search))
        }
        Paper("Приложения и объекты входа • " + String(list.count), "app.badge") {
            HStack {
                TextField("Поиск приложений и служб", text: $search).textFieldStyle(.roundedBorder)
                Toggle("Включённые", isOn: $activeOnly)
                if catalog.busy { ProgressView().controlSize(.small) }
                Button {
                    catalog.refresh(true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.disabled(catalog.busy).help("Обновить список программ")
            }
            if catalog.busy {
                Hint("Ждём список macOS. Запрос может занять до полутора минут. Можно перейти в другой раздел.")
            } else if catalog.unavailable {
                Hint(
                    catalog.checked.map { "Не удалось обновить список macOS. Последняя проверка • " + stamp($0) }
                        ?? "Список объектов входа недоступен. Показаны приложения с известными службами launchd.")
            }
            if list.isEmpty && !catalog.busy {
                Hint("Подходящие приложения не найдены. Проверьте системные настройки объектов входа.")
            }
            ForEach(list) { item in
                HStack(spacing: 11) {
                    AppBadge8(
                        h: h,
                        url: item.missing ? nil : item.url, size: 35,
                        fallback: item.missing ? "questionmark.folder" : "app.dashed")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).fontWeight(.semibold).lineLimit(1)
                        Text(item.reason).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(item.disposition).foregroundStyle(item.disposition == "Включено" ? Color.healthy : .secondary)
                        .font(.callout.weight(.medium))
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([item.url])
                    } label: {
                        Image(systemName: "folder")
                    }.buttonStyle(.plain)
                        .disabled(item.missing).accessibilityLabel("Показать в Finder").help(item.url.path)
                }.padding(.vertical, 2)
                ListLine()
            }
            Hint(
                "Запись macOS может относиться к фоновому помощнику. «Включено» показывает разрешение на запуск, а не факт работы приложения сейчас."
            )
        }.task { catalog.refresh() }
    }
}
