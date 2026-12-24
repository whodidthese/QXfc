import AVFoundation
import XCTest

/// 測試用：產生訊號並寫成音訊檔。
enum TestAudio {
    static func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qxfc-tests-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 寫出一個 WAV 檔，每個聲道的樣本由 `generator(聲道, 取樣點)` 提供。
    @discardableResult
    static func writeWAV(
        to url: URL,
        sampleRate: Double = 48000,
        channels: Int = 2,
        seconds: Double,
        bitDepth: Int = 16,
        isFloat: Bool = false,
        generator: (Int, Int) -> Float
    ) throws -> URL {
        let frames = Int(seconds * sampleRate)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: bitDepth,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for c in 0..<channels {
            let pointer = buffer.floatChannelData![c]
            for i in 0..<frames { pointer[i] = generator(c, i) }
        }
        try file.write(from: buffer)
        return url
    }

    static func sine(frequency: Double, amplitude: Double, sampleRate: Double, phase: Double = 0) -> (Int, Int) -> Float {
        { _, i in Float(amplitude * sin(2 * .pi * frequency * Double(i) / sampleRate + phase)) }
    }

    /// 檔案本身的格式描述（編碼、位元深度等）。
    static func fileDescription(_ url: URL) throws -> AudioStreamBasicDescription {
        let format = try AVAudioFile(forReading: url).fileFormat
        return withExtendedLifetime(format) { format.streamDescription.pointee }
    }

    /// 把整個檔案讀成各聲道的樣本陣列。
    static func readAll(_ url: URL) throws -> (samples: [[Float]], sampleRate: Double) {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let n = Int(buffer.frameLength)
        let channels = Int(file.processingFormat.channelCount)
        let samples = (0..<channels).map { c in
            Array(UnsafeBufferPointer(start: buffer.floatChannelData![c], count: n))
        }
        return (samples, file.processingFormat.sampleRate)
    }
}
