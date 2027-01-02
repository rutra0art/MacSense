import UniformTypeIdentifiers
import AppKit
import SwiftUI
import Darwin

struct GameMemory: Sendable {
    var used: Double?
    var wired: Int64 = 0
    var compressed: Int64 = 0
    var cache: Int64 = 0
    var swap: Int64?
    var pressure: Int32 = 0
    var apps: [String: Int64] = [:]
    var pressureLabel: String {
        switch pressure {
        case 1: "Нормальное";
        case 2: "Повышенное";
        case 4: "Высокое";
        default: "Нет данных"
        }
    }
    static func group(_ full: String) -> String? {
        guard full.first == "/", let mark = full.range(of: ".app/") else { return nil }
        return String(full[..<full.index(before: mark.upperBound)])
    }
    static func read(processes: Bool = false) -> Self {
        var result = Self()
        result.used = memInUse()
        var v = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout.size(ofValue: v) / 4)
        let rc = withUnsafeMutablePointer(to: &v) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n)
            }
        }
        if rc == KERN_SUCCESS {
            let page = Int64(getpagesize())
            result.wired = Int64(v.wire_count) * page
            result.compressed = Int64(v.compressor_page_count) * page
            result.cache = Int64(v.external_page_count) * page
        }
        var bytes = MemoryLayout<Int32>.size
        _ = sysctlbyname("kern.memorystatus_vm_pressure_level", &result.pressure, &bytes, nil, 0)
        var swap = xsw_usage()
        bytes = MemoryLayout.size(ofValue: swap)
        if sysctlbyname("vm.swapusage", &swap, &bytes, nil, 0) == 0 { result.swap = Int64(clamping: swap.xsu_used) }
        guard processes else { return result }
        var pids = [pid_t](repeating: 0, count: 32768)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        var buffer = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(max(0, Int(count))) where pid > 1 {
            let len = proc_pidpath(pid, &buffer, 4096)
            guard len > 0,
                let path = group(String(decoding: buffer.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self))
            else { continue }
            var info = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &info) { p in
                p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                }
            }
            if status == 0 { result.apps[path, default: 0] += Int64(clamping: info.ri_phys_footprint) }
        }
        return result
    }
}
struct GameTarget: Codable, Identifiable, Hashable, Sendable {
    let path: String
    let bundle: String
    let name: String
    var id: String { bundle + "\n" + path }
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var installed: Bool {
        url.path == url.standardizedFileURL.resolvingSymlinksInPath().path && InstalledProgram.identifier(url) == bundle
    }
    func blocked(category: String?, front: Bool) -> String? {
        let key = bundle.lowercased()
        if front { return "На переднем плане" }
        if bundle == "local.macsense.desktop" { return "Управляет режимом" }
        if key.hasPrefix("com.apple.") || key.hasPrefix("com.apple.system") || path.hasPrefix("/System/Library/")
            || path.contains("/Contents/") || !path.hasSuffix(".app") || bundle.isEmpty
        {
            return "Служба macOS"
        }
        let locations = [
            "/Applications/", "/System/Applications/",
            FileManager.default.homeDirectoryForCurrentUser.path + "/Applications/",
        ]
        guard locations.contains(where: { path.hasPrefix($0) }) else { return "Вне папки программ" }
        if FileManager.default.fileExists(atPath: path + "/Contents/Library/SystemExtensions") {
            return "Системное расширение"
        }
        if let plugins = try? FileManager.default.contentsOfDirectory(atPath: path + "/Contents/PlugIns"),
            plugins.contains(where: { $0.lowercased().contains("tunnel") || $0.lowercased().contains("vpn") })
        {
            return "Сетевая служба"
        }
        if category?.lowercased().contains("game") == true
            || [
                "steam", "battle.net", "blizzard", "epicgames", "riotgames", "minecraft", "roblox", "gog.galaxy",
                "gamecenter", "geforcenow", "playcover", "launcher", "crossover", "wine", "whisky",
            ].contains(where: key.contains)
        {
            return "Игра или лаунчер"
        }
        if [
            "su.ffg.happ", "tunnel", "proxy", "clash", "sing-box", "v2ray", "vpn", "wireguard", "tailscale",
            "1password", "bitwarden", "keychain", "passwords", "remote", "anydesk",
            "teamviewer", "screensharing", "security", "antivirus", "little-snitch", "firewall", "karabiner", "logi.",
            "driver", "displaylink", "terminal", "iterm", "parallels", "vmware", "docker", "utmapp", "dropbox",
            "onedrive", "googledrive",
        ].contains(where: key.contains) {
            return "Защищено"
        }
        return nil
    }
}
struct GameRow: Identifiable {
    let target: GameTarget
    let pid: pid_t
    let launch: Date?
    let reason: String?
    var id: String { target.id }
    var accessory = false
    var allowed: Bool { reason == nil && launch != nil }
}

