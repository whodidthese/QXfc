import AVFoundation
import Accelerate

/// 可以輸出的檔案格式。
enum OutputFormat: String, CaseIterable, Codable, Identifiable {
    case wav, aiff, flac, m4a, mp3

    var id: String { rawValue }
    var fileExtension: String { rawValue }
    var isLossy: Bool { self == .m4a || self == .mp3 }

    var displayName: String {
        switch self {
        case .wav: return "WAV"
        case .aiff: return "AIFF"
        case .flac: return "FLAC"
        case .m4a: return String(localized: "M4A (AAC)")
        case .mp3: return "MP3"
        }
    }

    /// 與來源相同的輸出格式；來源不是可輸出的格式時回傳 nil。
    static func matching(url: URL, info: TrackInfo) -> OutputFormat? {
        switch url.pathExtension.lowercased() {
        case "wav", "wave": return .wav
        case "aif", "aiff", "aifc": return .aiff
        case "flac": return .flac
        case "m4a": return info.codec == "AAC" ? .m4a : nil
        case "mp3": return .mp3
        default: return nil
        }
    }
}

struct ExportOptions {
    /// 要輸出的範圍（以來源的取樣點計）；nil 表示整個檔案。
    var range: Range<AVAudioFramePosition>?
    /// 增益（dB）。
    var gainDB: Double = 0
    /// 開頭淡入的長度（毫秒）；0 表示不淡入。
    var fadeInMs: Double = 0
    /// 結尾淡出的長度（毫秒）；0 表示不淡出。
    var fadeOutMs: Double = 0
    var format: OutputFormat
    /// 有損格式的位元率（kbps）。
    var bitrateKbps: Int = 192
    /// 無損格式的位元深度。
    var pcmBitDepth: Int = 16
    /// WAV、AIFF 以浮點格式儲存（搭配 32-bit）。
    var pcmFloat: Bool = false
}

struct ExportSummary: Equatable {
    var frames: Int64
    var sampleRate: Double
    var duration: Double { Double(frames) / sampleRate }
}

enum ExportError: LocalizedError {
    case emptyRange
    case cannotCreateBuffer
    case conversionFailed

    var errorDescription: String? {
        switch self {
        case .emptyRange: return String(localized: "The selected range is empty")
        case .cannotCreateBuffer: return String(localized: "Couldn’t allocate an audio buffer")
        case .conversionFailed: return String(localized: "Sample rate conversion failed")
        }
    }
}

enum Exporter {
    /// 有損編碼器接受的取樣率上限與常見值。來源不在其中時會先轉換取樣率。
    static func encoderSampleRate(for format: OutputFormat, source: Double) -> Double {
        guard format.isLossy else { return source }
        let supported = MP3Encoder.supportedSampleRates
        if supported.contains(source) { return source }
        if source > 48000 {
            // 44.1 kHz 的整數倍降到 44.1 kHz，其餘降到 48 kHz。
            return source.truncatingRemainder(dividingBy: 44100) == 0 ? 44100 : 48000
        }
        return supported.last { $0 <= source } ?? 44100
    }

    /// 依來源挑選無損輸出的位元深度與是否浮點。
    static func pcmLayout(for format: OutputFormat, info: TrackInfo) -> (bitDepth: Int, isFloat: Bool) {
        guard !info.isLossy, let depth = info.bitDepth else { return (16, false) }
        switch format {
        case .flac:
            // FLAC 不支援浮點；浮點或 32-bit 來源存成 24-bit。
            return (depth >= 24 || info.isFloat ? 24 : 16, false)
        default:
            if info.isFloat { return (32, true) }
            return ([16, 24, 32].contains(depth) ? depth : (depth > 16 ? 24 : 16), false)
        }
    }

    /// 把來源的一段音訊處理後寫到 `outURL`。`outURL` 若已存在會被取代，呼叫端負責確保不會寫到原始檔。
    @discardableResult
    static func export(
        from readURL: URL,
        to outURL: URL,
        options: ExportOptions,
        progress: ((Double) -> Void)? = nil,
        isCancelled: () -> Bool = { false }
    ) throws -> ExportSummary {
        let file = try AVAudioFile(forReading: readURL)
        let sourceFormat = file.processingFormat
        let channels = Int(sourceFormat.channelCount)
        let whole: Range<AVAudioFramePosition> = 0..<file.length
        let span = (options.range ?? whole).clamped(to: whole)
        let total = Int64(span.count)
        guard total > 0 else { throw ExportError.emptyRange }

        let sourceRate = sourceFormat.sampleRate
        let outputRate = encoderSampleRate(for: options.format, source: sourceRate)
        let gain = Float(pow(10, options.gainDB / 20))
        let fadeIn = min(Int64(options.fadeInMs / 1000 * sourceRate), total / 2)
        let fadeOut = min(Int64(options.fadeOutMs / 1000 * sourceRate), total / 2)

        file.framePosition = span.lowerBound
        var done: Int64 = 0
        let chunk: AVAudioFrameCount = 32768

        /// 讀下一段來源，套上增益與淡入淡出。讀完回傳 nil。
        func nextBuffer() throws -> AVAudioPCMBuffer? {
            if isCancelled() { throw CancellationError() }
            guard done < total else { return nil }
            let want = AVAudioFrameCount(min(Int64(chunk), total - done))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: want) else {
                throw ExportError.cannotCreateBuffer
            }
            try file.read(into: buffer, frameCount: want)
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { return nil }

            if gain != 1 {
                var g = gain
                for c in 0..<channels {
                    vDSP_vsmul(data[c], 1, &g, data[c], 1, vDSP_Length(n))
                }
            }
            // 淡入淡出用升餘弦曲線，只處理落在淡變區間內的取樣點。
            if fadeIn > 0, done < fadeIn {
                let end = Int(min(Int64(n), fadeIn - done))
                for i in 0..<end {
                    let ratio = Double(done + Int64(i)) / Double(fadeIn)
                    let m = Float(0.5 - 0.5 * cos(.pi * ratio))
                    for c in 0..<channels { data[c][i] *= m }
                }
            }
            let fadeOutStart = total - fadeOut
            if fadeOut > 0, done + Int64(n) > fadeOutStart {
                let begin = Int(max(0, fadeOutStart - done))
                for i in begin..<n {
                    let remaining = total - 1 - (done + Int64(i))
                    let ratio = Double(remaining) / Double(fadeOut)
                    let m = Float(0.5 - 0.5 * cos(.pi * ratio))
                    for c in 0..<channels { data[c][i] *= m }
                }
            }
            done += Int64(n)
            progress?(Double(done) / Double(total))
            return buffer
        }

