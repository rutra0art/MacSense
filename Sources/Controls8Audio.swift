import CoreAudio
import Darwin
import Foundation
import Synchronization

struct Mixer8App: Identifiable, Equatable, Sendable {
    let url: URL
    let processes: [AudioObjectID]
    var id: String { url.path }
    var name: String { url.deletingPathExtension().lastPathComponent }

    // Chromium and Electron often emit audio from a helper inside the app bundle.
    static func group(_ paths: [AudioObjectID: String]) -> [Self] {
        var groups = [URL: [AudioObjectID]]()
        for (object, path) in paths {
            guard object != 0, path.first == "/", let split = path.range(of: ".app/") else { continue }
            let app = URL(fileURLWithPath: String(path[..<split.upperBound]), isDirectory: true)
            groups[app, default: []].append(object)
        }
        return groups.map { Self(url: $0.key, processes: $0.value.sorted()) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct Mixer8Snapshot: Equatable, Sendable {
    var output: SoundRoute?
    var apps: [Mixer8App] = []
    var issue: String?

    private static func objects(
        _ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let stride = UInt32(MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr,
            size.isMultiple(of: stride)
        else { return nil }
        guard size > 0 else { return [] }
        var values = [AudioObjectID](repeating: 0, count: Int(size / stride))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &values) == noErr else { return nil }
        return Array(values.prefix(Int(size / stride)))
    }

    // A single, interleaved Float32 stream each way allows a direct, allocation-free IOProc.
    static func stereoRate(_ device: AudioDeviceID, input: Bool) -> Double? {
        let scope = input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        guard let streams = objects(device, kAudioDevicePropertyStreams, scope), streams.count == 1 else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyVirtualFormat, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        guard AudioObjectGetPropertyData(streams[0], &address, 0, nil, &size, &format) == noErr,
            format.mFormatID == kAudioFormatLinearPCM, format.mChannelsPerFrame == 2,
            format.mBytesPerFrame == 8, format.mBitsPerChannel == 32, format.mSampleRate > 0,
            format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
            format.mFormatFlags & (kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsBigEndian) == 0
        else { return nil }
        return format.mSampleRate
    }

    static func read() -> Self {
        guard !testing else { return Self() }
        guard let output = SoundRoute.current(false) else { return Self(issue: "Нет доступного выхода звука.") }
        // Never attach a physical input to the tap. In particular, do not open a headset microphone.
        var kind: UInt32 = 0
        guard SoundRoute.property(output.id, kAudioDevicePropertyTransportType, &kind),
            kind != kAudioDeviceTransportTypeAggregate, kind != kAudioDeviceTransportTypeVirtual,
            objects(output.id, kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput)?.isEmpty == true,
            stereoRate(output.id, input: false) != nil
        else {
            return Self(
                output: output,
                issue:
                    "Нужен отдельный стереовыход без входных каналов. Попробуйте встроенные динамики Mac.")
        }
        guard let objects = objects(SoundRoute.system, kAudioHardwarePropertyProcessObjectList) else {
            return Self(output: output, issue: "Не удалось получить список приложений у Core Audio.")
        }
        var paths = [AudioObjectID: String]()
        for object in objects {
            var playing: UInt32 = 0, pid: UInt32 = 0
            guard SoundRoute.property(object, kAudioProcessPropertyIsRunningOutput, &playing), playing != 0,
                SoundRoute.property(object, kAudioProcessPropertyPID, &pid), let process = pid_t(exactly: pid),
                process > 1, process != getpid(),
                Self.objects(object, kAudioProcessPropertyDevices, kAudioDevicePropertyScopeOutput)?.contains(output.id)
                    == true
            else { continue }
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let count = proc_pidpath(process, &buffer, UInt32(buffer.count))
            if count > 0 {
                paths[object] = String(
                    decoding: buffer.prefix(Int(count)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        return Self(output: output, apps: Mixer8App.group(paths))
    }
}

// Core Audio retains only this signal processor. It owns no session, files or UI objects.
final class Mixer8Signal: Sendable {
    private let target = Atomic<Float>(1)
    private let previous = Atomic<Float>(1)
    let invalid = Atomic<Bool>(false)
    let audible = Atomic<Bool>(false)
    let ticks = Atomic<UInt64>(0)

    func set(_ percent: Double) {
        target.store(percent.isFinite ? Float(min(100, max(0, percent)) / 100) : 1, ordering: .relaxed)
    }

    func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>) {
        guard input.pointee.mNumberBuffers == 1, output.pointee.mNumberBuffers == 1,
            input.pointee.mBuffers.mNumberChannels == 2, output.pointee.mBuffers.mNumberChannels == 2,
            input.pointee.mBuffers.mDataByteSize == output.pointee.mBuffers.mDataByteSize,
            input.pointee.mBuffers.mDataByteSize.isMultiple(of: 8),
            let from = input.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self),
            let to = output.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self)
        else {
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            invalid.store(true, ordering: .relaxed)
            return
        }
        let frames = Int(input.pointee.mBuffers.mDataByteSize) / 8
        guard frames > 0 else { return }
        let gain = target.load(ordering: .relaxed)
        let start = previous.exchange(gain, ordering: .relaxed)
        let step = (gain - start) / Float(frames)
        var heard = audible.load(ordering: .relaxed)
        for frame in 0..<frames {
            let left = from[2 * frame]
            let right = from[2 * frame + 1]
            let volume = frame == frames - 1 ? gain : start + step * Float(frame + 1)
            to[2 * frame] = left * volume
            to[2 * frame + 1] = right * volume
            heard = heard || left != 0 || right != 0
        }
        if heard { audible.store(true, ordering: .relaxed) }
        ticks.wrappingAdd(1, ordering: .relaxed)
    }
}

struct Mixer8Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class Mixer8Session: Sendable {
    let app: Mixer8App
    let route: SoundRoute
    let signal: Mixer8Signal
    private let tap: AudioObjectID
    private let device: AudioDeviceID
    private let callback: AudioDeviceIOProcID

    private init(
        app: Mixer8App, route: SoundRoute, signal: Mixer8Signal, tap: AudioObjectID,
        device: AudioDeviceID, callback: @escaping AudioDeviceIOProcID
    ) {
        self.app = app
        self.route = route
        self.signal = signal
        self.tap = tap
        self.device = device
        self.callback = callback
    }

    deinit {
        AudioDeviceStop(device, callback)
        AudioDeviceDestroyIOProcID(device, callback)
        AudioHardwareDestroyAggregateDevice(device)
        AudioHardwareDestroyProcessTap(tap)
    }

    @concurrent static func start(_ app: Mixer8App, route: SoundRoute) async throws -> Mixer8Session {
        let current = Mixer8Snapshot.read()
        guard !testing, current.output == route, !app.processes.isEmpty, current.apps.contains(app) else {
            throw Mixer8Failure(message: "Сменился выход или приложение остановило звук. Обновите список.")
        }
        try Task.checkCancellation()
        let description = CATapDescription(processes: app.processes, deviceUID: route.uid, stream: 0)
        description.name = "MacSense · " + app.name
        description.isPrivate = true
        description.isProcessRestoreEnabled = false
        description.muteBehavior = .mutedWhenTapped
        var tap: AudioObjectID = 0, device: AudioDeviceID = 0
        var callback: AudioDeviceIOProcID?
        var transferred = false
        defer {
            if !transferred {
                if let callback { AudioDeviceDestroyIOProcID(device, callback) }
                if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
                if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
            }
        }
        let status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr, tap != 0, let uid = SoundRoute.string(tap, kAudioTapPropertyUID) else {
            throw Mixer8Failure(
                message:
                    "Core Audio не дал доступ к звуку приложения (\(status)). Проверьте разрешение на системный звук.")
        }
        let config: [String: Any] = [
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceNameKey: description.name,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: route.uid,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: route.uid, kAudioSubDeviceInputChannelsKey: 0]
            ],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: uid, kAudioSubTapDriftCompensationKey: true]],
            kAudioAggregateDeviceTapAutoStartKey: false,
        ]
        let created = AudioHardwareCreateAggregateDevice(config as CFDictionary, &device)
        guard created == noErr, device != 0 else {
            throw Mixer8Failure(message: "Не удалось подключить стереовыход (\(created)).")
        }
        // HAL publishes an aggregate's streams asynchronously on some drivers.
        for _ in 0..<12 {
            if let rate = Mixer8Snapshot.stereoRate(device, input: true),
                rate == Mixer8Snapshot.stereoRate(device, input: false)
            {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let rate = Mixer8Snapshot.stereoRate(device, input: true),
            rate == Mixer8Snapshot.stereoRate(device, input: false),
            SoundRoute.current(false) == route
        else { throw Mixer8Failure(message: "Этот выход не поддерживает общий стереоформат для микшера.") }
        try Task.checkCancellation()
        let signal = Mixer8Signal()
        let registered = AudioDeviceCreateIOProcIDWithBlock(&callback, device, nil) { _, input, _, output, _ in
            signal.render(input, output)
        }
        guard registered == noErr, let callback else {
            throw Mixer8Failure(message: "Не удалось подключить регулятор (\(registered)).")
        }
        try Task.checkCancellation()
        let result = AudioDeviceStart(device, callback)
        guard result == noErr else {
            throw Mixer8Failure(
                message: "Звук недоступен (\(result)). Проверьте доступ к системному звуку и повторите.")
        }
        transferred = true
        let running = Mixer8Session(
            app: app, route: route, signal: signal, tap: tap, device: device, callback: callback)
        // A denied audio permission may produce silence even though AudioDeviceStart succeeded.
        // Only expose the slider once this specific tap has delivered actual samples.
        for _ in 0..<50 {
            try Task.checkCancellation()
            if signal.invalid.load(ordering: .relaxed) { break }
            if signal.audible.load(ordering: .relaxed) { return running }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Mixer8Failure(
            message: "Нет доступного сигнала. Включите воспроизведение и проверьте доступ MacSense к системному звуку.")
    }
}
