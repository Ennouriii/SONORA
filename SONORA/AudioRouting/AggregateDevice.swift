//  AggregateDevice.swift — private aggregate: our taps as inputs, with or without the real output device.
import CoreAudio
import Foundation

final class AggregateDevice {
    static let uidPrefix = "app.sonora.engine."
    let id: AudioObjectID
    let tapCount: Int
    /// Streams contributed by the hardware itself (e.g. the microphone of a USB headset).
    private(set) var hardwareInputStreams = 0

    #if DEBUG
    nonisolated(unsafe) static var extraTapFrames = 0       // experiment
    #endif
    /// Without an output device, the aggregate only captures.
    init(output: OutputDevice?, taps: [ProcessTap], driftCompensation: Bool = true) throws {
        var description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SONORA Engine",
            kAudioAggregateDeviceUIDKey: Self.uidPrefix + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: taps.map { [kAudioSubTapUIDKey: $0.uuid.uuidString, kAudioSubTapDriftCompensationKey: driftCompensation] as [String: Any] }
        ]
        #if DEBUG
        if Self.extraTapFrames > 0 { description[kAudioAggregateDeviceTapListKey] = taps.map { [kAudioSubTapUIDKey: $0.uuid.uuidString, kAudioSubTapDriftCompensationKey: driftCompensation, kAudioSubTapExtraInputLatencyKey: Self.extraTapFrames] as [String: Any] } }
        #endif
        if let output {
            // Aggregates cannot nest: use the members of a user-made aggregate or multi-output device directly.
            let members = output.isAggregate ? (AudioObject(id: output.id).getSubDevices() ?? [output.uid]) : [output.uid]
            let clock = output.isAggregate ? (AudioObject(id: output.id).getString(kAudioAggregateDevicePropertyMainSubDevice) ?? members[0]) : output.uid
            description[kAudioAggregateDeviceMainSubDeviceKey] = clock
            description[kAudioAggregateDeviceIsStackedKey] = output.isAggregate && AudioObject(id: output.id).isStacked
            description[kAudioAggregateDeviceSubDeviceListKey] = members.map { [kAudioSubDeviceUIDKey: $0, kAudioSubDeviceDriftCompensationKey: $0 != clock] as [String: Any] }
        } else {
            description[kAudioAggregateDeviceIsStackedKey] = false
            description[kAudioAggregateDeviceSubDeviceListKey] = [[String: Any]]()
        }
        var device = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &device)
        guard status == noErr, device != kAudioObjectUnknown else { throw SonoraError("The routing device could not be created", status) }
        id = device; tapCount = taps.count

        // Streams appear asynchronously.
        let object = AudioObject(id: device)
        let deadline = Date().addingTimeInterval(2)
        func ready() -> Bool { object.streamChannels(kAudioObjectPropertyScopeInput).count >= taps.count && (output == nil || !object.streamChannels(kAudioObjectPropertyScopeOutput).isEmpty) }
        while !ready(), Date() < deadline { usleep(10_000) }
        let inputs = object.streamChannels(kAudioObjectPropertyScopeInput)
        guard ready() else {
            AudioHardwareDestroyAggregateDevice(device)
            throw SonoraError("The routing device did not become ready.")
        }
        hardwareInputStreams = inputs.count - taps.count
    }
    deinit { AudioHardwareDestroyAggregateDevice(id) }

    var object: AudioObject { AudioObject(id: id) }
    var sampleRate: Double { object.get(kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 0 }
    var bufferFrames: Int { Int(object.get(kAudioDevicePropertyBufferFrameSize, default: UInt32(0)) ?? 0) }

    /// Frames between capturing a sample and playing it: one buffer and one macOS safety margin each way.
    /// macOS gives aggregates with taps a much larger margin than the hardware alone has.
    var roundTripFrames: Int { 2 * bufferFrames + object.safetyFrames(kAudioObjectPropertyScopeInput) + object.safetyFrames(kAudioObjectPropertyScopeOutput) }

    func setBufferFrames(_ wanted: Int) { object.setBufferFrames(wanted) }

    /// Finds the buffers and channels that carry left and right on the device that plays.
    func layout(sources: [Int], preferred: (Int, Int), playing: AudioObject? = nil) -> SNIOLayout {
        var l = SNIOLayout()
        l.tapCount = Int32(tapCount); l.firstTapBuffer = Int32(hardwareInputStreams)
        for (i, s) in sources.enumerated() { sn_io_layout_set_source(&l, Int32(i), Int32(s)) }
        let streams = (playing ?? object).streamChannels(kAudioObjectPropertyScopeOutput), total = streams.reduce(0, +)
        func locate(_ channel: Int) -> (Int32, Int32) {
            var rest = channel
            for (b, n) in streams.enumerated() { if rest < n { return (Int32(b), Int32(rest)) }; rest -= n }
            return (-1, -1)
        }
        let (left, right) = preferred.0 < total && preferred.1 < total && preferred.0 != preferred.1 ? preferred : (0, 1)
        (l.outputBuffer.0, l.outputChannel.0) = locate(left)
        (l.outputBuffer.1, l.outputChannel.1) = locate(right)
        return l
    }

    func disableHardwareInputs(for proc: AudioDeviceIOProcID) { object.disableInputs(hardwareInputStreams, of: hardwareInputStreams + tapCount, for: proc) }
}

extension AudioObject {
    func safetyFrames(_ s: AudioObjectPropertyScope) -> Int { Int(get(kAudioDevicePropertySafetyOffset, s, default: UInt32(0)) ?? 0) }
    func setBufferFrames(_ wanted: Int) {
        var frames = UInt32(wanted)
        if let r = get(kAudioDevicePropertyBufferFrameSizeRange, default: AudioValueRange()) { frames = min(max(frames, UInt32(r.mMinimum)), UInt32(r.mMaximum)) }
        set(kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, frames)
    }

    /// Tells the HAL we do not read the first `unused` input streams, so a headset's microphone is never opened.
    func disableInputs(_ unused: Int, of count: Int, for proc: AudioDeviceIOProcID) {
        guard unused > 0 else { return }
        let size = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)! + count * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(size, MemoryLayout<AudioHardwareIOProcStreamUsage>.size), alignment: 8)
        defer { raw.deallocate() }
        let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.pointee.mIOProc = unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(count)
        let flags = (raw + MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!).assumingMemoryBound(to: UInt32.self)
        for i in 0..<count { flags[i] = i < unused ? 0 : 1 }
        var a = AudioObject.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        let status = AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(size), raw)
        if status != noErr { Log.engine.notice("could not disable hardware inputs: \(status.fourCC, privacy: .public)") }
    }

    func getSubDevices() -> [String]? {
        var a = Self.address(kAudioAggregateDevicePropertyFullSubDeviceList), size = UInt32(MemoryLayout<Unmanaged<CFArray>?>.size), value: Unmanaged<CFArray>?
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr, let list = value?.takeRetainedValue() as? [String], !list.isEmpty else { return nil }
        return list
    }
    var isStacked: Bool {
        var a = Self.address(kAudioAggregateDevicePropertyComposition), size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size), value: Unmanaged<CFDictionary>?
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr, let d = value?.takeRetainedValue() as? [String: Any] else { return false }
        return (d[kAudioAggregateDeviceIsStackedKey] as? Int ?? 0) != 0
    }
    var preferredStereo: (Int, Int) {
        let c = getArray(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput, of: UInt32(0))
        return c.count == 2 && c[0] > 0 && c[1] > 0 ? (Int(c[0]) - 1, Int(c[1]) - 1) : (0, 1)
    }
}