        // 建立輸出端。
        let outputFormat: AVAudioFormat
        if outputRate == sourceRate {
            outputFormat = sourceFormat
        } else if let layout = sourceFormat.channelLayout, channels > 2 {
            outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputRate,
                                         interleaved: false, channelLayout: layout)
        } else if let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputRate,
                                             channels: AVAudioChannelCount(channels), interleaved: false) {
            outputFormat = format
        } else {
            throw ExportError.conversionFailed
        }

        try? FileManager.default.removeItem(at: outURL)
        var written: Int64 = 0
        var mp3: MP3Encoder?
        var outFile: AVAudioFile?

        if options.format == .mp3 {
            mp3 = try MP3Encoder(url: outURL, sampleRate: Int(outputRate), channels: channels,
                                 bitrateKbps: options.bitrateKbps)
        } else {
            let settings = fileSettings(options: options, format: outputFormat)
            do {
                outFile = try AVAudioFile(forWriting: outURL, settings: settings,
                                          commonFormat: .pcmFormatFloat32, interleaved: false)
            } catch where options.format == .m4a {
                // 指定的位元率不適用於這個取樣率或聲道數時，改用編碼器的預設值。
                var fallback = settings
                fallback.removeValue(forKey: AVEncoderBitRateKey)
                try? FileManager.default.removeItem(at: outURL)
                outFile = try AVAudioFile(forWriting: outURL, settings: fallback,
                                          commonFormat: .pcmFormatFloat32, interleaved: false)
            }
        }

        func write(_ buffer: AVAudioPCMBuffer) throws {
            let n = Int(buffer.frameLength)
            guard n > 0 else { return }
            if let mp3, let data = buffer.floatChannelData {
                try mp3.encode(left: data[0], right: channels > 1 ? UnsafePointer(data[1]) : nil, frames: n)
            } else {
                try outFile?.write(from: buffer)
            }
            written += Int64(n)
        }

        do {
            if outputRate == sourceRate {
                while let buffer = try nextBuffer() {
                    try write(buffer)
                }
            } else {
                guard let converter = AVAudioConverter(from: sourceFormat, to: outputFormat) else {
                    throw ExportError.conversionFailed
                }
                var inputFinished = false
                var readError: Error?
                while true {
                    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: chunk) else {
                        throw ExportError.cannotCreateBuffer
                    }
                    var conversionError: NSError?
                    let status = converter.convert(to: outBuffer, error: &conversionError) { _, inputStatus in
                        if inputFinished {
                            inputStatus.pointee = .endOfStream
                            return nil
                        }
                        do {
                            if let buffer = try nextBuffer() {
                                inputStatus.pointee = .haveData
                                return buffer
                            }
                        } catch {
                            readError = error
                        }
                        inputFinished = true
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    if let readError { throw readError }
                    if status == .error { throw conversionError ?? ExportError.conversionFailed }
                    try write(outBuffer)
                    if status == .endOfStream || (inputFinished && outBuffer.frameLength == 0) { break }
                }
            }
            try mp3?.finish()
        } catch {
            // 失敗或取消時不留下寫到一半的檔案。
            mp3 = nil
            outFile = nil
            try? FileManager.default.removeItem(at: outURL)
            throw error
        }
        return ExportSummary(frames: written, sampleRate: outputRate)
    }

    private static func fileSettings(options: ExportOptions, format: AVAudioFormat) -> [String: Any] {
        var settings: [String: Any] = [
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
        ]
        if format.channelCount > 2, let layout = format.channelLayout {
            settings[AVChannelLayoutKey] = Data(bytes: layout.layout, count: MemoryLayout<AudioChannelLayout>.size)
        }
        switch options.format {
        case .wav, .aiff:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = options.pcmBitDepth
            settings[AVLinearPCMIsFloatKey] = options.pcmFloat
            settings[AVLinearPCMIsBigEndianKey] = options.format == .aiff
            settings[AVLinearPCMIsNonInterleaved] = false
        case .flac:
            settings[AVFormatIDKey] = kAudioFormatFLAC
            settings[AVEncoderBitDepthHintKey] = options.pcmBitDepth
        case .m4a:
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = options.bitrateKbps * 1000
        case .mp3:
            break
        }
        return settings
    }
}
