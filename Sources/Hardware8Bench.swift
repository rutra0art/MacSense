import Foundation
import Darwin
import Metal
import os

enum Bench8: String, Sendable {
    case storage = "Диск"
    case cpu = "CPU"
    case gpu = "GPU"
}

struct BenchError8: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct BenchResult8: Sendable {
    let kind: Bench8
    var date = Date()
    var writeMB: Double?
    var readMB: Double?
    var duration = 0.0
    var rates = [Double]()
    var startHeat: Double?
    var peakHeat: Double?
    var average: Double? {
        rates.isEmpty ? nil : rates.reduce(0, +) / Double(rates.count)
    }
    var change: Double? {
        guard rates.count >= 6 else { return nil }
        let first = rates.prefix(3).reduce(0, +)
        guard first > 0 else { return nil }
        return 100 * (rates.suffix(3).reduce(0, +) / first - 1)
    }
}

enum BenchRunner8 {
    typealias Update = @Sendable (Double, String) -> Void
    static let size = 128 * 1_024 * 1_024
    static let seconds = 8.0
    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    static func allowed(_ free: Int?) -> Bool {
        guard let free else { return false }
        return free >= 2_000_000_000 + size
    }

    static func tooHot(_ level: ProcessInfo.ThermalState, _ sensors: Thermals) -> Bool {
        level == .serious || level == .critical || (sensors.cpu ?? 0) >= 92 || (sensors.gpu ?? 0) >= 92
            || (sensors.battery ?? 0) >= 44
    }

    private static func checkHeat() throws -> Thermals {
        try Task.checkCancellation()
        let sensors = Thermals.read()
        if tooHot(ProcessInfo.processInfo.thermalState, sensors) {
            throw BenchError8("Проверка остановлена из-за нагрева. Дайте Mac остыть.")
        }
        return sensors
    }

    static func run(_ kind: Bench8, update: Update) throws -> BenchResult8 {
        guard !testing else { throw CancellationError() }
        _ = try checkHeat()
        if kind == .storage { return try disk(update) }
        return try stress(kind, update)
    }

