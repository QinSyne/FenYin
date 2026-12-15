import AppKit
import CoreAudio

struct Level: Codable, Equatable {
    var volume = 100
    var muted = false
    var gain: Float { muted ? 0 : Float(volume)/100 }
    mutating func toggle() {
        if volume == 0 { volume = 100; muted = false } else { muted.toggle() }
    }
}

struct Source: Identifiable, Equatable {
    let id: String
    let name: String
    let path: String?
    var ids: [UInt32] = []
    var active = false
    var elsewhere = false
    var web_audio = false
}

enum Discovery {
    static func app_source(_ app: NSRunningApplication) -> Source? {
        guard let key = app.bundleIdentifier, let name = app.localizedName, !key.isEmpty else { return nil }
        return Source(id: key, name: name, path: app.bundleURL?.path)
    }
    static func web_source(_ pid: pid_t, _ owner: pid_t, _ object: UInt32,
                           _ apps: [pid_t: Source]) -> Source {
        if owner > 1, owner != pid, var host = apps[owner], !host.id.hasPrefix("com.apple.WebKit.") {
            host.web_audio = true
            return host
        }
        // 没认出宿主就保留独立的滑块。进程号复用时，旧音量不会串到新进程。
        return Source(id: "webkit.\(pid).\(object)",name:"WebKit · \(pid)",path:nil,web_audio:true)
    }

    static func identify(_ pid: pid_t, _ bundle: String, _ regular: [pid_t: Source], _ object: UInt32) -> Source? {
        if bundle.hasPrefix("com.apple.WebKit.") || bundle == "com.apple.WebKit" {
            let owner = webkit_owner_pid(pid)
            if owner > 1, regular[owner] == nil,
               let host = NSRunningApplication(processIdentifier: owner),
               host.activationPolicy == .accessory, host.bundleURL?.pathExtension == "app",
               let app = app_source(host) {
                return web_source(pid,owner,object,[owner:app])
            }
            return web_source(pid,owner > 1 ? owner : parent_pid(pid),object,regular)
        }
        if let source = regular[pid] { return source }
        var parent = parent_pid(pid)
        for _ in 0..<6 where parent > 1 {
            if let source = regular[parent] { return source }
            parent = parent_pid(parent)
        }
        var bytes = [CChar](repeating: 0, count: 4096)
        let path = executable_path(pid, &bytes, Int32(bytes.count)) > 0 ? String(cString: bytes) : ""
        if let end = path.range(of: ".app/") {
            let root = String(path[..<end.lowerBound]) + ".app"
            if let match = regular.values.first(where: { $0.path == root }) { return match }
            if let key = Bundle(path: root)?.bundleIdentifier {
                return Source(id: key, name: FileManager.default.displayName(atPath: root).replacingOccurrences(of: ".app", with: ""), path: root)
            }
        }
        if let match = regular.values.filter({ bundle == $0.id || bundle.hasPrefix($0.id+".") })
            .max(by: { $0.id.count < $1.id.count }) { return match }
        let app = NSRunningApplication(processIdentifier: pid)
        let fallback = URL(fileURLWithPath: path).lastPathComponent
        let label = app?.localizedName ?? (path.isEmpty ? bundle : fallback)
        guard !label.isEmpty, !["coreaudiod","audiomxd","audioaccessoryd"].contains(label) else { return nil }
        return Source(id: bundle.isEmpty ? "process."+path : bundle, name: label, path: app?.bundleURL?.path)
    }