@MainActor final class GameSession: ObservableObject {
    @Published var showing = false
    @Published var active = false
    @Published var measuring = false
    @Published var message = ""
    @Published var rows = [GameRow]()
    @Published var memory = GameMemory()
    @Published var extraOwners = [String: GameTarget]()
    @Published var processes = [BackgroundLine]()
    @Published var profile: PausePlan?
    @Published var choosing = false
    @Published var autoSession = false
    @Published var stopped = Set<pid_t>()
    private let configKey = "gaming.pause.plan.v2"
    private var keeper: PauseKeeper?
    private var loop: Task<Void, Never>?
    private var ignored = Set<String>()
    private var automatic = false
    private var observers = [NSObjectProtocol]()

    var button: String { active ? "Выключить режим" : "Игровой режим" }
    init() {
        if !testing, let data = UserDefaults.standard.data(forKey: configKey) {
            profile = try? JSONDecoder().decode(PausePlan.self, from: data)
        }
    }
    static func current() -> [GameRow] {
        let workspace = NSWorkspace.shared
        let apps = workspace.runningApplications.filter { !$0.isTerminated && $0.activationPolicy != .prohibited }
        var seen = Set<String>()
        let groups = Dictionary(grouping: apps, by: { $0.bundleIdentifier ?? "" })
        var answer = [GameRow]()
        for item in apps {
            guard let url = item.bundleURL, let bundle = item.bundleIdentifier, url.pathExtension == "app",
                !url.path.contains("/Contents/"), !url.path.hasPrefix("/System/Library/"),
                seen.insert(url.path).inserted
            else { continue }
            let target = GameTarget(
                path: url.path, bundle: bundle,
                name: item.localizedName ?? url.deletingPathExtension().lastPathComponent)
            let category = Bundle(url: url)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
            var reason = target.blocked(
                category: category, front: item.isActive || workspace.frontmostApplication == item)
            if reason == nil && !target.installed { reason = "Не проверено" }
            if item.processIdentifier == getpid() {
                reason = "MacSense"
            } else if !item.isFinishedLaunching || item.launchDate == nil || groups[bundle]?.count != 1 {
                reason = "Запуск или несколько копий"
            }
            let accessory = item.activationPolicy == .accessory
            if accessory
                && (bundle.hasPrefix("com.apple.") || bundle.lowercased().contains("helper")
                    || !url.path.hasPrefix("/Applications/")
                        && !url.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/Applications/"))
            {
                reason = "Фоновая служба"
            }
            answer.append(
                GameRow(
                    target: target, pid: item.processIdentifier, launch: item.launchDate, reason: reason,
                    accessory: accessory))
        }
        return answer
    }

    static func backgroundOwner(_ path: String) -> GameTarget? {
        guard
            path.hasPrefix("/Applications/")
                || path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/Applications/")
        else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard let id = InstalledProgram.identifier(url) else { return nil }
        let owner = GameTarget(path: path, bundle: id, name: url.deletingPathExtension().lastPathComponent)
        let category = Bundle(url: url)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
        guard owner.installed,
            owner.blocked(category: category, front: NSWorkspace.shared.frontmostApplication?.bundleURL == url) == nil
        else { return nil }
        return owner
    }
    func refresh() {
        guard !testing, !measuring else { return }
        measuring = true
        Task {
            let (data, lines) = await Task.detached(priority: .utility) {
                (GameMemory.read(processes: true), BackgroundLine.snapshot())
            }.value
            rows = Self.current().sorted { (data.apps[$0.target.path] ?? 0) > (data.apps[$1.target.path] ?? 0) }
            let main = Set(rows.filter { !$0.accessory }.map(\.pid))
            let absent = Set(lines.compactMap(\.owner)).subtracting(rows.map(\.target.path))
            extraOwners = [:]
            for path in absent { extraOwners[path] = Self.backgroundOwner(path) }
            let eligible = Set(rows.filter(\.allowed).map(\.target.path)).union(extraOwners.keys)
            processes = lines.filter { !main.contains($0.id) }.sorted {
                let a = eligible.contains($0.owner ?? ""), b = eligible.contains($1.owner ?? "")
                return a == b ? $0.ram > $1.ram : a
            }
            memory = data; measuring = false
        }
    }
    func attach(_ h: Hub) {
        guard !testing, observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for event in [
            NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification, NSWorkspace.willSleepNotification,
        ] {
            observers.append(
                center.addObserver(forName: event, object: nil, queue: .main) { [weak self, weak h] note in
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    let path = app?.bundleURL?.path
                    Task { @MainActor in
                        guard let self, let h else { return }
                        if event == NSWorkspace.willSleepNotification { self.end(h); return }
                        guard let path else { return }
                        if event == NSWorkspace.didActivateApplicationNotification, let session = self.keeper {
                            self.releaseGroup(path, session)
                        }
                        if path == self.profile?.game?.path {
                            if event == NSWorkspace.didLaunchApplicationNotification {
                                if self.active { self.automatic = true } else { self.autoStart(h) }
                            }
                            if event == NSWorkspace.didTerminateApplicationNotification && self.automatic {
                                self.end(h)
                            }
                        }
                    }
                })
        }
        autoStart(h)
    }
    func autoStart(_ h: Hub) {
        guard !active, let profile, profile.enabled, let game = profile.game,
            NSRunningApplication.runningApplications(withBundleIdentifier: game.bundle).contains(where: {
                $0.bundleURL?.path == game.path && !$0.isTerminated
            })
        else { return }
        begin(h, profile, auto: true)
    }
    func save(_ plan: PausePlan) {
        guard !testing, !active else { return }
        profile = plan; message = ""
        UserDefaults.standard.set(try? JSONEncoder().encode(plan), forKey: configKey)
    }
    func toggle(_ h: Hub) {
        guard !testing else { return }
        if active { end(h); return }
        var instant = profile ?? PausePlan()
        instant.useAutomatic = true
        begin(h, instant, persist: false)
    }
    func begin(_ h: Hub, _ plan: PausePlan, auto: Bool = false, persist: Bool = true) {
        guard !testing, !active else { return }
        if persist { save(plan) }; message = ""; showing = false
        let session = PauseKeeper()
        do {
            try session.start { [weak self, weak h, weak session] in
                guard let self, let h, let session, self.keeper === session else { return }
                self.end(h); self.message = "Пауза отменена из-за сбоя контроля."
            }
        } catch { message = "Не удалось защитить сеанс. Пауза отменена."; return }
        keeper = session; automatic = auto; autoSession = plan.automatic; choosing = true; ignored = []; active = true
        h.tracker.pause(); h.power.clearInterval(); h.skipInterval = true
        h.watch.stop(); h.schedule(); MacSenseApp.instance?.refreshStatus()
        loop = Task { [weak self, weak h] in
            while !Task.isCancelled, let self, let h, self.keeper === session {
                await self.pass(plan, session)
                if self.keeper === session && !session.running { self.end(h); return }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
    private func releaseGroup(_ path: String, _ session: PauseKeeper) {
        let group = GameMemory.group(path + "/") ?? path
        let held = session.paused.filter { GameMemory.group($0.executable) == group }
        if autoSession || !held.isEmpty || profile?.apps.contains(where: { $0.path == group }) == true
            || profile?.helpers.values.contains(where: { $0.path == group }) == true
        {
            ignored.insert(group)
            for item in held { session.release(item) }
            stopped = Set(session.paused.map(\.pid))
        }
    }
    private func pass(_ request: PausePlan, _ session: PauseKeeper) async {
        let audio = await Task.detached(priority: .utility) {
            request.automatic ? GameAudio.activeOwners() : Set<String>()
        }.value
        guard keeper === session, !Task.isCancelled else { return }
        let currentRows = Self.current()
        var plan = request.resolved(rows: audio == nil ? [] : currentRows, audio: audio ?? [])
        let targets = Set((plan.apps + Array(plan.helpers.values)).map(\.id))
        var valid = Set(currentRows.filter { $0.allowed && targets.contains($0.target.id) }.map(\.target.path))
        for owner in Set(plan.helpers.values)
        where !currentRows.contains(where: { $0.target.path == owner.path })
            && Self.backgroundOwner(owner.path) == owner
        { valid.insert(owner.path) }
        let initial = valid.subtracting(ignored)
        let tasks = await Task.detached(priority: .utility) {
            BackgroundLine.liveTasks(paths: initial, discover: request.automatic && audio != nil)
        }.value
        guard keeper === session, !Task.isCancelled else { return }
        // Browser renderers sometimes outlive the window and its NSRunningApplication.
        if request.automatic, let audio {
            let registered = Set(currentRows.map(\.target.path))
            let extras = Set((tasks + Array(session.paused)).compactMap { GameMemory.group($0.executable) })
                .subtracting(registered).subtracting(ignored)
            for path in extras where !audio.contains(path) {
                guard let owner = Self.backgroundOwner(path), owner.path != request.game?.path,
                    owner.bundle != request.game?.bundle, PausePlan.candidates.contains(owner.bundle.lowercased())
                else { continue }
                valid.insert(path)
                for item in tasks + Array(session.paused)
                where GameMemory.group(item.executable) == path && item.executable.contains(".app/Contents/Frameworks/")
                    && item.executable.contains(" Helper")
                { plan.helpers[item.executable] = owner }
            }
        }
        let paths = valid.subtracting(ignored)
        if let front = NSWorkspace.shared.frontmostApplication?.bundleURL?.path, paths.contains(front) {
            ignored.insert(front)
        }
        if request.automatic {
            let latest = Self.current()
            for row in currentRows where paths.contains(row.target.path) {
                if !latest.contains(where: {
                    $0.allowed && $0.id == row.id && $0.pid == row.pid && $0.launch == row.launch
                }) {
                    ignored.insert(row.target.path)
                }
            }
        }
        for item in session.paused where item.state != 4 || !plan.applies(item, allowed: paths, ignored: ignored) {
            session.release(item)
        }
        for item in tasks where plan.applies(item, allowed: paths, ignored: ignored) {
            if NSWorkspace.shared.frontmostApplication?.bundleURL?.path != GameMemory.group(item.executable) {
                _ = session.pause(item)
            }
        }
        let current = Set(session.paused.map(\.pid))
        if current != stopped { stopped = current }
        if choosing { choosing = false }
        let notice =
            audio == nil
            ? "Проверка звука недоступна. Повторю автоматически."
            : current.isEmpty && !tasks.isEmpty
                && tasks.contains(where: { plan.applies($0, allowed: paths, ignored: ignored) })
                ? "macOS не разрешила паузу. Повторю автоматически." : ""
        if message != notice { message = notice }
    }
    func shutdown() {
        loop?.cancel(); loop = nil
        keeper?.finish(); keeper = nil; active = false; stopped = []; automatic = false; autoSession = false;
        choosing = false; message = ""
    }
    func end(_ h: Hub) {
        guard active else { return }
        shutdown()
        h.tracker.pause(); h.power.clearInterval(); h.skipInterval = true
        h.watch.resume(); h.schedule(); h.update(); MacSenseApp.instance?.refreshStatus()
    }
}

struct GamingBar: View {
    let h: Hub
    @ObservedObject var game: GameSession
    var body: some View {
        HStack(spacing: 12) {
            Act(game.button, "gamecontroller.fill", true) { game.toggle(h) }
                .accessibilityIdentifier("gaming.toggle")

            VStack(alignment: .leading, spacing: 3) {
                if game.active { Text("Игровой режим включён").foregroundStyle(Color.healthy).font(.headline) }
                if !game.message.isEmpty {
                    Hint(game.message)
                } else if game.active {
                    Hint(
                        game.choosing
                            ? "Проверяю фоновые задачи…"
                            : game.stopped.isEmpty
                                ? "Подходящих задач пока нет. Слежу за новыми."
                                : "Процессов на паузе • \(game.stopped.count)")
                } else {
                    Hint("Автопауза фоновых задач в один клик. Повторное нажатие вернёт их к работе.")
                }
            }
            Spacer()
            Button(game.active ? "Что на паузе" : "Параметры") { game.showing = true }
        }.padding(13).background(Color.surface, in: .rect(cornerRadius: 14))
    }
}
struct GamingSheet: View {
    let h: Hub
    @ObservedObject var game: GameSession
    @State private var draft: PausePlan
    @State private var query = ""
    @State private var tab: Int
    @Environment(\.dismiss) var dismiss
    init(h: Hub, game: GameSession, tab: Int = 0) {
        self.h = h; self.game = game; var initial = game.profile ?? PausePlan()
        if game.active { initial.useAutomatic = game.autoSession }
        _draft = State(initialValue: initial);
        _tab = State(initialValue: tab)
    }
    var data: GameMemory { game.memory }
    func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url, let id = InstalledProgram.identifier(url) else { return }
        let selected = GameTarget(path: url.path, bundle: id, name: url.deletingPathExtension().lastPathComponent)
        draft.game = selected; select(selected, false)
    }
    func select(_ target: GameTarget, _ on: Bool) {
        draft.apps.removeAll { $0.path == target.path }
        draft.helpers = draft.helpers.filter { $0.value.path != target.path }
        if on { draft.apps.append(target) }
    }
    func stat(_ heading: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(heading).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1)
                .minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Image(systemName: "gamecontroller.fill").foregroundStyle(Color.accentMS).font(.title)
                Text("Игровой режим").font(.title2.bold())
                Spacer()
                if game.measuring { ProgressView().controlSize(.small) }
                Button("Обновить") { game.refresh() }.disabled(game.measuring)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("ОЗУ • " + (data.used.map { num($0) + " из " + num(h.ram, 0) + " ГБ" } ?? dash)).font(
                        .headline)
                    Spacer()
                    Text("Давление на память • " + data.pressureLabel).foregroundStyle(
                        data.pressure == 1 ? Color.healthy : Color.secondary)
                }
                ProgressView(value: min(1, max(0, (data.used ?? 0) / max(1, h.ram)))).tint(Color.accentMS)
                HStack {
                    stat("Закреплено", bytes(data.wired)); stat("Сжато", bytes(data.compressed))
                    stat("Файловые страницы", bytes(data.cache)); stat("Подкачка на SSD", data.swap.map(bytes) ?? dash)
                }

            }.padding(12).background(Color.surface, in: .rect(cornerRadius: 14))
            HStack {
                Picker("", selection: Binding(get: { draft.automatic }, set: { draft.useAutomatic = $0 })) {
                    Text("Авто").tag(true)
                    Text("Вручную").tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 145)
                Button("Выбрать игру…") { pick() }
                if let trigger = draft.game {
                    Text("Автоматически с запуском и до выхода из " + trigger.name).lineLimit(1)
                    Button {
                        draft.game = nil
                    } label: {
                        Image(systemName: "xmark.circle")
                    }.buttonStyle(.plain)
                } else {
                    Hint("Игра не обязательна")
                }
                Spacer()
                if !draft.automatic {
                    Button("Сбросить выбор") {
                        draft.apps = []; draft.helpers = [:]
                    }
                }
            }.disabled(game.active)
            HStack {
                Picker("", selection: $tab) {
                    Text("Программы (\(game.rows.count))").tag(0)
                    Text("Фоновые процессы (\(game.processes.count))").tag(1)
                }.labelsHidden().pickerStyle(.segmented)
                TextField("Имя или PID", text: $query).textFieldStyle(.roundedBorder).frame(width: 156)
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    if tab == 0 {
                        ForEach(
                            game.rows.filter { matches($0.target.name, $0.pid) }.sorted {
                                game.stopped.contains($0.pid) && !game.stopped.contains($1.pid)
                            }
                        ) { row in
                            let target = row.target
                            let reason = draft.game?.path == target.path ? "Игра" : row.reason
                            HStack {
                                if !draft.automatic {
                                    Toggle(
                                        "",
                                        isOn: Binding(get: { draft.apps.contains(target) }, set: { select(target, $0) })
                                    ).labelsHidden().disabled(reason != nil && !draft.apps.contains(target))
                                }
                                NativeBadge(url: target.url, size: 24)
                                Text(target.name).lineLimit(1)
                                Spacer()
                                Text(
                                    game.stopped.contains(row.pid)
                                        ? "На паузе"
                                        : reason
                                            ?? (draft.automatic
                                                ? (game.active
                                                    ? "Работает"
                                                    : PausePlan.canSelect(row, game: draft.game, audio: [])
                                                        ? "Автопроверка" : "Пропустить")
                                                : row.accessory ? "В строке меню" : "")
                                ).foregroundStyle(.secondary)
                                Text(data.apps[target.path].map(bytes) ?? dash).monospacedDigit().frame(
                                    width: 96, alignment: .trailing)
                            }.frame(minHeight: 30)
                        }
                    } else {
                        ForEach(
                            game.processes.filter { matches($0.name + " " + ($0.owner ?? ""), $0.id) }.sorted {
                                game.stopped.contains($0.id) && !game.stopped.contains($1.id)
                            }
                        ) { task in
                            processRow(task)
                        }
                    }
                }.padding(4).toggleStyle(.checkbox).disabled(game.active)
            }.frame(maxHeight: .infinity)
            Divider()
            Hint(
                draft.automatic
                    ? "MacSense сам выбирает знакомые фоновые приложения и их процессы. Игры, службы macOS и приложения с активным звуком продолжают работать. Загрузки могут прерваться. Память остаётся занятой."
                    : "Ручной список применяется здесь и при запуске выбранной игры. Основная кнопка всегда использует автоподбор. Пауза может прервать загрузки и звонки."
            )
            HStack {
                if game.active {
                    Text("На паузе • \(game.stopped.count)")
                    Spacer()
                    Button("Готово") { dismiss() }
                    Act("Выключить режим", "power", true) {
                        dismiss(); game.end(h)
                    }
                } else {
                    Text(draft.automatic ? "Автоподбор" : "Выбрано • \(draft.apps.count + draft.helpers.count)")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Отмена") { dismiss() }
                    Button("Сохранить") {
                        game.save(draft); dismiss(); game.autoStart(h)
                    }
                    Act("Включить сейчас", "pause.fill", true) {
                        dismiss(); game.begin(h, draft)
                    }
                    .disabled(!draft.enabled)
                }
            }
        }.padding(20).frame(width: 680, height: 610).onAppear { game.refresh() }
    }
    func matches(_ name: String, _ pid: pid_t) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || String(pid).contains(query)
    }
    func processRow(_ task: BackgroundLine) -> some View {
        let row = game.rows.first { $0.target.path == task.owner }
        let owner = row?.target ?? game.extraOwners[task.owner ?? ""]
        let group = draft.apps.contains { $0.path == task.owner }
        let checked = draft.helpers[task.path] != nil
        let safe: Bool = {
            guard let owner, row?.allowed != false, let identity = task.identity else { return false }
            return PausePlan(apps: [owner], game: draft.game).applies(identity, allowed: [owner.path], ignored: [])
        }()
        return HStack {
            if !draft.automatic {
                Toggle(
                    "",
                    isOn: Binding(
                        get: { checked || (group && safe) }, set: { draft.helpers[task.path] = $0 ? owner : nil })
                ).labelsHidden().disabled(group || (!safe && !checked))
            }
            VStack(alignment: .leading) {
                Text(task.name).lineLimit(1).help(task.path)
                Text("PID \(task.id) • " + (owner?.name ?? "Служба или отдельный процесс")).font(.caption)
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(
                game.stopped.contains(task.id)
                    ? "На паузе"
                    : draft.automatic
                        ? row?.reason ?? "Работает"
                        : safe ? (group ? "С программой" : "") : row?.reason ?? "Только просмотр"
            ).font(.caption).foregroundStyle(.secondary)
            Text(num(task.cpu) + "% CPU").frame(width: 92, alignment: .trailing)
            Text(bytes(task.ram)).frame(width: 92, alignment: .trailing)
        }.monospacedDigit()
    }
}
struct GamingPresenter: View {
    let h: Hub
    @ObservedObject var game: GameSession
    var body: some View { Color.clear.sheet(isPresented: $game.showing) { GamingSheet(h: h, game: game) } }
}
