import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    var status: NSStatusItem!
    let popover = NSPopover()
    let mixer = Mixer()
    var testing = false
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--verify-audio") {
            testing = true
            DispatchQueue.global(qos:.userInitiated).async {
                do { try AudioCheck.run() }
                catch { FileHandle.standardOutput.write(Data("FAIL \(error)\n".utf8)) }
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            return
        }
        status = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        if let button = status.button {
            let image = NSImage(systemSymbolName:"slider.vertical.3",accessibilityDescription:"分音")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "分音 · 调节各应用音量"
            button.target = self
            button.action = #selector(toggle)
        }
        mixer.start()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { self.show() }
    }
    func show() {
        guard let button = status?.button else { return }
        guard !popover.isShown else { return }
        mixer.set_visible(true)
        let panel = Panel(mixer)
        panel.resize = { [weak self] size in self?.popover.contentSize = size }
        panel.loadViewIfNeeded()
        popover.contentViewController = panel
        popover.contentSize = panel.preferredContentSize
        NSApp.activate(ignoringOtherApps:true)
        popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
        popover.contentViewController?.view.window?.makeKey()
    }
    @objc func toggle() { if popover.isShown { popover.performClose(nil) } else { show() } }
    func popoverDidClose(_ notification: Notification) {
        mixer.set_visible(false)
        popover.contentViewController = nil
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !testing { show() }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) { if !testing { mixer.stop() } }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