    static func scan(_ output: Output?, _ processes: [UInt32], expanded: Bool) -> [Source] {
        var regular = [pid_t: Source]()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let src = app_source(app) { regular[app.processIdentifier] = src }
        }
        var grouped = [String: Source]()
        if expanded {
            for src in regular.values { grouped[src.id] = src }
        }
        for id in processes {
            let pid = HAL.pid(id)
            guard pid > 1, pid != getpid() else { continue }
            let devices = HAL.ids(id,kAudioProcessPropertyDevices,HAL.out)
            let running = HAL.playing(id)
            guard running || !devices.isEmpty else { continue }
            let bundle = HAL.string(id,kAudioProcessPropertyBundleID)
            guard let item = identify(pid,bundle,regular,id), item.id != Bundle.main.bundleIdentifier else { continue }
            var group = grouped[item.id] ?? item
            if item.web_audio && running { group.web_audio = true }
            if let output, devices.isEmpty || devices.contains(output.id) {
                group.ids.append(id)
                group.active = group.active || running
            } else if running { group.elsewhere = true }
            grouped[item.id] = group
        }
        return grouped.values.map { item in
            var src = item
            src.ids.sort()
            if src.active { src.elsewhere = false }
            return src
        }.sorted {
            if $0.active != $1.active { return $0.active }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

struct Plan: Equatable {
    let output: Output
    let ids: [UInt32]
    let gain: Float
}

// 所有设备的创建和释放都在同一个队列里，权限弹窗和设备响应不会卡住滑块。
final class Engine {
    private let queue = DispatchQueue(label:"local.lqx.FenYin.engine",qos:.userInitiated)
    private var routes = [String: Route]()
    private var failures = [String: (Plan, String)]()
    func apply(_ plans: [String: Plan], retry: Bool = false, completion: @escaping ([String:String]) -> Void) {
        queue.async { [self] in
            if retry { failures.removeAll() }
            failures = failures.filter { plans[$0.key] == $0.value.0 }
            for (key, route) in routes {
                guard let plan = plans[key], plan.output == route.output, plan.ids == route.ids else {
                    route.close(); routes[key] = nil; continue
                }
                if !route.healthy {
                    route.close(); routes[key] = nil
                    failures[key] = (plan,"未收到音频，请检查权限后重试")
                } else { route.update(plan.gain) }
            }
            for (key, plan) in plans where routes[key] == nil && failures[key] == nil {
                let route = Route(plan.output, plan.ids)
                do {
                    try route.start(plan.gain)
                    routes[key] = route
                } catch {
                    route.close()
                    failures[key] = (plan,String(describing:error))
                }
            }
            let messages = failures.mapValues { $0.1 }
            DispatchQueue.main.async { completion(messages) }
        }
    }
    func stop() {
        queue.sync {
            routes.values.forEach { $0.close() }
            routes.removeAll()
        }
    }
}

// 只在音频进程发生变化时更新监听器。菜单收起、音量全为原声时解除所有监听。
final class Watcher {
    private var registered: [UInt32: [UInt32]] = [:]
    private let callback: AudioObjectPropertyListenerBlock
    init(_ changed: @escaping () -> Void) {
        callback = { _,_ in changed() }
    }
    func watch(_ processes: [UInt32], output: Output?) {
        var next = [UInt32:[UInt32]]()
        next[HAL.system] = [kAudioHardwarePropertyDefaultOutputDevice,kAudioHardwarePropertyProcessObjectList]
        if let output { next[output.id] = [kAudioDevicePropertyNominalSampleRate] }
        for pid in processes where HAL.pid(pid) != getpid() {
            next[pid] = [kAudioProcessPropertyIsRunningOutput,kAudioProcessPropertyDevices]
        }
        sync(next)
    }
    func clear() { sync([:]) }
    private func sync(_ next: [UInt32:[UInt32]]) {
        for (id,keys) in registered where next[id] != keys {
            for key in keys {
                var addr = HAL.address(key, key == kAudioProcessPropertyDevices ? HAL.out : kAudioObjectPropertyScopeGlobal)
                AudioObjectRemovePropertyListenerBlock(id,&addr,.main,callback)
            }
        }
        for (id,keys) in next where registered[id] != keys {
            for key in keys {
                var addr = HAL.address(key, key == kAudioProcessPropertyDevices ? HAL.out : kAudioObjectPropertyScopeGlobal)
                AudioObjectAddPropertyListenerBlock(id,&addr,.main,callback)
            }
        }
        registered = next
    }
}

final class Mixer {
    var sources = [Source]()
    var levels = [String:Level]()
    var output: Output?
    var errors = [String:String]()
    var expanded = false
    var visible = false
    var refresh: (() -> Void)?
    private var pending = false
    private var stopped = false
    private var timer: Timer?
    private var sequence = 0
    private let engine = Engine()
    private let defaults_key = "FenYin.levels.v1"
    private lazy var watcher = Watcher { [weak self] in self?.schedule() }
    private var observations = [NSObjectProtocol]()
    var shown: [Source] { sources.filter { $0.active || $0.elsewhere || levels[$0.id] != nil || expanded } }
    var plans: [String:Plan] {
        var result = [String:Plan]()
        guard let output else { return result }
        for item in sources where item.active && !item.ids.isEmpty {
            if let level = levels[item.id], level.gain < 1 {
                result[item.id] = Plan(output: output, ids:item.ids, gain:level.gain)
            }
        }
        return result
    }
    func start() {
        if let data = UserDefaults.standard.data(forKey:defaults_key),
           let saved = try? JSONDecoder().decode([String:Level].self,from:data) {
            levels = saved.filter { (0...100).contains($0.value.volume) && !$0.key.hasPrefix("webkit.") }
        }
        for notification in [NSWorkspace.didLaunchApplicationNotification,NSWorkspace.didTerminateApplicationNotification,NSWorkspace.didWakeNotification] {
            observations.append(NSWorkspace.shared.notificationCenter.addObserver(forName:notification,object:nil,queue:.main) { [weak self] _ in self?.schedule() })
        }
        if !levels.isEmpty { scan() }
    }
    func schedule() {
        guard !pending, !stopped, visible || !levels.isEmpty else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline:.now()+0.07) { [weak self] in
            self?.pending = false
            self?.scan()
        }
    }
    func set_visible(_ value: Bool) {
        visible = value
        if !value { refresh = nil; expanded = false }
        scan()
    }
    func scan() {
        guard !stopped else { return }
        guard visible || !levels.isEmpty else {
            watcher.clear()
            timer?.invalidate(); timer = nil
            sources.removeAll()
            return
        }
        let device = Output.current()
        let processes = HAL.processes
        watcher.watch(processes,output:device)
        let items = Discovery.scan(device,processes,expanded:visible)
        let changed = output != device || items != sources
        if changed {
            // 只有原来独立控制的同一个音频对象找到了归属，才把临时设置转到应用。
            for old in sources where old.id.hasPrefix("webkit.") {
                guard let value = levels[old.id], !items.contains(where: { $0.id == old.id }) else { continue }
                levels[old.id] = nil
                if let host = items.first(where: { src in
                    src.web_audio && !src.id.hasPrefix("webkit.") && src.ids.contains(where:old.ids.contains)
                }), levels[host.id] == nil {
                    levels[host.id] = value
                    store_levels()
                }
            }
            output = device; sources = items
            refresh?()
        }
        if changed || !levels.isEmpty { reconcile() }
        // 少数设备在睡眠唤醒时会漏发通知。有保存的设置时才定期复查。
        if !levels.isEmpty && timer == nil {
            let check = Timer(timeInterval:5,repeats:true) { [weak self] _ in self?.scan() }
            check.tolerance = 1
            RunLoop.main.add(check,forMode:.common); timer = check
        } else if levels.isEmpty {
            timer?.invalidate(); timer = nil
        }
    }
    func reconcile(_ retry: Bool = false) {
        sequence += 1
        let request = sequence
        engine.apply(plans,retry:retry) { [weak self] messages in
            guard let self, request == sequence else { return }
            if errors != messages { errors = messages; refresh?() }
        }
    }
    func change(_ key: String, _ level: Level) {
        guard (levels[key] ?? Level()) != level else { return }
        let idle = levels.isEmpty
        levels[key] = level == Level() ? nil : level
        save()
        if idle != levels.isEmpty { schedule() }
    }
    func reset() { levels.removeAll(); save(); scan() }
    private func store_levels() {
        let saved = levels.filter { !$0.key.hasPrefix("webkit.") }
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey:defaults_key)
    }
    func save() { store_levels(); reconcile(); refresh?() }
    func stop() {
        stopped = true; timer?.invalidate(); watcher.clear()
        observations.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        engine.stop()
    }
}
