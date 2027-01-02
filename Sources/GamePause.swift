import AppKit
import CoreAudio
import Darwin
import Foundation

struct PauseIdentity: Codable, Hashable, Sendable {
    let pid: pid_t
    let seconds: UInt64
    let micros: UInt64
    let executable: String
    static func read(_ pid: pid_t) -> (Self, UInt32)? {
        guard pid > 1, pid != getpid(), pid != getppid() else { return nil }
        var b = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: b))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, size) == size, b.pbi_uid == getuid(), b.pbi_ruid == getuid(),
            b.pbi_status != 5, b.pbi_start_tvsec > 0
        else { return nil }
        var path = [CChar](repeating: 0, count: 4096)
        let count = proc_pidpath(pid, &path, 4096)
        guard count > 0 else { return nil }
        let full = String(decoding: path.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return (Self(pid: pid, seconds: b.pbi_start_tvsec, micros: b.pbi_start_tvusec, executable: full), b.pbi_status)
    }
    var state: UInt32? {
        guard let (now, status) = Self.read(pid), now == self else { return nil }
        return status
    }
    func resume() -> Bool {
        guard state != nil else { return true }
        return kill(pid, SIGCONT) == 0 || errno == ESRCH
    }
}
enum PauseRescue {
    // The helper has no stop operation. EOF on the parent pipe also covers an unexpected exit.
    static func run() {
        guard getppid() > 1 else { return }
        var parentPath = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(getppid(), &parentPath, 4096)
        guard n > 0,
            String(decoding: parentPath.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                == Bundle.main.executableURL?.path
        else { return }
        FileHandle.standardOutput.write(Data([1]))
        var held = Set<PauseIdentity>()
        while let line = readLine() {
            if line == "done" { break }
            guard let command = line.first, let bytes = Data(base64Encoded: String(line.dropFirst())),
                let identity = try? JSONDecoder().decode(PauseIdentity.self, from: bytes)
            else { continue }
            if command == "+" { held.insert(identity) }
            if command == "-" { held.remove(identity) }
        }
        for item in held { _ = item.resume() }
    }
}
@MainActor final class PauseKeeper {
    private let guardProcess = Process()
    private let pipe = Pipe()
    private(set) var paused = Set<PauseIdentity>()
    var running: Bool { guardProcess.isRunning }
    func start(onExit: @escaping @MainActor @Sendable () -> Void) throws {
        guard !testing, let url = Bundle.main.executableURL else { throw LabFailure("Недоступен контроль паузы.") }
        guardProcess.executableURL = url
        guardProcess.arguments = ["--game-rescue"]
        guardProcess.standardInput = pipe
        let ready = Pipe(); guardProcess.standardOutput = ready
        guardProcess.standardError = FileHandle.nullDevice
        guardProcess.terminationHandler = { _ in Task { @MainActor in onExit() } }
        guard fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw LabFailure("Канал паузы недоступен.")
        }
        try guardProcess.run()
        var poller = pollfd(fd: ready.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&poller, 1, 1000) > 0, try ready.fileHandleForReading.read(upToCount: 1) == Data([1]) else {
            finish(); throw LabFailure("Контроль паузы не запущен.")
        }
    }
    private func send(_ op: String, _ task: PauseIdentity) -> Bool {
        do {
            let code = try JSONEncoder().encode(task).base64EncodedString()
            try pipe.fileHandleForWriting.write(contentsOf: Data((op + code + "\n").utf8))
            return true
        } catch { return false }
    }
    func pause(_ task: PauseIdentity) -> Bool {
        guard !testing, running, !paused.contains(task), let state = task.state, state != 4, send("+", task) else {
            return false
        }
        guard running, let fresh = task.state, fresh != 4, kill(task.pid, SIGSTOP) == 0 else {
            _ = send("-", task); return false
        }
        paused.insert(task)
        return true
    }
    func release(_ task: PauseIdentity) {
        guard paused.contains(task), task.resume() else { return }
        paused.remove(task); _ = send("-", task)
    }
    func finish() {
        for task in paused { release(task) }
        try? pipe.fileHandleForWriting.close()
    }
}
struct BackgroundLine: Identifiable, Sendable {
    let id: pid_t
    var identity: PauseIdentity?
    let path: String
    let name: String
    let ram: Int64
    let cpu: Double
    var owner: String? { GameMemory.group(path) }
    static func snapshot() -> [Self] {
        let stats = ProcessSample.read()
        return stats.compactMap { stat in
            guard let pid = pid_t(exactly: stat.id), pid > 0 else { return nil }
            let info = PauseIdentity.read(pid)
            let path = info?.0.executable ?? stat.ownerURL?.path ?? ""
            return Self(
                id: pid, identity: info?.1 == 4 ? nil : info?.0, path: path, name: stat.name, ram: stat.memory,
                cpu: stat.cpu)
        }.sorted { $0.ram > $1.ram }
    }
    static func liveTasks(paths: Set<String>, discover: Bool = false) -> [PauseIdentity] {
        guard discover || !paths.isEmpty else { return [] }
        var pids = [pid_t](repeating: 0, count: 32768)
        let size = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        var result = [PauseIdentity]()
        var buffer = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(max(0, Int(size))) where pid > 1 {
            let n = proc_pidpath(pid, &buffer, 4096)
            guard n > 0 else { continue }
            let path = String(decoding: buffer.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let extra =
                discover && (path.hasPrefix("/Applications/") || path.hasPrefix("/Users/"))
                && path.contains(".app/Contents/Frameworks/") && path.contains(" Helper")
            guard extra || paths.contains(where: { path.hasPrefix($0 + "/Contents/") }),
                let (item, status) = PauseIdentity.read(pid), status != 4, item.executable == path
            else { continue }
            result.append(item)
        }
        return result
    }
}
struct PausePlan: Codable, Sendable {
    var apps: [GameTarget] = []
    var helpers: [String: GameTarget] = [:]
    var game: GameTarget?
    // Older, explicitly configured lists retain their scope. An empty profile means one-click selection.
    var useAutomatic: Bool?
    var automatic: Bool { useAutomatic ?? (apps.isEmpty && helpers.isEmpty) }
    var enabled: Bool { automatic || !apps.isEmpty || !helpers.isEmpty }
    static let candidates: Set<String> = [
        "com.google.chrome", "com.google.chrome.canary", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "app.zen-browser.zen", "company.thebrowser.browser", "com.brave.browser", "com.microsoft.edgemac",
        "com.operasoftware.opera", "com.vivaldi.vivaldi", "com.duckduckgo.macos.browser", "com.yandex.browser",
        "ru.keepcoder.telegram", "org.telegram.desktop", "com.tdesktop.telegram", "com.tinyspeck.slackmacgap",
        "net.whatsapp.whatsapp", "com.facebook.archon", "com.openai.chat", "com.openai.sky.app",
        "com.anthropic.claudefordesktop", "com.microsoft.outlook", "com.readdle.smartemail-macos",
        "org.mozilla.thunderbird",
        "com.spotify.client", "com.colliderli.iina", "org.videolan.vlc", "notion.id", "md.obsidian",
        "com.figma.desktop", "com.linear", "com.todoist.mac.todoist", "com.culturedcode.thingsmac",
        "com.readwise.reader", "com.reederapp.5.mac", "com.tapbots.ivory", "com.getpocket.pocket-mac",
    ]
    static func canSelect(_ row: GameRow, game: GameTarget?, audio: Set<String>) -> Bool {
        let target = row.target
        return row.allowed && target.path != game?.path && target.bundle != game?.bundle && !audio.contains(target.path)
            && candidates.contains(target.bundle.lowercased())
    }
    func resolved(rows: [GameRow], audio: Set<String>) -> Self {
        guard automatic else { return self }
        return Self(
            apps: rows.filter { Self.canSelect($0, game: game, audio: audio) }.map(\.target), game: game,
            useAutomatic: false)
    }
    func applies(_ task: PauseIdentity, allowed: Set<String>, ignored: Set<String>) -> Bool {
        guard let owner = GameMemory.group(task.executable), owner != game?.path, allowed.contains(owner),
            !ignored.contains(owner), task.executable.hasPrefix(owner + "/Contents/"), !task.executable.contains("/../")
        else { return false }
        let key = task.executable.lowercased()
        if [
            "crashpad", "/xpcservices/", ".appex/", ".systemextension/", "/plugins/", "tunnel", "wireguard", "/proxy",
            "/loginitems/", "sparkle.framework", "/updater", "/security", "password",
            "/vpn", "/installer", "/uninstall", "/privilegedhelpertools/",
        ].contains(where: key.contains) {
            return false
        }
        return apps.contains { $0.path == owner } || helpers[task.executable]?.path == owner
    }
}

// Read Core Audio activity flags only. No tap, recording or device changes.
enum GameAudio {
    static func activeOwners() -> Set<String>? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var length: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &length) == noErr, length % 4 == 0 else {
            return nil
        }
        if length == 0 { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(length / 4))
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &length, &objects) == noErr else { return nil }
        var result = Set<String>()
        for object in objects.prefix(Int(length / 4)) {
            func read(_ selector: AudioObjectPropertySelector) -> UInt32? {
                var key = AudioObjectPropertyAddress(
                    mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain)
                var value: UInt32 = 0, size: UInt32 = 4
                guard AudioObjectGetPropertyData(object, &key, 0, nil, &size, &value) == noErr else { return nil }
                return value
            }
            guard let active = read(kAudioProcessPropertyIsRunning) else { return nil }
            guard active != 0 else { continue }
            guard let raw = read(kAudioProcessPropertyPID), let pid = pid_t(exactly: raw) else { return nil }
            if let (identity, _) = PauseIdentity.read(pid), let path = GameMemory.group(identity.executable) {
                result.insert(path)
            }
        }
        return result
    }
}
