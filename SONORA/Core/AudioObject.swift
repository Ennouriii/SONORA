//  AudioObject.swift — typed access to Core Audio HAL properties.
import CoreAudio
import Foundation

struct AudioObject: Hashable {
    let id: AudioObjectID
    static let system = AudioObject(id: AudioObjectID(kAudioObjectSystemObject))
    var isValid: Bool { id != kAudioObjectUnknown }

    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    func has(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> Bool {
        var a = Self.address(selector, scope, element)
        return AudioObjectHasProperty(id, &a)
    }

    /// Reads a plain-old-data property.
    func get<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain, default initial: T) -> T? {
        var a = Self.address(selector, scope, element), value = initial, size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutableBytes(of: &value) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0.baseAddress!) } == noErr ? value : nil
    }

    func getArray<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, of initial: T) -> [T] {
        var a = Self.address(selector, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var values = Array(repeating: initial, count: Int(size) / MemoryLayout<T>.stride)
        guard !values.isEmpty, values.withUnsafeMutableBytes({ AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0.baseAddress!) }) == noErr else { return [] }
        return Array(values.prefix(Int(size) / MemoryLayout<T>.stride))
    }

    func getString(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var a = Self.address(selector, scope), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size), value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    @discardableResult
    func set<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: T) -> OSStatus {
        var a = Self.address(selector, scope)
        return withUnsafeBytes(of: value) { AudioObjectSetPropertyData(id, &a, 0, nil, UInt32($0.count), $0.baseAddress!) }
    }

    /// Writes a property whose value is an object reference.
    func setObject(_ selector: AudioObjectPropertySelector, _ object: AnyObject) -> OSStatus {
        var a = Self.address(selector), reference = Unmanaged.passUnretained(object).toOpaque()
        return withExtendedLifetime(object) { AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &reference) }
    }

    /// Channel count per stream, in buffer-list order.
    func streamChannels(_ scope: AudioObjectPropertyScope) -> [Int] {
        var a = Self.address(kAudioDevicePropertyStreamConfiguration, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioBufferList>.size) - UInt32(MemoryLayout<AudioBuffer>.size) else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(Int(size), MemoryLayout<AudioBufferList>.size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return [] }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).map { Int($0.mNumberChannels) }
    }
}

/// Keeps property listeners alive and removes them on deinit or `removeAll`.
final class PropertyListeners {
    private var entries: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private let queue: DispatchQueue
    init(queue: DispatchQueue) { self.queue = queue }
    deinit { removeAll() }

    func add(_ object: AudioObject, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ handler: @escaping () -> Void) {
        var a = AudioObject.address(selector, scope)
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        if AudioObjectAddPropertyListenerBlock(object.id, &a, queue, block) == noErr { entries.append((object.id, a, block)) }
    }
    func removeAll() {
        for (id, address, block) in entries { var a = address; AudioObjectRemovePropertyListenerBlock(id, &a, queue, block) }
        entries = []
    }
}
