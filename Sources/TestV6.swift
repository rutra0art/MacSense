import AppKit

@MainActor func verifyV6(_ h: Hub, _ base: URL, _ expect: (Bool, String) -> Void) async {
    guard testing else { return }
    let sensors: [String: Double] = [
        "Te05": 50, "Tp01": 70, "Te0H": .nan, "Tm0B": 44, "TB1T": 31, "TB0T": 33, "TH0x": 40, "TH0T": 38,
    ]
    let t = Thermals.collect(chip: "Apple M4") { sensors[$0] }
    expect(
        t.cpu == 60 && t.cpuSensors == 2 && t.memorySensor == "Tm0B" && t.memory == 44,
        "mean processor and separate memory area temperature")
    expect(t.battery == 33 && t.drive == 40 && t.gpu == nil, "battery and drive peaks, no invented GPU reading")
    expect(
        Thermals.collect(chip: "unavailable") { _ in nil } == Thermals() && Thermals.valid(-5) == nil
            && Thermals.valid(.infinity) == nil, "unknown or implausible temperatures omitted")
    if let baseMode = CGDisplayCopyDisplayMode(CGMainDisplayID()).map(PanelMode.init) {
        let size = ScaleInput.parse(baseMode.dimensions, base: baseMode)
        expect(
            size?.match([baseMode], base: baseMode) == baseMode && size?.exact(baseMode) == true,
            "manual scale finds a supported resolution")
        let decimal = ScaleInput.parse(" 112,5 % ", base: baseMode)
        expect(
            decimal?.percent == 112.5 && decimal?.exact(baseMode) == false
                && decimal?.match([baseMode], base: baseMode) == baseMode, "unspecified scale shows a nearest match")
        expect(
            ScaleInput.parse("1710х1112", base: baseMode)?.width == 1710
                && ScaleInput.parse("100", base: baseMode)?.exact(baseMode) == true,
            "scale input in Russian or numeric form")
        expect(
            ["", "20%", "0", "inf", "100x", "-900x456", "650%"].allSatisfy {
                ScaleInput.parse($0, base: baseMode) == nil
            }, "reject malformed or excessive scales")
    } else {
        expect(false, "active display for scale test")
    }
    let line: Substring =
        "123 1 S 31.7 3072 Thu Dec 31 17:20:00 2026 /Applications/Example Name.app/Contents/MacOS/Sample"
    if var a = ProcessSample.decode(line), let started = a.started, let url = a.ownerURL {
        expect(
            a.name == "Sample" && a.cpu == 31.7 && a.memory == 3_145_728 && url.lastPathComponent == "Example Name.app",
            "process CPU, RSS bytes, owner path with spaces")
        var b = TaskStat(
            id: 110, name: "Child", cpu: 0, memory: 5_100_000, parent: a.id, started: started.addingTimeInterval(10),
            state: "R")
        let unknown = TaskStat(id: 303, name: "Alpha", cpu: 2, memory: 40)
        let rows = [a, unknown, b]
        expect(
            ProcessOrder.cpu.ordered(rows, descending: true).map(\.id) == [123, 303, 110]
                && ProcessOrder.memory.ordered(rows, descending: false).map(\.id) == [303, 123, 110],
            "sort CPU and exact memory")
        expect(
            ProcessOrder.time.ordered(rows, descending: true).map(\.id) == [110, 123, 303]
                && ProcessOrder.time.ordered(rows, descending: false).map(\.id) == [123, 110, 303],
            "newest and oldest process first, undated last")
        expect(
            ProcessOrder.pid.ordered(rows, descending: true).first?.id == 303
                && ProcessOrder.name.ordered(rows, descending: false).first?.name == "Alpha", "PID and name sorting")
        expect(
            ProcessScope.recent.includes(a, now: started.addingTimeInterval(895))
                && !ProcessScope.recent.includes(a, now: started.addingTimeInterval(901))
                && ProcessScope.busy.includes(b, now: started), "active and recent process filters")
        var diary = Diary()
        diary.processLists = [ProcessList(name: "Мои задачи", members: [a.name, b.name])]
        let saved = try? JSONDecoder().decode(Diary.self, from: JSONEncoder().encode(diary))
        expect(
            saved?.processLists?.first?.members == [a.name, b.name]
                && saved?.processLists?.first?.id == diary.processLists?.first?.id,
            "saved process names survive journal reload")
        let meter = AppPowerMeter()
        a.energy = 100; b.energy = 50
        let first = [a, b]
        meter.add(first, date: started, battery: true, history: true)
        expect(meter.instant.isEmpty, "power needs two measurements")
        a.energy = 2_400_000_100; b.energy = 1_200_000_050
        meter.add([a, b], date: started.addingTimeInterval(10), battery: true, history: true)
        expect(
            meter.instant.count == 1 && meter.instant.first?.url == url && meter.instant.first?.mW(meter.span) == 360
                && meter.daily.first?.mWh == 1, "aggregate child power, mW and mWh units")
        var reused = a; reused.token = 999
        expect(
            PowerInterval.changes(first, [reused]).isEmpty && PowerInterval.changes([a, b], first).isEmpty,
            "PID reuse and counter resets ignored")
        a.energy = 4_000_000_000
        meter.add([a, b], date: started.addingTimeInterval(20), battery: false, history: true)
        expect(meter.instant.isEmpty && meter.duration == 10, "exclude charging transitions")
        a.energy = 5_000_000_000
        meter.add([a, b], date: started.addingTimeInterval(30), battery: false, history: true)
        expect(
            meter.instant.first?.mW(meter.span) == 100 && meter.daily.first?.mWh == 1 && meter.duration == 10,
            "AC power visible but outside battery totals")
        meter.add([a, b], date: started.addingTimeInterval(day + 11), battery: true, history: true)
        expect(
            meter.daily.isEmpty && meter.duration == 0 && meter.instant.isEmpty,
            "expire old measurements and skip sleep")
        a.energy = 6_000_000_000
        meter.add([a, b], date: started.addingTimeInterval(day + 21), battery: true, history: false)
        expect(!meter.instant.isEmpty && meter.daily.isEmpty && meter.duration == 0, "no energy history when disabled")
    } else {
        expect(false, "read process fixture")
    }
    expect(ProcessSample.decode("broken") == nil, "discard incomplete process lines")
    let raw = """
        ,bytes_in,bytes_out,
        App.140,99999,333,
        Old.12,2233,122,
        ,bytes_in,bytes_out,
        App.140,2048,1024,
        Idle.192,0,0,
        """
    let tunnel = Consumer(id: "tunnel", name: "VPN", flow: FlowSample(received: 900000), relay: true)
    expect(
        Consumer.networkService(URL(fileURLWithPath: "/Applications/ExampleVPN.app"))
            && LocalCheck(rows: [tunnel], available: true).advice(connected: true, viaWifi: false).contains("VPN"),
        "do not recommend terminating VPN relays")
    let flow = FlowSample.parse(raw)
    expect(flow.count == 1 && flow[140]?.total == 3072, "local network only uses second delta")
    let json = Data(#"{"dl_throughput":150000000,"ul_throughput":32000000,"responsiveness":200}"#.utf8)
    let speed = SpeedReading.parse(json)
    expect(
        speed?.down == 150 && speed?.up == 32 && speed?.rpm == 200 && SpeedReading.parse(Data("{}".utf8)) == nil,
        "network quality JSON and Mbit/s")
    let btm = """
        Records for UID -2
        #1:
        Name: Starter
        Identifier: com.example.starter
        Type: app (0x2)
        Disposition: [disabled, allowed]
        URL: file:///Applications/Starter%20App.app/
        Records for UID 501
        #2:
        Type: login item (0x4)
        Disposition: [enabled, allowed, visible]
        URL: Contents/Library/LoginItems/Helper.app
        Parent Identifier: com.example.starter
        #3:
        Type: agent (0x8)
        Disposition: [enabled, disallowed]
        URL: /Applications/Другая программа.app/
        Records for UID 519
        #4:
        Type: app (0x2)
        Disposition: [enabled, allowed]
        URL: file:///Applications/Exclude.app
        """
    let decoded = LaunchApp.decode(btm, user: 501)
    let apps = LaunchApp.combined(decoded, agents: [])
    expect(
        decoded.count == 3 && apps.count == 2 && apps.first?.name == "Starter App"
            && apps.first?.disposition == "Включено", "deduplicate login helpers and exclude other accounts")
    expect(
        apps.last?.name == "Другая программа" && apps.last?.disposition == "Запрещено"
            && LaunchApp.container("/Volumes/Mount/Off.app") == nil
            && LaunchApp.container("/Library/com.apple.test/Local.app/Contents/Helper")?.lastPathComponent
                == "Local.app",
        "login app path and disposition filtering")
    var stale = decoded.first
    stale?.missing = true
    expect(
        LaunchApp.combined([stale].compactMap { $0 }, agents: []).first?.disposition == "По пути не найдено",
        "unresolved login item is not listed as active")
    if ProcessInfo.processInfo.environment["MS_LOCAL6"] != nil {
        let first = await Task.detached { ProcessSample.read() }.value
        let registrations = await Task.detached { LaunchApp.read() }.value
        let local = await Task.detached { LocalCheck.read() }.value
        let next = await Task.detached { ProcessSample.read() }.value
        let power = PowerInterval.changes(first, next)
        let thermal = Thermals.read()
        let count = [thermal.cpu, thermal.memory, thermal.drive, thermal.battery].compactMap { $0 }.count
        let active = LaunchApp.combined(registrations ?? [], agents: [])
        print(
            "LOCAL sensors=\(count), processes=\(next.count), energyApps=\(power.count), loginApps=\(active.count), nettop=\(local.available), senders=\(local.rows.count)"
        )
        expect(
            count == 4 && !power.isEmpty && !active.isEmpty && local.available,
            "M4 sensors, live process energy, startup apps, network deltas")
        h.logins.entries = registrations ?? []
        h.connection.check = local
        print(
            "LOCAL linked login items=\(active.filter{$0.priority==4}.count), background=\(active.filter{$0.priority==3}.count)"
        )
        let icons = active.filter {
            FileManager.default.fileExists(atPath: $0.url.path) && NSWorkspace.shared.icon(forFile: $0.url.path).isValid
        }
        print("LOCAL resolved startup icons=\(icons.count) of \(active.count)")
        expect(!icons.isEmpty, "live launch application icons")
    }
    await verifyCombinedScan(base, expect)
}

@MainActor private func verifyCombinedScan(_ base: URL, _ expect: (Bool, String) -> Void) async {
    do {
        let home = base.appendingPathComponent("V6", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        let now = Date()
        func make(_ relative: String, _ bytes: Data = Data(repeating: 31, count: 10_240), _ age: Double = 125) throws
            -> URL
        {
            let file = home.appendingPathComponent(relative)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age * day)], ofItemAtPath: file.path)
            return file
        }
        let bytes = Data(repeating: 58, count: 1_100_000)
        let first = try make("Downloads/One.zip", bytes, 160)
        let second = try make("Other/Two.bin", bytes)
        let different = try make("Other/Three.bin", Data(repeating: 88, count: bytes.count))
        let image = try make("Downloads/Example.dmg")
        let log = try make("Library/Logs/Example/test.log.gz")
        let prefs = try make("Library/Preferences/org.invalid.ExampleMacSenseV6.plist")
        let policy = DiskPolicy(home: home, now: now)
        let audit = await Task.detached {
            MacSweep.scan(
                roots: [home], policy: policy, compare: false, together: SweepOptions(minimum: 1, days: 90, twinsMB: 1))
        }.value
        expect(audit.sections.count == 4 && audit.files == 6, "one traversal creates all four storage sections")
        let twins = audit.sections[.twins] ?? []
        let large = audit.sections[.large] ?? []
        expect(
            twins.count == 1 && twins.first?.id == second.path && twins.first?.keep?.path == first.path
                && twins.first?.canMove == true, "common scan byte comparison, preserve oldest")
        expect(
            large.count == 4 && large.filter { !$0.canMove }.count == 2
                && large.contains { $0.id == different.path && $0.canMove }, "duplicates locked in other sections")
        expect(
            audit.sections[.leftovers]?.first?.id == prefs.path && audit.sections[.leftovers]?.first?.canMove == false,
            "possible remains read-only")
        expect(
            Set(audit.entries.map(\.id)) == [image.path, log.path] && audit.suggested == [log.path],
            "automatic suggestions exclude copies and user downloads")
        let store = CleanupStore()
        store.installResults(audit)
        store.kind = .twins
        expect(
            store.selected.isEmpty && store.report.rows.count == 1 && store.scopedSearch?.kind == .twins,
            "switch to duplicates without automatic selection")
        store.selected = [second.path]
        store.kind = .large
        expect(
            store.selected.isEmpty && store.report.rows.count == 4 && store.scopedSearch?.kind == .large,
            "cached large files")
        store.kind = .smart
        expect(
            store.selected == [log.path] && store.audit?.checkedOn == audit.checkedOn,
            "preserve smart selection across tabs")
        store.kind = .twins
        expect(store.batch.first?.id == second.path, "preserve manual selection across tabs")
        store.discard([second.path])
        store.kind = .large
        expect(
            !store.report.rows.contains { $0.id == second.path } && fm.fileExists(atPath: second.path),
            "purge moved entry from other tabs without changing files in test")
        store.reset()
        expect(
            store.audit == nil && store.report.rows.isEmpty && store.selected.isEmpty,
            "invalidate all sections on reset")
    } catch { expect(false, "combined storage fixtures") }
}
