//  ImpulseResponse.swift — loads, validates and resamples WAV/AIFF impulse responses.
import AVFoundation
import Foundation

struct ImpulseResponse {
    struct Info: Equatable { var fileName: String; var sampleRate: Double; var channels: Int; var seconds: Double; var frames: Int }
    static let maximumSeconds = 6.0
    let info: Info
    var left: [Float], right: [Float]

    /// Reads a file and converts it to `sampleRate`. Runs on a background thread.
    static func load(_ url: URL, sampleRate: Double, normalize: Bool) throws -> ImpulseResponse {
        guard ["wav", "wave", "aif", "aiff", "aifc"].contains(url.pathExtension.lowercased()) else { throw SawToneError("Impulse responses must be WAV or AIFF files.") }
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw SawToneError("“\(url.lastPathComponent)” is not a readable audio file.") }
        let inFormat = file.processingFormat, seconds = Double(file.length) / inFormat.sampleRate
        guard file.length > 0 else { throw SawToneError("The file contains no audio.") }
        guard inFormat.channelCount <= 2 else { throw SawToneError("The file has \(inFormat.channelCount) channels. SawTone supports mono and stereo impulse responses.") }
        guard seconds <= maximumSeconds else { throw SawToneError(String(format: "The file is %.1f s long. The maximum is %.0f s.", seconds, maximumSeconds)) }
        guard let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw SawToneError("Not enough memory for this file.") }
        try file.read(into: input)

        var buffer = input
        if abs(inFormat.sampleRate - sampleRate) > 0.5 {
            guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: inFormat.channelCount, interleaved: false),
                  let converter = AVAudioConverter(from: inFormat, to: outFormat),
                  let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(seconds * sampleRate) + 4096) else { throw SawToneError("The sample rate could not be converted.") }
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            var fed = false, failure: NSError?
            converter.convert(to: out, error: &failure) { _, status in
                if fed { status.pointee = .endOfStream; return nil }
                fed = true; status.pointee = .haveData; return input
            }
            if let failure { throw SawToneError("The sample rate could not be converted: \(failure.localizedDescription)") }
            buffer = out
        }
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { throw SawToneError("The file contains no audio.") }
        let n = Int(buffer.frameLength)
        var l = Array(UnsafeBufferPointer(start: data[0], count: n)), r = buffer.format.channelCount > 1 ? Array(UnsafeBufferPointer(start: data[1], count: n)) : l
        guard l.allSatisfy(\.isFinite), r.allSatisfy(\.isFinite) else { throw SawToneError("The file contains invalid samples.") }
        // An impulse response is a filter, so its samples scale with the rate it was converted from.
        let rateScale = Float(inFormat.sampleRate / sampleRate)
        var gain = rateScale
        let energy = max(l.reduce(0) { $0 + $1 * $1 }, r.reduce(0) { $0 + $1 * $1 })
        guard energy > 1e-12 else { throw SawToneError("The file is silent.") }
        if normalize { gain = 1 / energy.squareRoot() }     // unity gain for broadband signals
        if gain != 1 { for i in l.indices { l[i] *= gain; r[i] *= gain } }
        return ImpulseResponse(info: .init(fileName: url.lastPathComponent, sampleRate: file.fileFormat.sampleRate, channels: Int(inFormat.channelCount), seconds: seconds, frames: n), left: l, right: r)
    }
}
