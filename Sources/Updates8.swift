import Foundation
import Security
import SwiftUI
import AppKit

// The catalogue only compares versions. Never use a package URL or a launch target from a server response.
private enum UpdateSource8: Equatable, Sendable {
    case apple
    case sparkle(URL, build: String?)
    case manual

    var origin: String {
        switch self {
        case .apple: "App Store"
        case .sparkle(let url, _): url.host ?? "Сайт разработчика"
        case .manual: "В самой программе"
        }
    }

    static func storeRequirement(_ id: String) -> SecRequirement? {
        guard validID(id) else { return nil }
        let rule = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] and identifier \"\(id)\""
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, SecCSFlags(rawValue: 0), &requirement) == errSecSuccess
        else { return nil }
        return requirement
    }

    static func trustedStore(_ url: URL, id: String) -> Bool {
        let receipt = url.appendingPathComponent("Contents/_MASReceipt/receipt")
        guard receipt.resolvingSymlinksInPath().path == receipt.path,
            let info = try? receipt.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            info.isRegularFile == true, (info.fileSize ?? 0) > 0
        else { return false }
        // Verify the store signing identity and signed bundle ID locally, not the user's purchase.
        var code: SecStaticCode?
        let empty = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(url as CFURL, empty, &code) == errSecSuccess, let code,
            let requirement = storeRequirement(id)
        else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), requirement)
            == errSecSuccess
    }

    static func validID(_ value: String) -> Bool {
        value.utf8.count <= 200 && value.contains(".")
            && value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
            }
    }

    static func feed(_ text: String) -> URL? {
        guard text.utf8.count < 1500, let url = URL(string: text, encodingInvalidCharacters: false),
            url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.query == nil,
            url.fragment == nil, url.port == nil || url.port == 443,
            let host = url.host?.lowercased(), host.contains("."), host.count <= 253,
            let suffix = host.split(separator: ".").last, suffix.count > 1, suffix.allSatisfy({ $0.isLetter }),
            !["local", "localhost", "internal", "lan", "home", "arpa", "invalid"].contains(String(suffix)),
            host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-"
                    && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            }),
            !["zip", "pkg", "dmg", "app", "exe", "tar", "gz", "xip", "mpkg"].contains(url.pathExtension.lowercased())
        else { return nil }
        return url
    }

    static func read(_ app: InstalledProgram) -> Self {
        guard app.main.current(), validID(app.bundle), !app.bundle.hasPrefix("local.macsense.") else { return .manual }
        let url = app.main.url.appendingPathComponent("Contents/Info.plist")
        guard url.resolvingSymlinksInPath().path == url.path,
            let metadata = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            metadata.isRegularFile == true, (metadata.fileSize ?? Int.max) <= 2_000_000,
            let info = NSDictionary(contentsOf: url), info["CFBundleIdentifier"] as? String == app.bundle,
            info["CFBundleShortVersionString"] as? String == app.version
        else { return .manual }
        if trustedStore(app.main.url, id: app.bundle) { return .apple }
        if let source = info["SUFeedURL"] as? String, let endpoint = feed(source) {
            return .sparkle(endpoint, build: info["CFBundleVersion"] as? String)
        }
        return .manual
    }

    static var region: String {
        let text = Locale.current.region?.identifier ?? ""
        return text.count == 2 && text.allSatisfy { $0.isASCII && $0.isLetter } ? text.uppercased() : "US"
    }
    static func lookup(_ id: String) -> URL? {
        guard validID(id) else { return nil }
        var parts = URLComponents(string: "https://itunes.apple.com/lookup")
        parts?.queryItems = [
            URLQueryItem(name: "bundleId", value: id), URLQueryItem(name: "entity", value: "desktopSoftware"),
            URLQueryItem(name: "country", value: region), URLQueryItem(name: "limit", value: "5"),
        ]
        return parts?.url
    }
}

