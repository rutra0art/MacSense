import Foundation

@MainActor func verifyHardware8(_ h: Hub, _ temp: URL, _ expect: (Bool, String) -> Void) async {
    expect(
        ScreenPattern8.white.step(false) == .ramp && ScreenPattern8.ramp.step(true) == .white,
        "display patterns wrap in both directions")
    expect(
        ScreenPattern8.allCases.allSatisfy { $0.step(true).step(false) == $0 },
        "all display patterns reachable")
    expect(
        !BenchRunner8.allowed(nil) && !BenchRunner8.allowed(2_000_000_000)
            && BenchRunner8.allowed(2_200_000_000) && BenchRunner8.size == 134_217_728,
        "bounded disk benchmark keeps 2 GB reserve")
    expect(
        BenchRunner8.tooHot(.serious, Thermals()) && BenchRunner8.tooHot(.critical, Thermals())
            && !BenchRunner8.tooHot(.nominal, Thermals()), "system thermal gate with missing temperature sensors")
    expect(
        BenchRunner8.tooHot(.nominal, Thermals(cpu: 92)) && BenchRunner8.tooHot(.fair, Thermals(gpu: 95))
            && BenchRunner8.tooHot(.nominal, Thermals(battery: 44))
            && !BenchRunner8.tooHot(.nominal, Thermals(cpu: 40)),
        "sensor thresholds gate benchmark work")
    var score = BenchResult8(kind: .cpu)
    expect(score.change == nil && score.average == nil, "no speed claim without benchmark observations")
    score.rates = [20, 20, 20, 10, 10, 10]
    expect(score.change == -50 && score.average == 15, "compute rate averages and trailing change")
    let power = PowerLink8.parse([
        "ExternalConnected": true, "IsCharging": true, "InstantAmperage": 1500, "Voltage": 12000,
        "AdapterDetails": ["Watts": 60, "Voltage": 20000, "Current": 3000],
        "PowerTelemetryData": ["SystemPowerIn": 28500],
    ])
    expect(
        power.wattage == 60 && power.voltage == 20 && power.current == 3 && power.cable == nil,
        "negotiated power independent from unknown cable rating")
    expect(
        power.input == 28.5 && power.batteryWatts == 18 && power.charging,
        "charger input distinct from battery flow")
    let stale = PowerLink8.parse(["ExternalConnected": false, "AdapterDetails": ["Watts": 60]])
    expect(stale.wattage == nil && !stale.ac, "ignore stale adapter properties when disconnected")
    let invalid = PowerLink8.parse(["ExternalConnected": true, "AdapterDetails": ["Watts": -1, "Voltage": 20]])
    expect(invalid.wattage == nil && invalid.voltage == nil, "missing or implausible adapter readings")

    let date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
    var sample = Sample(Live())
    sample.date = date.addingTimeInterval(-30 * day)
    sample.cpu = 60
    sample.free = 50
    var history = Diary()
    history.samples = [sample]
    sample.date = date
    sample.cpu = 10
    sample.free = 12
    sample.ac = false
    sample.watts = -4
    history.samples.append(sample)
    HardwareDay8.record(sample, in: &history)
    expect(
        history.hardwareDays?.count == 2 && history.hardwareDays?.last?.count == 1,
        "backfill older hardware history exactly once")
    sample.date = date.addingTimeInterval(300)
    sample.cpu = 30
    sample.gpu = 25
    sample.free = 17
    sample.ac = true
    sample.watts = 12
    HardwareDay8.record(sample, in: &history)
    let latest = history.hardwareDays?.last
    expect(
        latest?.cpu.value == 20 && latest?.gpu.value == 25 && latest?.free == 17 && latest?.draw.value == 4,
        "per-sensor daily means, latest disk free, only battery discharge")
    history.collect = false
    HardwareDay8.record(sample, in: &history)
    expect(history.hardwareDays?.last?.count == 2, "paused history prevents daily recording")
    history.trim(date)
    expect(
        history.hardwareDays?.count == 2 && history.samples.count == 1,
        "month comparison survives raw history rollover")
    history.trim(date.addingTimeInterval(36 * day))
    expect(history.hardwareDays?.isEmpty == true, "discard daily hardware summaries after 35 days")

    if testing {
        let lab = Hardware8()
        for kind in [Bench8.cpu, .gpu, .storage] { lab.start(kind) }
        expect(!lab.busy && lab.results.isEmpty, "no hardware workload or disk access in self-test mode")
    }
}
