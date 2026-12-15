import Foundation
import AppKit
import CoreAudio

@main
enum Tests {
    static func main() {
        let safari = Source(id:"com.apple.Safari",name:"Safari",path:nil)
        let other = Source(id:"test.other",name:"Other",path:nil)
        let apps: [pid_t: Source] = [42:safari,58:other]
        let a = Discovery.web_source(80,42,100,apps)
        let b = Discovery.web_source(81,42,101,apps)
        let c = Discovery.web_source(82,58,102,apps)
        precondition(a.id == safari.id && a.id == b.id && a.web_audio)
        precondition(c.id == other.id && c.id != a.id)
        for invalid: pid_t in [1,0,-1,80,100] {
            let src = Discovery.web_source(80,invalid,102,apps)
            precondition(src.id == "webkit.80.102")
            precondition(Discovery.web_source(80,invalid,103,apps).id != src.id)
        }
        let mixer = Mixer()
        mixer.output = Output(id:42,uid:"test",name:"test",rate:48000)
        mixer.sources = [Source(id:a.id,name:a.name,path:nil,ids:[100,101],active:true,web_audio:true),c]
        mixer.levels = [a.id:Level(volume:30)]
        precondition(mixer.plans[safari.id]?.ids == [100,101] && mixer.plans[safari.id]?.gain == 0.3)
        precondition(mixer.plans.count == 1)
        print("PASS: per-app grouping, separate hosts, unknown owners, PID reuse, saved gain")
        if CommandLine.arguments.contains("--live") {
            let processes = HAL.processes
            let matched = Discovery.scan(Output.current(),processes,expanded:true)
            for id in processes where HAL.string(id,kAudioProcessPropertyBundleID).hasPrefix("com.apple.WebKit.") && HAL.playing(id) {
                let pid = HAL.pid(id)
                let rows = matched.filter { $0.ids.contains(id) }
                precondition(rows.count == 1 && rows[0].web_audio)
                let owner = webkit_owner_pid(pid)
                let owner_app = NSRunningApplication(processIdentifier:owner)
                if let owner_app, owner_app.activationPolicy == .regular {
                    precondition(rows[0].id == owner_app.bundleIdentifier)
                    precondition(matched.filter { $0.id == rows[0].id }.count == 1)
                }
                print("live WebKit",pid,"=>",owner,rows[0].id,"active:",rows[0].active)
            }
            print("Live scan: active apps",matched.filter(\.active).count)
        }
    }
}
