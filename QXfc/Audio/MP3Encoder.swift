import Foundation

enum MP3EncoderError: LocalizedError {
    case setupFailed
    case unsupportedChannels(Int)
    case encodeFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .setupFailed: return String(localized: "Couldn’t initialize the MP3 encoder")
        case .unsupportedChannels(let count): return String(localized: "MP3 supports only mono or stereo (the source has \(count) channels)")
        case .encodeFailed(let code): return String(localized: "MP3 encoding failed (code \(code))")
        }
    }
}

/// 以 LAME 把浮點音訊編成固定位元率的 MP3 檔。
final class MP3Encoder {
    /// MP3 支援的取樣率。
    static let supportedSampleRates: [Double] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]

    private var lame: OpaquePointer?
    private let handle: FileHandle
    private let channels: Int
    private var output: [UInt8] = []

    init(url: URL, sampleRate: Int, channels: Int, bitrateKbps: Int) throws {
        guard channels == 1 || channels == 2 else { throw MP3EncoderError.unsupportedChannels(channels) }
        guard let lame = lame_init() else { throw MP3EncoderError.setupFailed }
        self.lame = lame
        self.channels = channels

        lame_set_in_samplerate(lame, Int32(sampleRate))
        lame_set_out_samplerate(lame, Int32(sampleRate))
        lame_set_num_channels(lame, Int32(channels))
        lame_set_mode(lame, channels == 1 ? MONO : JOINT_STEREO)
        lame_set_VBR(lame, vbr_off)
        lame_set_brate(lame, Int32(bitrateKbps))
        lame_set_quality(lame, 2)
        // 檔頭寫入 Info 標籤，播放器才能得到正確的長度與頭尾的補白長度。
        lame_set_bWriteVbrTag(lame, 1)
        guard lame_init_params(lame) >= 0 else {
            lame_close(lame)
            self.lame = nil
            throw MP3EncoderError.setupFailed
        }

        FileManager.default.createFile(atPath: url.path, contents: nil)
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            lame_close(lame)
            self.lame = nil
            throw error
        }
    }

    deinit {
        if let lame { lame_close(lame) }
        try? handle.close()
    }

    /// 編碼一段音訊。樣本值範圍為 ±1.0；單聲道時 `right` 傳 nil。
    func encode(left: UnsafePointer<Float>, right: UnsafePointer<Float>?, frames: Int) throws {
        guard let lame, frames > 0 else { return }
        let capacity = frames * 5 / 4 + 7200
        if output.count < capacity { output = Array(repeating: 0, count: capacity) }
        let written = output.withUnsafeMutableBufferPointer { buffer in
            lame_encode_buffer_ieee_float(lame, left, right ?? left, Int32(frames), buffer.baseAddress, Int32(buffer.count))
        }
        guard written >= 0 else { throw MP3EncoderError.encodeFailed(written) }
        if written > 0 {
            try handle.write(contentsOf: Data(output[0..<Int(written)]))
        }
    }

    /// 寫出編碼器裡剩下的資料，並回頭補上檔頭的 Info 標籤。
    func finish() throws {
        guard let lame else { return }
        if output.count < 7200 { output = Array(repeating: 0, count: 7200) }
        let flushed = output.withUnsafeMutableBufferPointer { buffer in
            lame_encode_flush(lame, buffer.baseAddress, Int32(buffer.count))
        }
        guard flushed >= 0 else { throw MP3EncoderError.encodeFailed(flushed) }
        if flushed > 0 {
            try handle.write(contentsOf: Data(output[0..<Int(flushed)]))
        }

        var tag = [UInt8](repeating: 0, count: 2880)
        let tagSize = tag.withUnsafeMutableBufferPointer { buffer in
            lame_get_lametag_frame(lame, buffer.baseAddress, buffer.count)
        }
        if tagSize > 0, tagSize <= tag.count {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Data(tag[0..<tagSize]))
        }
        try handle.close()
        lame_close(lame)
        self.lame = nil
    }
}
