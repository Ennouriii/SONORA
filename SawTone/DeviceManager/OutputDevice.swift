//  OutputDevice.swift — read-only snapshot of an output device.
import CoreAudio
import Foundation

enum DeviceTransport: String, Codable, CaseIterable, Identifiable {
    case builtIn, headphones, bluetooth, usb, hdmi, displayPort, thunderbolt, airPlay, virtual, aggregate, other
    var id: String { rawValue }

    init(_ raw: UInt32) {
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: self = .bluetooth
        case kAudioDeviceTransportTypeUSB: self = .usb
        case kAudioDeviceTransportTypeHDMI: self = .hdmi
        case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
        case kAudioDeviceTransportTypeThunderbolt: self = .thunderbolt
        case kAudioDeviceTransportTypeAirPlay: self = .airPlay
        case kAudioDeviceTransportTypeVirtual: self = .virtual
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate: self = .aggregate
        default: self = .other
        }
    }
    var name: String {
        switch self {
        case .builtIn: "Built-in speakers"; case .headphones: "Wired headphones"; case .bluetooth: "Bluetooth"; case .usb: "USB"; case .hdmi: "HDMI"
        case .displayPort: "DisplayPort"; case .thunderbolt: "Thunderbolt"; case .airPlay: "AirPlay"; case .virtual: "Virtual device"; case .aggregate: "Aggregate device"; case .other: "Other"
        }
    }
    var phrase: String {
        switch self {
        case .builtIn: "the built-in speakers"; case .headphones: "wired headphones"; case .bluetooth: "any Bluetooth device"; case .usb: "any USB device"; case .hdmi: "any HDMI display"
        case .displayPort: "any DisplayPort display"; case .thunderbolt: "any Thunderbolt device"; case .airPlay: "any AirPlay device"; case .virtual: "any virtual device"; case .aggregate: "an aggregate device"; case .other: "another device"
        }
    }
    var symbol: String {
        switch self {
        case .builtIn: "laptopcomputer"; case .headphones: "headphones"; case .bluetooth: "headphones"; case .usb: "cable.connector"; case .hdmi, .displayPort: "tv"
        case .thunderbolt: "bolt.horizontal"; case .airPlay: "airplayaudio"; case .virtual: "waveform.path"; case .aggregate: "square.stack.3d.up"; case .other: "hifispeaker"
        }
    }
}

struct OutputDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String, name: String, manufacturer: String
    let transport: DeviceTransport
    let sampleRate: Double
    let channels: Int
    let latencyFrames: Int                      // reported by the hardware, without its safety margin
    let isAggregate: Bool

    /// Persistent identity. Older Macs expose the speaker and the headphone jack as one device with two
    /// data sources; those get separate profiles.
    var key: String { transport == .headphones ? uid + "#headphones" : uid }

    #if DEBUG
    /// A device that does not exist, for tests.
    init(uid: String, transport: DeviceTransport) { id = 0; self.uid = uid; name = uid; manufacturer = ""; self.transport = transport; sampleRate = 48000; channels = 2; latencyFrames = 0; isAggregate = false }
    #endif

    init?(_ id: AudioObjectID) {
        let o = AudioObject(id: id)
        guard o.isValid, let uid = o.getString(kAudioDevicePropertyDeviceUID) else { return nil }
        let out = o.streamChannels(kAudioObjectPropertyScopeOutput)
        guard out.reduce(0, +) > 0 else { return nil }
        self.id = id; self.uid = uid
        name = o.getString(kAudioObjectPropertyName) ?? uid
        manufacturer = o.getString(kAudioObjectPropertyManufacturer) ?? ""
        channels = out.reduce(0, +)
        sampleRate = o.get(kAudioDevicePropertyNominalSampleRate, default: Float64(0)) ?? 0
        var t = DeviceTransport(o.get(kAudioDevicePropertyTransportType, default: UInt32(0)) ?? 0)
        let headphoneSource: UInt32 = 0x6864706E // 'hdpn'
        if t == .builtIn, o.get(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput, default: UInt32(0)) == headphoneSource || name.localizedCaseInsensitiveContains("headphone") { t = .headphones }
        transport = t
        isAggregate = (o.get(kAudioObjectPropertyClass, default: AudioClassID(0)) ?? 0) == kAudioAggregateDeviceClassID
        let device = o.get(kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput, default: UInt32(0)) ?? 0
        let stream = o.getArray(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, of: AudioObjectID(0)).first.flatMap { AudioObject(id: $0).get(kAudioStreamPropertyLatency, default: UInt32(0)) } ?? 0
        latencyFrames = Int(device + stream)
    }

    static func all() -> [OutputDevice] {
        AudioObject.system.getArray(kAudioHardwarePropertyDevices, of: AudioObjectID(0)).compactMap(OutputDevice.init).filter { !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }
    }
    static func systemDefault() -> OutputDevice? { AudioObject.system.get(kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(0)).flatMap(OutputDevice.init) }
    static func find(uid: String) -> OutputDevice? { all().first { $0.uid == uid } }

    /// The macOS output volume in dB below full scale, if the device reports one.
    func systemVolumeDb() -> Double? {
        let o = AudioObject(id: id)
        for element in [kAudioObjectPropertyElementMain, 1] {
            if let v = o.get(kAudioDevicePropertyVolumeDecibels, kAudioObjectPropertyScopeOutput, element, default: Float32(0)) { return Double(v) }
        }
        return nil
    }
}