private struct Version8: Comparable, Sendable {
    let text: String
    let parts: [Int]
    init?(_ text: String?) {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
            raw.utf8.count <= 64, raw.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") })
        else { return nil }
        let tokens = raw.split(separator: ".", omittingEmptySubsequences: false)
        var numbers = tokens.compactMap { Int($0) }
        guard tokens.count <= 10, numbers.count == tokens.count else { return nil }
        while numbers.last == 0 { numbers.removeLast() }
        self.parts = numbers
        self.text = raw
    }
    static func == (a: Self, b: Self) -> Bool { a.parts == b.parts }
    static func < (a: Self, b: Self) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

private struct VersionInfo8: Sendable {
    let current: Version8
    let published: Version8
    var build = false
    var storeID: Int64?
    var newer: Bool { published > current }
    var message: String {
        let label = build ? "Сборка" : "Версия"
        if newer { return "\(label) \(current.text) → \(published.text)" }
        return published == current ? "Совпадает с опубликованной" : "Установленная версия новее"
    }
    static func apple(_ data: Data, id: String, current: String) -> Self? {
        struct Lookup: Decodable {
            struct Entry: Decodable {
                var bundleId: String?
                var kind: String?
                var trackId: Int64?
                var version: String?
            }
            var results: [Entry]
        }
        guard let installed = Version8(current),
            let lookup = try? JSONDecoder().decode(Lookup.self, from: data),
            let entry = lookup.results.first(where: { $0.bundleId == id && $0.kind == "mac-software" }),
            let number = entry.trackId, number > 0, let published = Version8(entry.version)
        else { return nil }
        return Self(current: installed, published: published, storeID: number)
    }
}

// Read only version metadata from regular releases. No entity resolution, links, or executable content.
private final class Appcast8: NSObject, XMLParserDelegate {
    private var path = [String]()
    private var values = [String: String]()
    private var bundle: String?
    private var count = 0
    private var releases = [(short: Version8?, build: Version8?)]()
    private static let names = [
        "sparkle:shortVersionString", "sparkle:version", "sparkle:minimumSystemVersion",
        "sparkle:maximumSystemVersion", "sparkle:channel", "sparkle:os",
    ]
    private static var system: Version8? {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return Version8("\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)")
    }

