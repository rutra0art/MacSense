import AppKit
@MainActor func verifyGaming(_ h: Hub, _ expect: (Bool, String) -> Void) {
    guard testing else { return }
    let app = GameTarget(path: "/Applications/Example.app", bundle: "org.example.editor", name: "Editor")
    expect(
        app.blocked(category: nil, front: false) == nil && app.blocked(category: nil, front: true) != nil,
        "gaming protects frontmost app")
    expect(
        app.blocked(category: "public.app-category.action-games", front: false) != nil, "gaming protects game category")
    for id in [
        "com.apple.finder", "local.macsense.desktop", "com.valvesoftware.steam", "com.wireguard.macos",
        "com.apple.Terminal", "su.ffg.happ", "com.epicgames.launcher",
    ] {
        expect(
            GameTarget(path: app.path, bundle: id, name: "Test").blocked(category: nil, front: false) != nil,
            "gaming whitelist exclusion " + id)
    }
    expect(
        GameMemory.group("/Applications/Example.app/Contents/Frameworks/H.app/Contents/MacOS/H") == app.path
            && GameMemory.group("/sbin/launchd") == nil, "group helper footprint once")
    let browser = GameTarget(path: "/Applications/Zen.app", bundle: "app.zen-browser.zen", name: "Zen")
    let candidate = GameRow(target: browser, pid: 44, launch: Date(), reason: nil)
    let unknown = GameRow(target: app, pid: 99, launch: Date(), reason: nil)
    let auto = PausePlan()
    expect(
        auto.enabled && auto.resolved(rows: [candidate, unknown], audio: []).apps == [browser],
        "automatic default filters unknown processes")
    expect(auto.resolved(rows: [candidate], audio: [browser.path]).apps.isEmpty, "audio protects entire app")
    expect(PausePlan(game: browser).resolved(rows: [candidate], audio: []).apps.isEmpty, "exclude selected game")
    expect(
        auto.resolved(rows: [GameRow(target: browser, pid: 44, launch: Date(), reason: "active")], audio: []).apps
            .isEmpty, "automatic frontmost protection")
    expect(!PausePlan(apps: [app]).automatic, "legacy manual scope retained")
    let helper = PauseIdentity(
        pid: 88, seconds: 10, micros: 4, executable: app.path + "/Contents/Frameworks/H.app/Contents/MacOS/H")
    var plan = PausePlan(helpers: [helper.executable: app])
    expect(
        plan.applies(helper, allowed: [app.path], ignored: []) && !plan.applies(helper, allowed: [], ignored: [])
            && !plan.applies(helper, allowed: [app.path], ignored: [app.path]), "helper exact pause rules")
    for path in [
        "PlugIns/Tunnel.appex/Contents/MacOS/Tunnel",
        "Library/SystemExtensions/Test.systemextension/Contents/MacOS/Worker", "MacOS/Proxy",
    ] {
        let network = PauseIdentity(pid: 91, seconds: 10, micros: 4, executable: app.path + "/Contents/" + path)
        expect(
            !PausePlan(apps: [app]).applies(network, allowed: [app.path], ignored: []), "protected extension " + path)
    }
    plan.game = app
    expect(!plan.applies(helper, allowed: [app.path], ignored: []), "game helper protected")
    let decoded = try? JSONDecoder().decode(PausePlan.self, from: JSONEncoder().encode(plan))
    expect(decoded?.game == app && decoded?.helpers[helper.executable] == app, "pause profile round trip")
    h.gaming.begin(h, plan)
    expect(!h.gaming.active, "no live pause in QA")
    h.gaming.active = true; h.schedule()
    expect(h.interval == 0 && h.timer == nil, "no hidden sampling while gaming")
    h.widgetOpen = true; h.schedule(); expect(h.interval == 30, "game mode reduces visible refresh")
    h.gaming.active = false; h.widgetOpen = false; h.schedule()
    expect(h.interval == 60 && h.timer?.isValid == true, "resume background monitoring after gaming")
}
