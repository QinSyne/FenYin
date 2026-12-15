import Foundation
import CoreAudio

enum AudioCheck {
    // 测试文件只有合成的两路正弦波。采集到的样本只在回调中计算峰值。
    static func tone(_ url: URL) throws {
        let rate = 48000, frames = 100 * rate
        var wave = Data()
        func label(_ text: String) { wave.append(contentsOf: text.utf8) }
        func put<T: FixedWidthInteger>(_ number: T) {
            var x = number.littleEndian
            withUnsafeBytes(of: &x) { wave.append(contentsOf: $0) }
        }
        label("RIFF"); put(UInt32(36+frames*4)); label("WAVEfmt "); put(UInt32(16))
        put(UInt16(1)); put(UInt16(2)); put(UInt32(rate)); put(UInt32(rate*4))
        put(UInt16(4)); put(UInt16(16)); label("data"); put(UInt32(frames*4))
        var cycle = [Int16]()
        for i in 0..<rate {
            for frequency in [440.0, 550.0] {
                cycle.append(Int16(150 * sin(2 * Double.pi * frequency * Double(i) / Double(rate))))
            }
        }
        for _ in 0..<100 { cycle.withUnsafeBytes { wave.append(contentsOf: $0) } }
        try wave.write(to: url)
    }

    static func run() throws {
        func report(_ message: String) {
            FileHandle.standardOutput.write(Data((message + "\n").utf8))
        }
        guard let output = Output.current() else { throw MixError("未找到输出设备") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try tone(file)
        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = [file.path]
        try player.run()
        defer { if player.isRunning { player.terminate(); player.waitUntilExit() } }
        var ids: [UInt32] = []
        for _ in 0..<50 {
            ids = HAL.processes.filter { HAL.pid($0) == player.processIdentifier && HAL.playing($0) }
            if !ids.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard !ids.isEmpty else { throw MixError("未找到测试音进程") }
        report("Testing test tone only. Device: \(output.name), \(output.rate) Hz.")
        let route = Route(output, ids)
        defer { route.close() }
        try route.start(0.5)
        report("AudioDeviceStart OK")
        for _ in 0..<800 {
            if route.peaks.0 > 0.000001 { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        for gain: Float in [0.5, 0, 1, 0.25] {
            route.update(gain)
            Thread.sleep(forTimeInterval: 0.3)
            let (a,b) = route.peaks
            report("target=\(gain), input=\(a), output=\(b), ratio=\(b/a)")
            guard a > 0.000001, abs(b/a-gain)<0.002 else { throw MixError("测试音未通过，请检查系统音频录制权限") }
        }
        route.close()
        guard output == Output.current() else { throw MixError("测试过程中音频设备发生了变化") }
        report("PASS. Test route removed, default output unchanged.")
    }
}
