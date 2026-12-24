import AVFoundation

/// 一個音訊檔的基本資訊，顯示在主面板，也用來決定匯出的預設值。
struct TrackInfo: Equatable {
    var duration: TimeInterval
    var sampleRate: Double
    var channels: Int
    var frameCount: AVAudioFramePosition
    /// 無損來源的位元深度；有損格式沒有這個概念，為 nil。
    var bitDepth: Int?
    var isFloat: Bool
    /// 編碼名稱，例如 PCM、MP3、AAC、FLAC。
    var codec: String
    var isLossy: Bool
    var fileSize: Int64
    /// 檔案裡有影片軌。QXfc 只播放音軌，介面要提示使用者另存純聲音。
    var hasVideo: Bool
}

enum AudioLoadError: LocalizedError {
    case notFound(URL)
    case unsupported(URL)
    case noAudioTrack(URL)
    case empty(URL)

    var errorDescription: String? {
        switch self {
        case .notFound(let url): return String(localized: "File not found: \(url.lastPathComponent)")
        case .unsupported(let url): return String(localized: "Unsupported format: \(url.lastPathComponent)")
        case .noAudioTrack(let url): return String(localized: "This file has no audio track: \(url.lastPathComponent)")
        case .empty(let url): return String(localized: "This file has no audio content: \(url.lastPathComponent)")
        }
    }
}

/// 已確認可以讀取的音訊檔。
///
/// `AVAudioFile` 不能跨執行緒共用，所以這裡只記路徑；播放、分析、匯出各自呼叫 `openFile()` 開自己的一份。
struct AudioSource {
    /// 使用者開啟的原始檔。
    let url: URL
    /// 實際讀取的檔案。系統無法直接讀取原始檔時，會是解碼後的暫存檔。
    let readURL: URL
    var info: TrackInfo

    func openFile() throws -> AVAudioFile {
        try AVAudioFile(forReading: readURL)
    }

    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp", "3g2"]

    /// 開檔對話框與工作空間清單認得的副檔名。
    static let knownExtensions: Set<String> = videoExtensions.union([
        "wav", "wave", "aif", "aiff", "aifc", "caf", "mp3", "m4a", "m4b", "m4r", "aac",
        "flac", "opus", "ogg", "oga", "au", "snd", "mp2", "ac3",
    ])

    static func isKnownAudioFile(_ url: URL) -> Bool {
        knownExtensions.contains(url.pathExtension.lowercased())
    }

    static func open(_ url: URL) async throws -> AudioSource {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioLoadError.notFound(url)
        }
        let ext = url.pathExtension.lowercased()
        let hasVideo = videoExtensions.contains(ext) ? await containsVideo(url) : false

        var readURL = url
        var decodedFallback = false
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            // 系統的音訊檔 API 打不開時，改用 AVAssetReader 把音軌解成暫存檔再讀。
            do {
                readURL = try await AssetDecoder.decodeToCache(url)
                file = try AVAudioFile(forReading: readURL)
                decodedFallback = true
            } catch let loadError as AudioLoadError {
                throw loadError
            } catch {
                throw AudioLoadError.unsupported(url)
            }
        }
        guard file.length > 0 else { throw AudioLoadError.empty(url) }

        let format = file.processingFormat
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        var info = TrackInfo(
            duration: Double(file.length) / format.sampleRate,
            sampleRate: format.sampleRate,
            channels: Int(format.channelCount),
            frameCount: file.length,
            bitDepth: nil,
            isFloat: false,
            codec: ext.uppercased(),
            isLossy: true,
            fileSize: fileSize,
            hasVideo: hasVideo
        )
        if !decodedFallback {
            // streamDescription 指向格式物件內部的記憶體，取值時要確保物件還活著。
            let fileFormat = file.fileFormat
            let description = withExtendedLifetime(fileFormat) { fileFormat.streamDescription.pointee }
            describeCodec(description, into: &info)
        }
        return AudioSource(url: url, readURL: readURL, info: info)
    }

    private static func containsVideo(_ url: URL) async -> Bool {
        let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        return !(tracks?.isEmpty ?? true)
    }

    private static func describeCodec(_ asbd: AudioStreamBasicDescription, into info: inout TrackInfo) {
        // ALAC 與 FLAC 把來源位元深度編在格式旗標裡：1→16、2→20、3→24、4→32。
        func losslessDepth(_ flags: AudioFormatFlags) -> Int? {
            switch flags {
            case 1: return 16
            case 2: return 20
            case 3: return 24
            case 4: return 32
            default: return nil
            }
        }
        switch asbd.mFormatID {
        case kAudioFormatLinearPCM:
            info.codec = "PCM"
            info.isLossy = false
            info.bitDepth = Int(asbd.mBitsPerChannel)
            info.isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        case kAudioFormatMPEGLayer3:
            info.codec = "MP3"
        case kAudioFormatMPEGLayer2:
            info.codec = "MP2"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
             kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD:
            info.codec = "AAC"
        case kAudioFormatAppleLossless:
            info.codec = "ALAC"
            info.isLossy = false
            info.bitDepth = losslessDepth(asbd.mFormatFlags)
        case kAudioFormatFLAC:
            info.codec = "FLAC"
            info.isLossy = false
            info.bitDepth = losslessDepth(asbd.mFormatFlags)
        case kAudioFormatOpus:
            info.codec = "Opus"
        case kAudioFormatAC3, kAudioFormatEnhancedAC3:
            info.codec = "AC-3"
        case 0x766F_7262: // 'vorb'，SDK 沒有對應的常數
            info.codec = "Vorbis"
        default:
            break
        }
    }
}

/// 把影片或罕見容器裡的第一條音軌解成 32-bit 浮點的 CAF 暫存檔。
enum AssetDecoder {
    static let cacheDirectory: URL = {
        #if DEBUG
        // 用 `--isolated` 啟動的測試把暫存檔放在隔離的資料夾，啟動時的清除才不會刪到正式版正在用的檔案。
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--isolated"), index + 1 < arguments.count {
            return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
                .appendingPathComponent("decoded", isDirectory: true)
        }
        #endif
        // 資料夾以 App 的識別碼命名，除錯版和正式版各用各的。
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let name = Bundle.main.bundleIdentifier ?? "com.hotsteed.qxfc"
        return base.appendingPathComponent("\(name)/decoded", isDirectory: true)
    }()

    /// 清掉先前留下的解碼暫存檔。App 啟動時呼叫。
    static func clearCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    static func decodeToCache(_ url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw AudioLoadError.noAudioTrack(url) }

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AudioLoadError.unsupported(url) }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? AudioLoadError.unsupported(url) }

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let destination = cacheDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        var outFile: AVAudioFile?

        while let sample = output.copyNextSampleBuffer() {
            let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
            guard frames > 0,
                  let description = CMSampleBufferGetFormatDescription(sample),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
                  let format = AVAudioFormat(streamDescription: asbd),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
            else { continue }
            buffer.frameLength = frames
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
            guard status == noErr else { continue }
            if outFile == nil {
                outFile = try AVAudioFile(
                    forWriting: destination, settings: format.settings,
                    commonFormat: .pcmFormatFloat32, interleaved: format.isInterleaved)
            }
            try outFile?.write(from: buffer)
        }
        if reader.status == .failed {
            try? FileManager.default.removeItem(at: destination)
            throw reader.error ?? AudioLoadError.unsupported(url)
        }
        guard outFile != nil else { throw AudioLoadError.noAudioTrack(url) }
        return destination
    }
}