    static func read(_ data: Data, id: String, current: String, build: String?) -> VersionInfo8? {
        guard data.count <= 1_048_576, !data.contains(0), let xml = String(data: data, encoding: .utf8),
            !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY")
        else { return nil }
        let reader = Appcast8()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(),
            reader.bundle == nil || reader.bundle?.trimmingCharacters(in: .whitespacesAndNewlines) == id
        else { return nil }
        if let installed = Version8(current), let latest = reader.releases.compactMap(\.short).max() {
            return VersionInfo8(current: installed, published: latest)
        }
        if let local = Version8(build), let newest = reader.releases.compactMap(\.build).max() {
            return VersionInfo8(current: local, published: newest, build: true)
        }
        return nil
    }
    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes attributesMap: [String: String]
    ) {
        path.append(name)
        count += 1
        guard path.count < 24, count <= 12_000 else { parser.abortParsing(); return }
        if path == ["rss", "channel", "item"] { values.removeAll(keepingCapacity: true) }
        if path == ["rss", "channel", "item", "enclosure"] {
            for field in Self.names where values[field] == nil { values[field] = attributesMap[field] }
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if path == ["rss", "channel", "sparkle:bundleIdentifier"] {
            if bundle == nil { bundle = "" }
            bundle?.append(string)
            if (bundle?.utf8.count ?? 0) > 240 { parser.abortParsing() }
        } else if path.count == 4, path.prefix(3).elementsEqual(["rss", "channel", "item"]),
            let field = path.last, Self.names.contains(field)
        {
            values[field, default: ""].append(string)
            if (values[field]?.utf8.count ?? 0) > 128 { parser.abortParsing() }
        }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { _ = path.popLast() }
        guard path == ["rss", "channel", "item"] else { return }
        let fields = values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let channel = fields["sparkle:channel"], !channel.isEmpty && channel != "stable" { return }
        if let platform = fields["sparkle:os"], !["osx", "macos"].contains(platform.lowercased()) { return }
        if let min = fields["sparkle:minimumSystemVersion"] {
            guard let limit = Version8(min), let system = Self.system, limit <= system else { return }
        }
        if let max = fields["sparkle:maximumSystemVersion"] {
            guard let limit = Version8(max), let system = Self.system, limit >= system else { return }
        }
        let short = Version8(fields["sparkle:shortVersionString"])
        guard fields["sparkle:shortVersionString"] == nil || short != nil else { return }
        releases.append((short, Version8(fields["sparkle:version"])))
    }
}

private final class CatalogueRequest8: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
    static func query(_ app: InstalledProgram, source: UpdateSource8) async throws -> VersionInfo8? {
        guard !testing, !Task.isCancelled, UpdateSource8.read(app) == source else { throw CancellationError() }
        let endpoint: URL
        switch source {
        case .apple:
            guard let url = UpdateSource8.lookup(app.bundle) else { return nil }
            endpoint = url
        case .sparkle(let url, _): endpoint = url
        case .manual: return nil
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.httpAdditionalHeaders = [
            "Accept": source == .apple ? "application/json" : "application/xml, application/rss+xml, text/xml"
        ]
        let session = URLSession(configuration: configuration, delegate: CatalogueRequest8(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (stream, response) = try await session.bytes(from: endpoint)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            http.url == endpoint, http.expectedContentLength <= 1_048_576
        else { return nil }
        if let type = http.mimeType?.lowercased() {
            let accepted = [
                "application/json", "text/json", "text/javascript", "application/javascript",
                "application/xml", "application/rss+xml", "text/xml", "text/plain",
            ]
            guard accepted.contains(type) || type.hasSuffix("+xml") else { return nil }
        }
        var buffer = Data()
        for try await byte in stream {
            guard buffer.count < 1_048_576 else { return nil }
            if buffer.count % 4096 == 0 { try Task.checkCancellation() }
            buffer.append(byte)
        }
        try Task.checkCancellation()
        switch source {
        case .apple: return VersionInfo8.apple(buffer, id: app.bundle, current: app.version)
        case .sparkle(_, let build): return Appcast8.read(buffer, id: app.bundle, current: app.version, build: build)
        case .manual: return nil
        }
    }
}

private extension InstalledProgram {
    var versionKey8: String {
        [id, bundle, version, String(main.inode), String(main.modified), String(main.nanos)].joined(separator: "\u{0}")
    }
}

@MainActor final class UpdateManager8: ObservableObject {
    @Published fileprivate var reports = [String: VersionInfo8]()
    @Published fileprivate var notices = [String: String]()
    @Published fileprivate var active: String?
    @Published fileprivate var checked = [String: Date]()
    private var times = [Date]()
    private var worker: Task<Void, Never>?
    private var request: UUID?
    var busy: Bool { active != nil }

    fileprivate func check(_ app: InstalledProgram, _ source: UpdateSource8) {
        guard !testing, !busy, source != .manual else { return }
        let key = app.versionKey8
        let now = Date()
        times.removeAll { now.timeIntervalSince($0) >= 60 }
        guard times.count < 15 else {
            notices[key] = "Лимит запросов. Повторите через минуту."
            return
        }
        if let prior = checked[key], now.timeIntervalSince(prior) < 60 {
            notices[key] = "Повторная проверка доступна через минуту."
            return
        }
        let token = UUID()
        request = token
        active = key
        notices[key] = nil
        times.append(now)
        worker = Task { [weak self] in
            do {
                let info = try await CatalogueRequest8.query(app, source: source)
                guard let self, request == token, !Task.isCancelled else { return }
                self.reports[key] = info
                if info == nil {
                    self.notices[key] =
                        source == .apple
                        ? "Нет подходящей версии для региона \(UpdateSource8.region). Проверьте в App Store."
                        : "Сравнить версии не удалось. Проверьте обновления в самой программе."
                } else {
                    self.checked[key] = Date()
                }
            } catch {
                guard let self, request == token else { return }
                self.notices[key] =
                    error is CancellationError
                    ? "Список изменился. Обновите список приложений." : "Не удалось получить данные. Повторите позже."
            }
            if self?.request == token { self?.stop() }
        }
    }

    func stop() {
        request = nil
        worker?.cancel()
        worker = nil
        active = nil
    }
}

struct UpdateLine8: View {
    let app: InstalledProgram
    @ObservedObject var manager: UpdateManager8
    var compact = false
    var hub: Hub?
    @State private var source: UpdateSource8?
    @State private var consent = false
    private var key: String { app.versionKey8 }
    private var result: VersionInfo8? { manager.reports[key] }
    private var prompt: String {
        switch source {
        case .apple:
            "Apple получит идентификатор \(app.bundle) и регион \(UpdateSource8.region) через itunes.apple.com. Квитанция и список программ остаются на Mac."
        case .sparkle(let url, _):
            "MacSense запросит ленту версий по адресу \(url.absoluteString). Сервер увидит этот запрос и IP-адрес. Список программ и файлы останутся на Mac."
        default: ""
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                if !compact, let hub { AppBadge8(h: hub, url: app.main.url, size: 34) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(compact ? "Проверка обновлений" : app.name).font(.headline).lineLimit(1)
                    Text(app.version + "  •  " + (source?.origin ?? "Определяем источник…"))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if manager.active == key {
                    ProgressView().controlSize(.small)
                    Act("Стоп", "stop.fill") { manager.stop() }
                } else if let source, source != .manual {
                    Act("Проверить…", "arrow.clockwise") { consent = true }
                        .disabled(manager.busy).accessibilityIdentifier("updates.check")
                } else if source != nil {
                    Act("В Finder", "folder") { reveal() }
                }
            }
            if let result {
                HStack {
                    Status(result.message, result.newer ? true : nil)
                    if let date = manager.checked[key] { Text(stamp(date)).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if let id = result.storeID {
                        Act(result.newer ? "Обновить в App Store" : "В App Store", "arrow.up.forward", result.newer) {
                            openStore(id)
                        }
                    } else if result.newer {
                        Act("В Finder", "folder") { reveal() }
                    }
                }
            }
            if let text = manager.notices[key] { Hint(text) }
            if (source == .manual && compact) || (result?.newer == true && result?.storeID == nil) {
                Hint("Откройте программу и найдите «Проверить обновления» в меню с её названием или в справке.")
            }
        }
        .task(id: key) {
            let item = app
            let value = await Task.detached(priority: .utility) { UpdateSource8.read(item) }.value
            if !Task.isCancelled { source = value }
        }
        .alert("Проверить \(app.name)?", isPresented: $consent) {
            Button("Разрешить один запрос") { if let source { manager.check(app, source) } }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(prompt)
        }
    }
    private func reveal() {
        guard !testing, app.main.current() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([app.main.url])
    }
    private func openStore(_ id: Int64) {
        guard !testing, id > 0 else { return }
        let page = "apps.apple.com/\(UpdateSource8.region.lowercased())/app/id\(id)"
        if let url = URL(string: "macappstore://" + page), NSWorkspace.shared.open(url) { return }
        if let url = URL(string: "https://" + page) { NSWorkspace.shared.open(url) }
    }
}

struct UpdatesPanel8: View {
    @ObservedObject var h: Hub
    @ObservedObject var list: ProgramList
    @ObservedObject var manager: UpdateManager8
    @ObservedObject var local: ReleaseMonitor8
    @State private var query = ""
    @State private var onlyNew = false

    var body: some View {
        ReleasePanel8(local: local)
        Paper("Обновления других программ", "arrow.triangle.2.circlepath") {
            Hint(
                "Список собирается на Mac. Для проверки выберите одну программу и подтвердите запрос. Установку выполняет App Store или сама программа."
            )
            HStack {
                TextField("Название программы", text: $query).textFieldStyle(.roundedBorder)
                Toggle("Есть обновление", isOn: $onlyNew)
                if list.checking {
                    ProgressView().controlSize(.small)
                    Act("Стоп") { list.cancel() }
                } else {
                    Act("Обновить список", "arrow.clockwise") { list.refresh() }
                        .disabled(list.moving || manager.busy)
                }
            }
            if manager.busy {
                HStack {
                    Hint("Получаем сведения о версии…")
                    Spacer()
                    Act("Прервать запрос", "stop") { manager.stop() }
                }
            }
            Hint(
                "Для программ без доступной ленты версий ищите «Проверить обновления» в меню программы или в справке. Регион App Store • \(UpdateSource8.region)."
            )
            let apps = list.entries.filter {
                !$0.bundle.hasPrefix("local.macsense.")
                    && ($0.name.localizedCaseInsensitiveContains(query) || query.isEmpty)
                    && (!onlyNew || manager.reports[$0.versionKey8]?.newer == true)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if apps.isEmpty && !list.checking {
                Hint(onlyNew ? "Среди проверенных программ обновлений пока нет." : "Программ не найдено.")
            }
            LazyVStack(spacing: 11) {
                ForEach(apps) { app in
                    ListLine()
                    UpdateLine8(app: app, manager: manager, hub: h)
                        .disabled(list.checking || list.moving)
                }
            }
        }
        .task { if list.checked == nil && !testing { list.refresh() } }
    }
}

@MainActor func verifyUpdates8(_ h: Hub, _ temp: URL, _ expect: (Bool, String) -> Void) async {
    let id = "com.example.Product"
    expect(
        Version8("1.2") == Version8("1.2.0")
            && [Version8("2.9"), Version8("2.10")].compactMap { $0 }.max()?.text == "2.10",
        "numeric application versions and trailing zeros")
    expect(Version8("1.3-beta") == nil && Version8("1..2") == nil, "ambiguous release versions stay unknown")
    expect(
        UpdateSource8.lookup(id)?.host == "itunes.apple.com" && UpdateSource8.lookup("bad&x.example") == nil,
        "identifier validation and fixed Apple lookup host")
    expect(
        UpdateSource8.storeRequirement(id) != nil && UpdateSource8.storeRequirement("org.bad\"id") == nil,
        "App Store signature requirement restricted to valid identifiers")
    let rejected = [
        "http://updates.example.org/catalog.xml", "https://localhost/feed.xml",
        "https://127.0.0.1/feed.xml", "https://internal.local/update.xml", "https://user@catalog.example.org/path",
        "https://updates.example.org/a.zip", "https://updates.example.org/path?key=private", "file:///tmp/updates",
    ]
    expect(rejected.allSatisfy { UpdateSource8.feed($0) == nil }, "ignore local and credential-bearing update sources")
    expect(UpdateSource8.feed("https://updates.example.org/versions.xml") != nil, "public HTTPS metadata URL")
    let store = Data(
        """
        {"results":[{"bundleId":"com.other.App","kind":"mac-software","trackId":26,"version":"9.0"},
         {"bundleId":"com.example.Product","kind":"software","trackId":42,"version":"20.0"},
         {"bundleId":"com.example.Product","kind":"mac-software","trackId":18,"version":"1.11"}]}
        """.utf8)
    let match = VersionInfo8.apple(store, id: id, current: "1.9")
    expect(match?.storeID == 18 && match?.newer == true, "store match requires exact bundle ID and Mac platform")
    let xml = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
          <sparkle:bundleIdentifier>com.example.Product</sparkle:bundleIdentifier>
          <item><sparkle:version>321</sparkle:version><sparkle:shortVersionString>2.1</sparkle:shortVersionString></item>
          <item><enclosure sparkle:shortVersionString="2.3" sparkle:version="401"/></item>
          <item><sparkle:channel>beta</sparkle:channel><sparkle:shortVersionString>4.0</sparkle:shortVersionString></item>
          <item><sparkle:minimumSystemVersion>999</sparkle:minimumSystemVersion><sparkle:shortVersionString>8.0</sparkle:shortVersionString></item>
        </channel></rss>
        """
    let feed = Data(xml.utf8)
    expect(
        Appcast8.read(feed, id: id, current: "2.2", build: "400")?.published.text == "2.3",
        "Sparkle published version ignores beta channels and incompatible systems")
    expect(
        Appcast8.read(feed, id: "com.example.Other", current: "2.2", build: nil) == nil,
        "reject different appcast bundle")
    expect(
        Appcast8.read(Data(("<!DOCTYPE rss>" + xml).utf8), id: id, current: "1", build: "2") == nil,
        "ignore appcast DTD before XML parsing")
    expect(
        Appcast8.read(Data(repeating: 65, count: 1_048_577), id: id, current: "1", build: nil) == nil,
        "bound remote version catalogue size")
}
