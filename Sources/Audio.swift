import CoreAudio
import Foundation

struct MixError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let out = kAudioObjectPropertyScopeOutput
    static let input = kAudioObjectPropertyScopeInput
    static func address(_ key: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func read<T>(_ id: UInt32, _ key: UInt32, _ initial: T) -> T {
        var addr = address(key), value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0.baseAddress!)
        }
        return status == 0 ? value : initial
    }
    static func number(_ id: UInt32, _ key: UInt32) -> UInt32 { read(id, key, UInt32(0)) }
    static func string(_ id: UInt32, _ key: UInt32) -> String {
        let ref: Unmanaged<CFString>? = read(id, key, nil)
        return ref?.takeRetainedValue() as String? ?? ""
    }
    static func ids(_ id: UInt32, _ key: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> [UInt32] {
        var addr = address(key, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == 0, size >= 4 else { return [] }
        var list = [UInt32](repeating: 0, count: Int(size)/4)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &list) == 0 else { return [] }
        return Array(list.prefix(Int(size)/4))
    }
    static var processes: [UInt32] { ids(system, kAudioHardwarePropertyProcessObjectList) }
    static func pid(_ id: UInt32) -> pid_t { read(id, kAudioProcessPropertyPID, pid_t(0)) }
    static func playing(_ id: UInt32) -> Bool { number(id, kAudioProcessPropertyIsRunningOutput) != 0 }
}

struct Output: Equatable {
    let id: UInt32
    let uid: String
    let name: String
    let rate: Double
    static func current() -> Output? {
        let id = HAL.number(HAL.system, kAudioHardwarePropertyDefaultOutputDevice)
        guard id != 0 else { return nil }
        let uid = HAL.string(id, kAudioDevicePropertyDeviceUID)
        guard !uid.isEmpty else { return nil }
        return Output(id: id, uid: uid, name: HAL.string(id, kAudioObjectPropertyName),
                      rate: HAL.read(id, kAudioDevicePropertyNominalSampleRate, 0.0))
    }
}

final class Route {
    let output: Output
    let ids: [UInt32]
    private var tap: UInt32 = 0
    private var device: UInt32 = 0
    private var proc: AudioDeviceIOProcID?
    private var ctx: OpaquePointer?
    private var started = false
    private var last_count: UInt32 = 0
    private var last_change = ProcessInfo.processInfo.systemUptime
    init(_ output: Output, _ ids: [UInt32]) { self.output = output; self.ids = ids }

    func start(_ gain: Float) throws {
        guard !ids.isEmpty, tap == 0 else { throw MixError("没有可用的音频进程") }
        func check(_ status: OSStatus, _ step: String) throws {
            if status != 0 { throw MixError("\(step)失败（\(status)）") }
        }
        let desc = CATapDescription(processes: ids, deviceUID: output.uid, stream: 0)
        desc.name = "分音 · 应用音频"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(desc, &tap), "连接应用")
        let uid = HAL.string(tap, kAudioTapPropertyUID)
        guard !uid.isEmpty else { throw MixError("无法获取应用音频流") }
        let recipe: [String: Any] = [
            kAudioAggregateDeviceNameKey: "分音 · 实时调节",
            kAudioAggregateDeviceUIDKey: "local.fenyin.mix." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: uid, kAudioSubTapDriftCompensationKey: true]]
        ]
        try check(AudioHardwareCreateAggregateDevice(recipe as CFDictionary, &device), "连接输出设备")
        let inputs = HAL.ids(device, kAudioDevicePropertyStreams, HAL.input)
        let outputs = HAL.ids(device, kAudioDevicePropertyStreams, HAL.out)
        let hardware_inputs = HAL.ids(output.id, kAudioDevicePropertyStreams, HAL.input)
        guard let source = inputs.last, let destination = outputs.first,
              inputs.count == hardware_inputs.count + 1 else { throw MixError("无法单独识别应用音频流") }
        func format(_ stream: UInt32) -> AudioStreamBasicDescription {
            HAL.read(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription())
        }
        let a = format(source), b = format(destination)
        for fmt in [a,b] {
            guard fmt.mFormatID == kAudioFormatLinearPCM, fmt.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  fmt.mBitsPerChannel == 32, fmt.mBytesPerFrame == fmt.mChannelsPerFrame*4,
                  fmt.mChannelsPerFrame > 0 else { throw MixError("输出格式不支持实时调节") }
        }
        guard a.mChannelsPerFrame == b.mChannelsPerFrame, a.mSampleRate == b.mSampleRate else {
            throw MixError("输出设备的声道或采样率不匹配")
        }
        ctx = mix_new(gain, UInt32(inputs.count - 1))
        guard let ctx else { throw MixError("无法分配音频缓冲区") }
        try check(mix_connect(device, ctx, &proc), "创建音频回调")
        guard let proc else { throw MixError("无法创建音频回调") }
        try check(mix_select_input(device, proc, UInt32(inputs.count)), "选择应用音频流")
        try check(AudioDeviceStart(device, proc), "启动调音")
        started = true
        last_change = ProcessInfo.processInfo.systemUptime
    }
    func update(_ gain: Float) { if let ctx { mix_gain(ctx, gain) } }
    var peaks: (Float, Float) { (mix_peak(ctx, 0), mix_peak(ctx, 1)) }
    var healthy: Bool {
        guard let ctx else { return false }
        let count = mix_cycles(ctx), now = ProcessInfo.processInfo.systemUptime
        if count != last_count { last_change = now; last_count = count }
        return now - last_change < 3
    }
    func close() {
        if let proc {
            if started { AudioDeviceStop(device, proc) }
            AudioDeviceDestroyIOProcID(device, proc)
        }
        if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        if let ctx { mix_free(ctx) }
        device = 0; tap = 0; ctx = nil; proc = nil; started = false
    }
    deinit { close() }
}
