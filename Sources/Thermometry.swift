import Foundation
import IOKit
import Darwin
struct SMCReader {
    let port: io_connect_t
    static func withConnection<T>(_ body: (SMCReader) -> T) -> T? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var p: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &p) == KERN_SUCCESS else { return nil }
        defer { IOServiceClose(p) }
        return body(SMCReader(port: p))
    }
    func query(_ key: String, length: UInt32 = 0) -> [UInt8]? {
        guard key.utf8.count == 4 else { return nil }
        let inputKey = key.utf8.reduce(UInt32.zero) { $0 << 8 | UInt32($1) }
        var input = [UInt8](repeating: 0, count: 80), output = input, n = 80
        input.withUnsafeMutableBytes { p in
            p.storeBytes(of: inputKey, toByteOffset: 0, as: UInt32.self)
            p.storeBytes(of: length, toByteOffset: 28, as: UInt32.self)
        }
        input[42] = length == 0 ? 9 : 5
        let rc = IOConnectCallStructMethod(port, 2, &input, 80, &output, &n)
        guard rc == KERN_SUCCESS, n == 80, output[40] == 0 else { return nil }
        return output
    }
    func read(_ key: String) -> Double? {
        guard let meta = query(key) else { return nil }
        let size = meta.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: UInt32.self) }
        let type = String(decoding: meta[32..<36].reversed(), as: UTF8.self)
        guard (2...4).contains(size), let data = query(key, length: size) else { return nil }
        if type.hasPrefix("flt"), size == 4 {
            return Double(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 48, as: Float.self) })
        }
        if type == "sp78", size == 2 {
            return Double(Int16(bitPattern: UInt16(data[48]) << 8 | UInt16(data[49]))) / 256
        }
        return nil
    }
}

struct Thermals: Codable, Equatable {
    var cpu: Double?
    var memory: Double?
    var battery: Double?
    var drive: Double?
    var gpu: Double?
    var cpuSensors = 0
    var memorySensor: String?
    static func valid(_ value: Double?) -> Double? {
        guard let value, value.isFinite, (1...125).contains(value) else { return nil }
        return value
    }
    static func collect(chip: String, read: (String) -> Double?) -> Self {
        func values(_ keys: String) -> [Double] {
            keys.split(separator: " ").compactMap { valid(read(String($0))) }
        }
        let keys: String
        if chip.contains("Apple M4") {
            keys = "Te05 Te09 Te0H Te0S Tp01 Tp05 Tp09 Tp0D Tp0V Tp0Y Tp0b Tp0e"
        } else if chip.contains("Apple M5") {
            keys = "Tp00 Tp04 Tp08 Tp0C Tp0G Tp0K Tp0O Tp0R Tp0U Tp0X Tp0a Tp0d Tp0g Tp0j Tp0m Tp0p Tp0u Tp0y"
        } else if chip.contains("Apple M3") {
            keys = "Te05 Te0L Te0P Te0S Tf04 Tf09 Tf0A Tf0B Tf0D Tf0E Tf44 Tf49 Tf4A Tf4B Tf4D Tf4E"
        } else if chip.contains("Apple M2") {
            keys = "Tp1h Tp1t Tp1p Tp1l Tp01 Tp05 Tp09 Tp0D Tp0X Tp0b Tp0f Tp0j"
        } else if chip.contains("Apple M1") {
            keys = "Tp09 Tp0T Tp01 Tp05 Tp0D Tp0H Tp0L Tp0P"
        } else {
            keys = "TC0P TC0C TC0D TC0H TCXC"
        }
        let samples = values(keys)
        let memKeys = chip.contains("Apple M4") ? ["Tm0p", "Tm1p", "Tm2p", "Tm0B"] : ["Tm0p", "Tm1p", "TM0P", "TM0S"]
        var mem: Double?, source: String?
        for key in memKeys { if let reading = valid(read(key)) { mem = reading; source = key; break } }
        let gpu = chip.contains("Apple M4") ? values("Tg0G Tg0H Tg0K Tg0L Tg0d Tg0e Tg0j Tg0k Tg1U Tg1k").max() : nil
        return Self(
            cpu: samples.isEmpty ? nil : samples.reduce(0, +) / Double(samples.count), memory: mem,
            battery: values("TB1T TB2T TB0T").max(), drive: values("TH0x TH0T TH1x").max(), gpu: gpu,
            cpuSensors: samples.count, memorySensor: source)
    }
    static func read() -> Self {
        let chip = sysName("machdep.cpu.brand_string")
        return SMCReader.withConnection { reader in collect(chip: chip, read: reader.read) } ?? Self()
    }
    static func label(_ value: Double?) -> String { value.map { num($0) + " °C" } ?? "Нет данных" }
}
