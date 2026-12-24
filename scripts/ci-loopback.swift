// Records what really arrives at a loopback device into a raw Float32 mono file. For the [probe] job on CI only.
// Usage: ci-loopback prepare            makes the device the 48 kHz default output
//        ci-loopback record <file>      until it is killed
import CoreAudio
import Foundation
guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else { print("ci-loopback: refuses to run outside CI"); exit(1) }
func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain) }
let system = AudioObjectID(kAudioObjectSystemObject)
var a = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size)
var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4); AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids)
func name(_ id: AudioObjectID) -> String { var n = address(kAudioObjectPropertyName), s: UInt32 = 8, v: Unmanaged<CFString>?; return AudioObjectGetPropertyData(id, &n, 0, nil, &s, &v) == noErr ? v?.takeRetainedValue() as String? ?? "?" : "?" }
print("ci-loopback: devices \(ids.map(name))")
guard var device = ids.first(where: { name($0).contains("BlackHole") }) else { print("ci-loopback: error: no loopback device"); exit(1) }
if CommandLine.arguments[1] == "prepare" {
    var rate = 48000.0, r = address(kAudioDevicePropertyNominalSampleRate); print("ci-loopback: rate", AudioObjectSetPropertyData(device, &r, 0, nil, 8, &rate))
    var o = address(kAudioHardwarePropertyDefaultOutputDevice); print("ci-loopback: default output", AudioObjectSetPropertyData(system, &o, 0, nil, 4, &device)); sleep(1); exit(0)
}
let capacity = 48000 * 400, data = UnsafeMutablePointer<Float>.allocate(capacity: capacity), count = UnsafeMutablePointer<Int>.allocate(capacity: 1); count.pointee = 0
var proc: AudioDeviceIOProcID?
print("ci-loopback: create", AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, _, _, _ in
    let b = input.pointee.mBuffers, ch = max(1, Int(b.mNumberChannels)), n = Int(b.mDataByteSize) / 4 / ch
    guard let p = b.mData?.assumingMemoryBound(to: Float.self), count.pointee + n <= capacity else { return }
    for i in 0..<n { data[count.pointee + i] = p[i * ch] }
    count.pointee += n
}, "start", AudioDeviceStart(device, proc))
let path = CommandLine.arguments[2]; FileManager.default.createFile(atPath: path, contents: nil)
let file = FileHandle(forWritingAtPath: path)!; var written = 0
setbuf(stdout, nil)
while true {
    usleep(50_000); let n = count.pointee
    if n > written { file.write(Data(bytes: data + written, count: (n - written) * 4)); written = n }
}