    private static func disk(_ update: Update) throws -> BenchResult8 {
        let directory = FileManager.default.temporaryDirectory
        let capacity = try directory.resourceValues(forKeys: [.volumeIsLocalKey, .volumeAvailableCapacityKey])
        guard capacity.volumeIsLocal == true, allowed(capacity.volumeAvailableCapacity) else {
            throw BenchError8("Нужен локальный временный каталог и хотя бы 2,2 ГБ свободного места.")
        }
        let file = directory.appendingPathComponent("MacSense-\(UUID().uuidString).tmp")
        let fd = open(file.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BenchError8("Не удалось создать временный файл.") }
        defer { close(fd) }
        // Unlink while the file is still empty. Even a crash releases the space on close.
        guard unlink(file.path) == 0 else { throw BenchError8("Не удалось подготовить удаление временного файла.") }
        guard fcntl(fd, F_NOCACHE, 1) == 0 else { throw BenchError8("Диск не поддерживает проверку без кэша.") }

        let chunk = 1_024 * 1_024
        let blocks = size / chunk
        var pattern = [UInt8](repeating: 0, count: chunk)
        pattern.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, chunk) }
        var copy = [UInt8](repeating: 0, count: chunk)
        let start = now
        for index in 0..<blocks {
            try Task.checkCancellation()
            pattern[0] = UInt8(index)
            guard pattern.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress, chunk) }) == chunk else {
                throw BenchError8("Запись прервана. Проверьте свободное место.")
            }
            if index % 8 == 0 { update(Double(index) / Double(2 * blocks), "Последовательная запись") }
        }
        try Task.checkCancellation()
        guard fsync(fd) == 0, lseek(fd, 0, SEEK_SET) == 0 else {
            throw BenchError8("Не удалось завершить запись.")
        }
        let writeTime = now - start
        _ = try checkHeat()
        var readTime = 0.0
        for index in 0..<blocks {
            try Task.checkCancellation()
            let before = now
            let count = copy.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, chunk) }
            readTime += now - before
            pattern[0] = UInt8(index)
            guard count == chunk, copy == pattern else {
                throw BenchError8("Не удалось прочитать и подтвердить содержимое временного файла.")
            }
            if index % 8 == 0 { update(0.5 + Double(index) / Double(2 * blocks), "Чтение и сверка данных") }
        }
        guard writeTime > 0, readTime > 0 else { throw BenchError8("Недостаточно данных для измерения.") }
        let mb = Double(size) / 1_000_000
        return BenchResult8(kind: .storage, writeMB: mb / writeTime, readMB: mb / readTime, duration: now - start)
    }

    // Work in small batches. Keep at least one logical core available on multicore Macs.
    private static func cpuBatch(_ workers: Int) throws -> Int {
        let sum = OSAllocatedUnfairLock(initialState: Float.zero)
        let length = 65_536
        DispatchQueue.concurrentPerform(iterations: workers) { i in
            var value = Float(i + 1) * 0.001
            for _ in 0..<length { value = sinf(value + 0.01) }
            sum.withLock { [value] in $0 += value }
        }
        guard sum.withLock({ $0.isFinite }) else { throw BenchError8("Некорректный результат вычисления CPU.") }
        return workers * length
    }

    private static func stress(_ kind: Bench8, _ update: Update) throws -> BenchResult8 {
        let workers = min(12, max(1, ProcessInfo.processInfo.activeProcessorCount - 1))
        let gpu = kind == .gpu ? try MetalBatch8() : nil
        let initial = try checkHeat()
        var result = BenchResult8(kind: kind)
        result.startHeat = kind == .cpu ? initial.cpu : initial.gpu
        result.peakHeat = result.startHeat
        let start = now
        while now - start < seconds {
            let sensors = try checkHeat()
            let heat = kind == .cpu ? sensors.cpu : sensors.gpu
            if let heat { result.peakHeat = max(result.peakHeat ?? heat, heat) }
            let begin = now
            guard begin - start < seconds else { break }
            var completed = 0
            repeat {
                try Task.checkCancellation()
                if let gpu { completed += try gpu.run() } else { completed += try cpuBatch(workers) }
            } while now - begin < 0.25 && now - start < seconds
            let end = now
            if end - begin >= 0.125 { result.rates.append(Double(completed) / (end - begin) / 1_000_000) }
            let temperature = heat.map { "  •  " + Thermals.label($0) } ?? ""
            update(min(1, (end - start) / seconds), "\(kind.rawValue)  •  \(num(end - start)) из 8 с" + temperature)
        }
        result.duration = now - start
        let final = try checkHeat()
        if let heat = kind == .cpu ? final.cpu : final.gpu { result.peakHeat = max(result.peakHeat ?? heat, heat) }
        guard result.rates.count >= 6 else { throw BenchError8("Слишком мало замеров. Повторите проверку позже.") }
        return result
    }
}

// Created, used and released entirely inside one detached worker.
private struct MetalBatch8 {
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLComputePipelineState
    private let output: any MTLBuffer
    private let count = 131_072
    private let iterations: UInt32 = 128
    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
            let buffer = device.makeBuffer(length: count * MemoryLayout<Float>.size, options: .storageModeShared)
        else { throw BenchError8("Metal недоступен. Тест GPU не запущен.") }
        self.output = buffer
        self.queue = queue
        let source = """
            #include <metal_stdlib>
            using namespace metal;
            kernel void macsense(device float *out [[buffer(0)]], constant uint &steps [[buffer(1)]],
                                 uint index [[thread_position_in_grid]]) {
                float v = float(index + 1) * 0.001f;
                for (uint j = 0; j < steps; ++j) { v = sin(v + 0.01f); }
                out[index] = v;
            }
            """
        guard let library = try? device.makeLibrary(source: source, options: nil),
            let fn = library.makeFunction(name: "macsense"),
            let state = try? device.makeComputePipelineState(function: fn)
        else { throw BenchError8("Не удалось подготовить вычисления Metal на этом Mac.") }
        self.pipeline = state
    }

    func run() throws -> Int {
        try autoreleasepool {
            guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
                throw BenchError8("Metal не выделил очередь вычислений.")
            }
            var steps = iterations
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(output, offset: 0, index: 0)
            encoder.setBytes(&steps, length: MemoryLayout<UInt32>.size, index: 1)
            let group = min(pipeline.maxTotalThreadsPerThreadgroup, pipeline.threadExecutionWidth * 4)
            encoder.dispatchThreads(
                MTLSize(width: count, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: group, height: 1, depth: 1))
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed, output.contents().load(as: Float.self).isFinite else {
                throw BenchError8("GPU не завершил вычисление.")
            }
            return count * Int(steps)
        }
    }
}
