import Foundation
@preconcurrency import AVFoundation

enum Format8: String, CaseIterable {
    case mp4 = "MP4", mov = "MOV", m4a = "M4A", wav = "WAV"
    var video: Bool { self == .mp4 || self == .mov }
    var hint: String {
        switch self {
        case .mp4: "Совместимая видеокопия для отправки и воспроизведения."
        case .mov: "Видеокопия для работы в QuickTime и видеоредакторах."
        case .m4a: "Сжать аудио в AAC или извлечь первую звуковую дорожку из видео."
        case .wav: "Развернуть аудиофайл в PCM 16 бит. Размер файла может заметно увеличиться."
        }
    }
}

enum Quality8: String, CaseIterable {
    case original = "Высокое", hd = "720p", full = "1080p"
    var preset: String {
        switch self {
        case .original: AVAssetExportPresetHighestQuality
        case .hd: AVAssetExportPreset1280x720
        case .full: AVAssetExportPreset1920x1080
        }
    }
}

struct Conversion8: Sendable {
    let source: URL
    let format: Format8
    let quality: Quality8

    typealias Update = @MainActor @Sendable (Double) -> Void

    @concurrent func run(in parent: URL, update: @escaping Update) async throws -> JobOutput {
        try Task.checkCancellation()
        guard let original = FileStamp(source), original.size > 0 else {
            throw LabFailure("Выберите непустой локальный файл.")
        }
        let fm = FileManager.default
        let staging = parent.appendingPathComponent(".MacSense-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let filename = "MacSense-\(UUID().uuidString.prefix(8))." + format.rawValue.lowercased()
        let temporary = staging.appendingPathComponent(filename)
        let result = parent.appendingPathComponent(filename)
        defer { try? fm.removeItem(at: staging) }

        if format == .wav {
            try await wave(temporary, update)
        } else {
            try await export(temporary, update)
        }
        try Task.checkCancellation()
        guard let final = FileStamp(temporary), final.size > 0, FileStamp(source) == original else {
            throw LabFailure("Исходный файл изменился или копия пуста.")
        }
        try fm.moveItem(at: temporary, to: result)
        return JobOutput(
            url: result, message: "\(bytes(original.size)) → \(bytes(final.size)). Исходный файл сохранён.")
    }

    private func export(_ target: URL, _ update: @escaping Update) async throws {
        let input = AVURLAsset(url: source)
        let asset: AVAsset
        let preset: String
        let type: AVFileType
        if format == .m4a {
            let audio = AVMutableComposition()
            guard let track = try await input.loadTracks(withMediaType: .audio).first,
                let output = audio.addMutableTrack(
                    withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw LabFailure("Не найдена звуковая дорожка.") }
            let time = try await track.load(.timeRange)
            try output.insertTimeRange(time, of: track, at: .zero)
            asset = audio
            preset = AVAssetExportPresetAppleM4A
            type = .m4a
        } else {
            guard try await !input.loadTracks(withMediaType: .video).isEmpty else {
                throw LabFailure("Не найдено видео. Для аудиофайлов выберите M4A или WAV.")
            }
            asset = input
            preset = quality.preset
            type = format == .mov ? .mov : .mp4
        }
        try Task.checkCancellation()
        guard let export = AVAssetExportSession(asset: asset, presetName: preset),
            export.supportedFileTypes.contains(type)
        else { throw LabFailure("Нет подходящего кодека. Попробуйте другой формат или качество.") }
        export.shouldOptimizeForNetworkUse = format == .mp4
        let states = export.states(updateInterval: 0.33)
        let reporter = Task {
            for await status in states {
                guard !Task.isCancelled else { break }
                if case .exporting(let progress) = status { await update(progress.fractionCompleted) }
            }
        }
        defer { reporter.cancel() }
        try await export.export(to: target, as: type)
    }

    private func wave(_ target: URL, _ update: @escaping Update) async throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = try AVAudioFile(forWriting: target, settings: settings)
        defer { output.close() }
        guard let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768) else {
            throw LabFailure("Не удалось открыть аудиоданные.")
        }
        let frames = input.length
        var last: Double = -1
        while input.framePosition < frames {
            try Task.checkCancellation()
            let requested = AVAudioFrameCount(min(frames - input.framePosition, Int64(block.frameCapacity)))
            try input.read(into: block, frameCount: requested)
            guard block.frameLength > 0 else { break }
            try output.write(from: block)
            let fraction = Double(input.framePosition) / Double(frames)
            if fraction - last >= 0.01 { await update(fraction); last = fraction }
            if block.frameLength < requested { break }
        }
        guard output.framePosition > 0 else { throw LabFailure("В файле нет аудиоданных.") }
    }
}
