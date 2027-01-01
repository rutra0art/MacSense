import SwiftUI
import CryptoKit
import Darwin

struct SignedRelease8: Sendable {
    static let publicKey = "XIFxQkCsq0L7R+9zOXVbZFXtP0EZ0oqlns7orcSw+Qc="
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.8.1"
    let version: String
    let archive: Data
    static func components(_ value: String) -> [Int]? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
            parts.allSatisfy({ part in
                !part.isEmpty && part.count <= 6 && (part == "0" || part.first != "0")
                    && part.allSatisfy { $0.isASCII && $0.isNumber }
            })
        else { return nil }
        return parts.compactMap { Int($0) }
    }
    static func newer(_ v: String, than local: String) -> Bool {
        guard let a = components(local), let b = components(v) else { return false }
        return a.lexicographicallyPrecedes(b)
    }
    static func verify(_ data: Data, version: String, key: String = publicKey) -> Bool {
        guard components(version) != nil, data.count > 64, data.count <= 160 * 1024 * 1024,
            let material = Data(base64Encoded: key),
            let k = try? Curve25519.Signing.PublicKey(rawRepresentation: material)
        else { return false }
        let signed = Data(("MacSense update " + version + "\n").utf8) + data.dropFirst(64)
        return k.isValidSignature(data.prefix(64), for: signed)
    }
    static func find(in dir: URL) throws -> Self? {
        let files = try FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: .skipsHiddenFiles)
        let candidates = files.compactMap { url -> (URL, String)? in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "msupdate", name.hasPrefix("MacSense-") else { return nil }
            let version = String(name.dropFirst("MacSense-".count))
            return newer(version, than: current) ? (url, version) : nil
        }.sorted { newer($0.1, than: $1.1) }
        for (url, version) in candidates.prefix(6) {
            try Task.checkCancellation()
            guard let stamp = FileStamp(url), stamp.size > 64, stamp.size <= 160 * 1024 * 1024,
                let handle = try? FileHandle(forReadingFrom: url)
            else { continue }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: Int(stamp.size) + 1), data.count == stamp.size,
                verify(data, version: version)
            else { continue }
            return Self(version: version, archive: data)
        }
        if !candidates.isEmpty { throw LabFailure("Пакет недоступен или его подпись неверна. Установка отменена.") }
        return nil
    }
    static func validBundle(_ app: URL, version: String) -> Bool {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
            info["CFBundleIdentifier"] as? String == "local.macsense.desktop",
            info["CFBundleShortVersionString"] as? String == version,
            info["CFBundleExecutable"] as? String == "MacSense",
            info["LSRequiresNativeExecution"] as? Bool == true,
            let floor = info["LSMinimumSystemVersion"] as? String,
            let minimum = components(floor.split(separator: ".").count == 2 ? floor + ".0" : floor),
            ProcessInfo.processInfo.isOperatingSystemAtLeast(
                .init(majorVersion: minimum[0], minorVersion: minimum[1], patchVersion: minimum[2])),
            runCommand("/usr/bin/codesign", ["--verify", "--strict", "--deep", "--all-architectures", app.path]) != nil
        else { return false }
        #if arch(arm64)
            let machine = NSBundleExecutableArchitectureARM64
        #else
            let machine = NSBundleExecutableArchitectureX86_64
        #endif
        return Bundle(url: app)?.executableArchitectures?.contains(NSNumber(value: machine)) == true
    }
    func extract(to folder: URL) throws -> URL {
        guard Self.verify(archive, version: version) else { throw LabFailure("Неверная подпись пакета.") }
        let zip = folder.appendingPathComponent("update.zip")
        let app = folder.appendingPathComponent("MacSense.app", isDirectory: true)
        try archive.dropFirst(64).write(to: zip, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: zip) }
        guard runCommand("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path], timeout: 40) != nil,
            Self.validBundle(app, version: version)
        else { throw LabFailure("Содержимое обновления несовместимо или повреждено.") }
        return app
    }
    static func exchange(_ live: URL, _ app: URL) -> Bool {
        renameatx_np(AT_FDCWD, live.path, AT_FDCWD, app.path, UInt32(RENAME_SWAP)) == 0
    }
    func install() throws {
        let fm = FileManager.default, live = Bundle.main.bundleURL.standardizedFileURL
        let parent = live.deletingLastPathComponent()
        let paths = [fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path, "/Applications"]
        guard !testing, Self.newer(version, than: Self.current), paths.contains(parent.path),
            live.lastPathComponent == "MacSense.app", live.resolvingSymlinksInPath().path == live.path,
            fm.isWritableFile(atPath: parent.path), Self.validBundle(live, version: Self.current)
        else { throw LabFailure("Для обновления установите MacSense в доступную для записи папку «Программы».") }
        let staging = parent.appendingPathComponent(".MacSense-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var swapped = false
        defer { if !swapped { try? fm.removeItem(at: staging) } }
        let app = try extract(to: staging)
        let backups = fm.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/MacSense/Backups")
        try fm.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard backups.resolvingSymlinksInPath().path == backups.path else {
            throw LabFailure("Проверьте папку резервных копий.")
        }
        let backup = backups.appendingPathComponent(Self.current + "-" + UUID().uuidString)
        try fm.createDirectory(at: backup, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let old = backup.appendingPathComponent("MacSense-" + Self.current + ".app")
        try fm.copyItem(at: live, to: old)
        guard Self.validBundle(old, version: Self.current),
            Self.exchange(live, app)
        else { throw LabFailure("Установка отменена. Старая версия сохранена.") }
        swapped = true
        guard runCommand("/usr/bin/codesign", ["--verify", "--deep", "--strict", live.path]) != nil else {
            if Self.exchange(live, app) { swapped = false }
            throw LabFailure("Ошибка после замены. Копия сохранена в Backups.")
        }
        try? fm.removeItem(at: staging)
    }
}
@MainActor final class ReleaseMonitor8: ObservableObject {
    @Published var folder: URL?
    @Published var automatic = false
    @Published var pending: SignedRelease8?
    @Published var scheduled = false
    @Published var checking = false
    @Published var status = ""
    private var timer: Timer?
    private var job: Task<Void, Never>?
    private var generation = UUID()
    private let defaults = UserDefaults.standard
    func start() {
        guard !testing else { return }
        if let message = defaults.string(forKey: "releaseOutcome8") {
            status = message; defaults.removeObject(forKey: "releaseOutcome8")
        }
        if let path = defaults.string(forKey: "releaseFolder8") {
            folder = URL(fileURLWithPath: path, isDirectory: true)
        }
        automatic = folder != nil && defaults.bool(forKey: "autoRelease8")
        if automatic { check() }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in if self?.automatic == true { self?.check() } }
        }
    }
    func choose(_ dir: URL?) {
        guard !testing else { return }
        job?.cancel(); generation = UUID(); checking = false; pending = nil; scheduled = false; status = ""
        folder = dir; defaults.set(dir?.path, forKey: "releaseFolder8")
        setAuto(false)
        if dir != nil { check() }
    }
    func setAuto(_ value: Bool) {
        guard !testing else { return }
        automatic = value && folder != nil
        defaults.set(automatic, forKey: "autoRelease8")
        scheduled = automatic && pending != nil
        if automatic { check() }
    }
    func check() {
        guard let dir = folder, !testing, !checking else { return }
        checking = true
        let token = generation
        job = Task {
            let result = await Task.detached(priority: .utility) { Result { try SignedRelease8.find(in: dir) } }.value
            guard !Task.isCancelled, generation == token else { return }
            checking = false
            let keep = scheduled ? pending?.version : nil
            switch result {
            case .success(let value):
                pending = value
                scheduled = value != nil && (automatic || keep == value?.version)
                status =
                    value.map { "Проверена подпись версии " + $0.version } ?? "Новых пакетов нет • " + stamp(Date())
            case .failure(let error):
                scheduled = false; pending = nil; status = error.localizedDescription
            }
        }
    }
    func finish() {
        guard !testing, scheduled, let pending else { return }
        do {
            try pending.install(); defaults.set("Установлена версия " + pending.version, forKey: "releaseOutcome8")
        } catch { defaults.set(error.localizedDescription, forKey: "releaseOutcome8") }
    }
    func stop() { job?.cancel(); timer?.invalidate(); timer = nil }
}
struct ReleasePanel8: View {
    @ObservedObject var local: ReleaseMonitor8
    var body: some View {
        Paper("MacSense " + SignedRelease8.current, "arrow.down.app") {
            Hint(
                "Укажите папку с подписанными пакетами MacSense-версия.msupdate. Автопроверка при запуске и раз в час. Установка при обычном выходе через ⌘Q с резервной копией."
            )
            HStack {
                Act(local.folder == nil ? "Выбрать папку" : "Сменить папку", "folder") {
                    if let url = chooseFolder4("Папка обновлений") { local.choose(url) }
                }
                if local.folder != nil {
                    Button("Проверить") { local.check() }.disabled(local.checking)
                    Button("Отвязать") { local.choose(nil) }
                    Spacer()
                    Toggle("Автоустановка", isOn: Binding(get: { local.automatic }, set: { local.setAuto($0) }))
                }
            }
            if let url = local.folder { Hint(url.path) }
            if !local.status.isEmpty { Text(local.status).foregroundStyle(Color.accentMS) }
            if local.checking { ProgressView().controlSize(.small) }
            if local.pending != nil {
                if local.scheduled {
                    HStack {
                        Text("Установится при выходе"); Button("Отменить") { local.setAuto(false) }
                    }
                } else {
                    Button("Установить при выходе") { local.scheduled = true }
                }
            }
        }
    }
}
