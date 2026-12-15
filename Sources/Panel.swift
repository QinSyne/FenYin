import AppKit

private func label(_ title: String, _ size: CGFloat = 12, _ weight: NSFont.Weight = .regular,
                   color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString:title)
    field.font = .systemFont(ofSize:size,weight:weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    return field
}

private func action_button(_ title: String, _ target: AnyObject, _ action: Selector, icon: String? = nil) -> NSButton {
    let button = NSButton(title:title,target:target,action:action)
    button.isBordered = false
    button.bezelStyle = .inline
    button.font = .systemFont(ofSize:12,weight:.medium)
    button.setAccessibilityLabel(title)
    if let icon {
        button.image = NSImage(systemSymbolName:icon,accessibilityDescription:title)
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = title
    } else {
        button.contentTintColor = .systemBlue
        button.attributedTitle = NSAttributedString(string:title,attributes:[
            .foregroundColor:NSColor.systemBlue,.font:NSFont.systemFont(ofSize:12,weight:.medium)])
    }
    return button
}

private class Canvas: NSView {
    override var isFlipped: Bool { true }
    func put(_ view: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        addSubview(view)
        view.frame = NSRect(x:x,y:y,width:w,height:h)
    }
}

private final class Row: Canvas {
    private let icon = NSImageView()
    private let name = label("",13,.medium)
    private let status = label("",10,color:.secondaryLabelColor)
    private let value = label("",12,.medium,color:.systemBlue)
    private let slider = NSSlider()
    private lazy var speaker = action_button("静音",self,#selector(mute),icon:"speaker.wave.2.fill")
    private weak var mixer: Mixer?
    private var key = ""
    private var stored_path: String?
    private var current = Level()
    static let reuse = NSUserInterfaceItemIdentifier("volume-row")
    init() {
        super.init(frame:NSRect(x:0,y:0,width:330,height:62))
        identifier = Row.reuse
        put(icon,12,12,38,38)
        icon.imageScaling = .scaleProportionallyUpOrDown
        put(name,60,9,160,20)
        put(status,171,11,60,16)
        put(value,225,10,49,18)
        value.alignment = .right
        value.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        slider.minValue = 0; slider.maxValue = 100
        slider.target = self; slider.action = #selector(adjust)
        slider.isContinuous = true; slider.controlSize = .small
        put(slider,59,30,218,22)
        speaker.symbolConfiguration = .init(pointSize:15,weight:.medium)
        put(speaker,284,14,34,34)
    }
    required init?(coder:NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x:61,y:bounds.height-0.5,width:bounds.width-61,height:0.5).fill()
    }
    func configure(_ source:Source, _ mixer:Mixer) {
        self.mixer = mixer
        if key != source.id || stored_path != source.path {
            key = source.id; stored_path = source.path
            if let path = source.path {
                icon.image = NSWorkspace.shared.icon(forFile:path)
            } else {
                icon.image = NSImage(systemSymbolName:source.web_audio ? "globe" : "waveform.circle.fill",accessibilityDescription:nil)
            }
            slider.setAccessibilityLabel(source.name+"音量")
        }
        name.stringValue = source.name
        let web = source.web_audio && !key.hasPrefix("webkit.")
        let detail = source.active ? (web ? "网页音频" : "") : (source.elsewhere ? "其他设备" : "待播放")
        status.stringValue = detail
        status.textColor = source.active ? .systemTeal : .secondaryLabelColor
        let width: CGFloat = detail.isEmpty ? 161 : 110
        name.frame.size.width = width
        status.frame.origin.x = 65+width
        toolTip = web ? "已合并 \(source.name) 的 WebKit 音频" : source.name
        display_level(mixer.levels[key] ?? Level())
    }
    private func display_level(_ level:Level) {
        current = level
        let silent = level.muted || level.volume == 0
        value.stringValue = level.muted ? "已静音" : "\(level.volume)%"
        value.textColor = silent ? .secondaryLabelColor : .systemBlue
        if slider.integerValue != level.volume { slider.integerValue = level.volume }
        slider.trackFillColor = silent ? .tertiaryLabelColor : .systemBlue
        let symbol = silent ? "speaker.slash.fill" : (level.volume < 45 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
        let text = silent ? "取消静音" : "静音"
        speaker.image = NSImage(systemSymbolName:symbol,accessibilityDescription:text)
        speaker.setAccessibilityLabel(text)
        speaker.toolTip = text
        speaker.contentTintColor = silent ? .systemOrange : .secondaryLabelColor
    }
    @objc private func adjust() { mixer?.change(key,Level(volume:Int(slider.doubleValue.rounded()))) }
    @objc private func mute() {
        var next = current; next.toggle()
        mixer?.change(key,next)
    }
    override func menu(for event:NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for amount in [100,75,50,25] {
            let title = amount == 100 ? "恢复原声" : "调至 \(amount)%"
            let item = menu.addItem(withTitle:title,action:#selector(preset(_:)),keyEquivalent:"")
            item.tag = amount; item.target = self
        }
        return menu
    }
    @objc private func preset(_ item:NSMenuItem) { mixer?.change(key,Level(volume:item.tag)) }
}

final class Panel: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    let mixer: Mixer
    var resize: ((NSSize) -> Void)?
    private let device = label("",11,color:.secondaryLabelColor)
    private let heading = label("应用音量",12,.medium,color:.secondaryLabelColor)
    private let footer = label("",12,color:.secondaryLabelColor)
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private let empty = label("播放声音后，应用会自动出现在这里",13,color:.secondaryLabelColor)
    private let failure = label("",11,color:.systemOrange)
    private lazy var expand = action_button("显示全部应用",self,#selector(toggle_all))
    private lazy var reset = action_button("全部恢复",self,#selector(restore))
    private lazy var retry = action_button("重试",self,#selector(try_again))
    private lazy var help = action_button("使用帮助",self,#selector(toggle_help),icon:"questionmark.circle")
    private var items = [Source]()
    private var tips = false
    private let body = Canvas()
    private let info = Canvas()
    init(_ mixer:Mixer) { self.mixer = mixer; super.init(nibName:nil,bundle:nil) }
    required init?(coder:NSCoder) { nil }
    override func loadView() {
        let root = Canvas(frame:NSRect(x:0,y:0,width:362,height:286))
        view = root
        let icon = NSImageView(image:NSImage(named:"Mark") ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        root.put(icon,13,10,46,46)
        root.put(label("分音",18,.semibold),65,12,175,23)
        root.put(device,65,36,209,16)
        root.put(help,277,16,32,32)
        let quit = action_button("退出分音，恢复所有应用原声",self,#selector(quit_app),icon:"power")
        root.put(quit,312,16,32,32)
        for button in [help,quit] { button.symbolConfiguration = .init(pointSize:16,weight:.medium) }
        root.put(body,0,62,362,222)
        body.put(heading,18,4,135,18)
        expand.alignment = .right
        body.put(expand,173,1,171,23)
        let column = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("sound"))
        column.width = 330; column.resizingMask = [.autoresizingMask]
        table.addTableColumn(column)
        table.rowHeight = 62; table.intercellSpacing = .zero; table.headerView = nil
        table.selectionHighlightStyle = .none; table.backgroundColor = .clear
        table.focusRingType = .none
        table.style = .plain
        table.delegate = self; table.dataSource = self
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = table
        body.put(scroll,16,31,330,124)
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 14; scroll.layer?.masksToBounds = true
        empty.alignment = .center
        body.put(empty,23,78,316,22)
        body.put(footer,18,166,225,20)
        body.put(reset,260,165,84,23)
        reset.alignment = .right
        body.put(failure,18,192,275,19)
        body.put(retry,297,191,47,22)
        root.put(info,0,62,362,221)
        info.put(label("调节应用音量",14,.semibold),18,4,325,22)
        let notes = label("100% 保留原声。点击喇叭静音，再点恢复。右键点击应用名可选常用音量。\n\n只调节默认输出设备。网页音频会归到所属应用，无法确认时单独显示 WebKit。\n\n首次调节请允许系统音频录制。声音只在本机处理，不保存、不上传。",12)
        notes.lineBreakMode = .byWordWrapping; notes.maximumNumberOfLines = 0
        info.put(notes,18,26,325,155)
        let settings = action_button("打开系统音频录制设置 ↗",self,#selector(open_settings))
        info.put(settings,15,185,160,24)
        info.put(label("分音 1.1",11,color:.tertiaryLabelColor),291,189,56,18)
        mixer.refresh = { [weak self] in self?.update() }
        update()
    }
    private func apply_color() {
        scroll.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.68).cgColor
    }
    func update() {
        apply_color()
        device.stringValue = mixer.output?.name ?? "暂无输出设备"
        info.isHidden = !tips; body.isHidden = tips
        let next = mixer.shown
        if items != next {
            items = next
            table.reloadData()
        } else {
            table.enumerateAvailableRowViews { row, index in
                if self.items.indices.contains(index), let item = row.view(atColumn:0) as? Row {
                    item.configure(self.items[index],self.mixer)
                }
            }
        }
        empty.isHidden = !items.isEmpty
        heading.stringValue = mixer.expanded ? "已打开的应用" : "应用音量"
        let title = mixer.expanded ? "仅显示播放中和已调节" : "显示全部应用"
        if expand.attributedTitle.string != title {
            expand.attributedTitle = NSAttributedString(string:title,attributes:[.foregroundColor:NSColor.systemBlue,.font:NSFont.systemFont(ofSize:12,weight:.medium)])
            expand.setAccessibilityLabel(title)
        }
        let h = CGFloat(items.isEmpty ? 115 : min(6,items.count)*62)
        let has_error = !mixer.errors.isEmpty
        let height: CGFloat = tips ? 283 : 62+31+h+(has_error ? 73 : 46)
        if preferredContentSize.height != height {
            let size = NSSize(width:362,height:height)
            body.frame.size.height = 31+h+73
            scroll.frame.size.height = h
            footer.frame.origin.y = 42+h; reset.frame.origin.y = 40+h
            failure.frame.origin.y = 67+h; retry.frame.origin.y = 65+h
            resize?(size); preferredContentSize = size
            if view.window == nil { view.setFrameSize(size) }
        }
        let count = max(0,mixer.plans.count - mixer.errors.count)
        footer.stringValue = count>0 ? "正在调节 \(count) 个应用" : "100% 为应用原声"
        reset.isEnabled = !mixer.levels.isEmpty
        reset.alphaValue = reset.isEnabled ? 1 : 0.45
        failure.isHidden = !has_error; retry.isHidden = !has_error
        if let error = mixer.errors.first {
            let name = items.first { $0.id == error.key }?.name ?? "应用"
            failure.stringValue = "\(name) · \(error.value)"
            failure.toolTip = failure.stringValue
        }
    }
    func numberOfRows(in tableView:NSTableView) -> Int { items.count }
    func tableView(_ tableView:NSTableView,shouldSelectRow row:Int) -> Bool { false }
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int) -> NSView? {
        let view = tableView.makeView(withIdentifier:Row.reuse,owner:self) as? Row ?? Row()
        view.configure(items[row],mixer)
        return view
    }
    @objc private func toggle_all() {
        mixer.expanded.toggle(); update()
        if !items.isEmpty { table.scrollRowToVisible(0) }
    }
    @objc private func toggle_help() {
        tips.toggle()
        let text = tips ? "返回" : "使用帮助"
        help.image = NSImage(systemSymbolName:tips ? "xmark.circle" : "questionmark.circle",accessibilityDescription:text)
        help.toolTip = text; help.setAccessibilityLabel(text)
        update()
    }
    @objc private func try_again() { mixer.reconcile(true) }
    @objc private func restore() { mixer.reset() }
    @objc private func quit_app() { NSApp.terminate(nil) }
    @objc private func open_settings() {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
