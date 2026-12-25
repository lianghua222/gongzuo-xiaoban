//
//  定时音乐 —— 极简本地定时播放器（macOS 原生，无第三方依赖）
//  用法：粘贴音频直链 -> 设定时间 -> 到点自动播放
//

import Cocoa
import AVFoundation
import SystemConfiguration
import CryptoKit

/// 支持把本地音频文件直接拖进窗口
final class DropView: NSView {

    var onDropFile: ((URL) -> Void)?

    private let audioExts: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "aif",
                                          "flac", "ogg", "caf", "mp4", "m4v", "m3u8"]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    private func audioURL(from info: NSDraggingInfo) -> URL? {
        guard let items = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                             options: nil) as? [URL],
              let url = items.first else { return nil }
        return audioExts.contains(url.pathExtension.lowercased()) ? url : nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return audioURL(from: sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = audioURL(from: sender) else { return false }
        onDropFile?(url)
        return true
    }

    // MARK: 柔和渐变背景（随系统深浅色自适应）

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua

        // 对角渐变：淡天蓝 → 淡薰衣草
        let topColor = isDark
            ? NSColor(srgbRed: 0.11, green: 0.13, blue: 0.19, alpha: 1)
            : NSColor(srgbRed: 0.906, green: 0.945, blue: 1.0, alpha: 1)
        let bottomColor = isDark
            ? NSColor(srgbRed: 0.15, green: 0.12, blue: 0.19, alpha: 1)
            : NSColor(srgbRed: 0.973, green: 0.933, blue: 0.984, alpha: 1)
        NSGradient(starting: topColor, ending: bottomColor)?
            .draw(in: bounds, angle: -60)

        // 三个径向柔光斑，制造层次感
        let w = bounds.width, h = bounds.height
        let blobs: [(NSPoint, CGFloat, NSColor)] = [
            (NSPoint(x: w * 0.95, y: h * 0.94), w * 0.42,
             NSColor.systemBlue.withAlphaComponent(isDark ? 0.16 : 0.11)),
            (NSPoint(x: w * 0.04, y: h * 0.08), w * 0.34,
             NSColor.systemPink.withAlphaComponent(isDark ? 0.14 : 0.09)),
            (NSPoint(x: w * 0.30, y: h * 0.90), w * 0.22,
             NSColor.systemTeal.withAlphaComponent(isDark ? 0.12 : 0.08)),
        ]
        for (center, radius, color) in blobs {
            // 同心圆叠绘：中心最浓、向外逐层淡出，形成柔光斑
            let steps = 36
            let baseAlpha = color.alphaComponent
            for i in stride(from: steps, through: 1, by: -1) {
                let f = CGFloat(i) / CGFloat(steps)          // 1 = 最外圈
                let r2 = radius * f
                let rect = NSRect(x: center.x - r2, y: center.y - r2,
                                  width: r2 * 2, height: r2 * 2)
                color.withAlphaComponent(baseAlpha * pow(1 - f, 1.6)).setFill()
                NSBezierPath(ovalIn: rect).fill()
            }
        }
    }
}

/// 可拖动的进度条：区分「拖动中」与「松手」，避免自动刷新和拖动打架
final class SeekSlider: NSSlider {

    var onBeginScrub: (() -> Void)?
    var onEndScrub: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onBeginScrub?()
        super.mouseDown(with: event)   // 内部会持续发送 action
        onEndScrub?()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var player = AVPlayer()
    private var ticker: Timer?
    private var lastFiredKey = ""

    private let urlField = NSTextField()
    private let loopCheck = NSButton(checkboxWithTitle: "单曲循环", target: nil, action: nil)
    private let volumeSlider = NSSlider()
    private let statusLabel = NSTextField(labelWithString: "待机中")

    // 进度条
    private let seekSlider = SeekSlider()
    private let curTimeLabel = NSTextField(labelWithString: "--:--")
    private let durTimeLabel = NSTextField(labelWithString: "--:--")
    private var isScrubbing = false
    private var timeObserver: Any?

    private let defaults = UserDefaults.standard

    // 网页链接解析（yt-dlp）
    private var ytdlpPath: String?
    private var ytdlpChecked = false
    private var downloadTask: Process?
    private var isDownloading = false
    private var pendingPathLine: String?
    private var downloadingHash: String?
    private var downloadKey: String?
    private var startedProgressive = false
    private var pollTimer: Timer?

    // MARK: - 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        migrateLegacyDataIfNeeded()
        buildMenu()
        buildWindow()
        restoreSettings()
        cleanOldCache()
        startTicker()
        NSApp.activate(ignoringOtherApps: true)

        // 播放进度刷新（0.5 秒一次）
        installTimeObserver()

        // 调试用：DUMPUI=1 启动时输出布局并渲染 PNG 后退出
        if ProcessInfo.processInfo.environment["DUMPUI"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                // 调试辅助：RADIOEXPAND=1 展开电台区；RADIOSEL=1 模拟选中「中国之声」
                let env = ProcessInfo.processInfo.environment
                if env["RADIOEXPAND"] == "1" {
                    self.radioExpanded = true
                    for b in self.radioButtons { b.isHidden = false }
                    if env["RADIOSEL"] == "1" { self.activeRadio = "中国之声" }
                    self.refreshRadioStates()
                    self.fitWindowHeight()
                }
                NSApp.appearance = NSAppearance(named: .aqua)
                print("FIRSTRESPONDER:", String(describing: self.window.firstResponder))
                print("DEFAULTBTN:", self.window.defaultButtonCell?.title ?? "nil")
                if let v = self.window.contentView {
                    v.layoutSubtreeIfNeeded()
                    v.wantsLayer = true
                    v.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                    dumpView(v, depth: 0)
                    if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: rep)
                        if let data = rep.representation(using: .png, properties: [:]) {
                            try? data.write(to: URL(fileURLWithPath: "/tmp/ui.png"))
                        }
                    }
                }
                NSApp.terminate(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false    // 关掉窗口不退出，闹钟继续守着
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window.makeKeyAndOrderFront(nil) }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let o = timeObserver { player.removeTimeObserver(o) }
        saveSettings()
    }

    // MARK: - 菜单（保证输入框可用 Cmd+V 粘贴）

    private func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 工作小伴",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "隐藏 工作小伴", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出 工作小伴", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    // MARK: - 界面

    private func makeLabel(_ text: String,
                          size: CGFloat,
                          weight: NSFont.Weight = .regular,
                          color: NSColor = .labelColor) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color
        // 限制内在宽度：textField 默认用整行文本算 intrinsicContentSize，
        // 一旦内容很长会把整个窗口撑宽；固定后超长文本按 lineBreakMode 截断。
        l.preferredMaxLayoutWidth = 420
        l.lineBreakMode = .byTruncatingTail
        return l
    }

    private func makeRow(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = spacing
        s.alignment = .centerY
        return s
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 358),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered,
                          defer: false)
        window.title = "工作小伴"
        window.isReleasedWhenClosed = false
        window.center()
        // 锁死宽度：防止超长文本（如解析报错）的 intrinsicContentSize 把窗口横向撑大
        window.minSize = NSSize(width: 470, height: 280)
        window.maxSize = NSSize(width: 470, height: 900)
        // 标题栏透明并与背景色衔接，整个窗口呈现一体的渐变
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0.11, green: 0.13, blue: 0.19, alpha: 1)
                : NSColor(srgbRed: 0.906, green: 0.945, blue: 1.0, alpha: 1)
        }
        window.isMovableByWindowBackground = true   // 按住空白处即可拖动窗口
        window.contentView = DropView(frame: NSRect(x: 0, y: 0, width: 470, height: 358))

        guard let content = window.contentView else { return }
        content.wantsLayer = true

        // 拖拽本地音频文件到窗口即可播放
        if let drop = content as? DropView {
            drop.onDropFile = { [weak self] url in
                guard let self = self else { return }
                self.urlField.stringValue = url.path
                self.playNow()
            }
        }

        // 标题
        let title = makeLabel("工作小伴", size: 20, weight: .semibold)
        let subtitle = makeLabel("粘贴音乐链接 · 一键播放 · 进度条随意拖动",
                                size: 11.5,
                                color: .secondaryLabelColor)

        // 地址区
        let urlTitle = makeLabel("音乐地址", size: 12, weight: .medium, color: .secondaryLabelColor)
        urlField.placeholderString = "https://example.com/song.mp3"
        urlField.font = NSFont.systemFont(ofSize: 13)
        urlField.target = self
        urlField.action = #selector(playNow)

        let hint = makeLabel("音频直链 / 本地文件可直接播放；YouTube、B站等网页链接会自动解析并缓存",
                             size: 10.5,
                             color: .tertiaryLabelColor)
        hint.lineBreakMode = .byTruncatingTail

        // 最近使用过的地址（最多 3 个，点击即播）
        var histBtns: [NSButton] = []
        for i in 0..<3 {
            let b = NSButton(title: "—", target: self, action: #selector(historyClicked(_:)))
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = NSFont.systemFont(ofSize: 10.5)
            b.tag = i
            b.lineBreakMode = .byTruncatingMiddle
            b.isEnabled = false
            b.widthAnchor.constraint(equalToConstant: 116).isActive = true
            histBtns.append(b)
        }
        historyButtons = histBtns
        let histLabel = makeLabel("最近", size: 12, weight: .medium, color: .secondaryLabelColor)
        let historyRow = makeRow([histLabel] + histBtns, spacing: 6)
        historyRow.setCustomSpacing(8, after: histLabel)

        // 收音机：与 5 个电台同一排；默认只显示「收音机 ▸」，展开后电台并排在它右侧
        radioToggleBtn = NSButton(title: "收音机 ▸", target: self, action: #selector(toggleRadio))
        radioToggleBtn.bezelStyle = .rounded
        radioToggleBtn.controlSize = .small
        radioToggleBtn.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        radioToggleBtn.toolTip = "展开 / 收起内置电台"
        radioToggleBtn.widthAnchor.constraint(equalToConstant: 84).isActive = true

        var radioBtns: [NSButton] = []
        for (name, _) in radioStations {
            let b = NSButton(title: name, target: self, action: #selector(radioClicked(_:)))
            b.setButtonType(.pushOnPushOff)      // 选中时保持“亮着”
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            b.toolTip = "点击收听，再次点击停止"
            b.isHidden = true                    // 默认折叠
            b.widthAnchor.constraint(equalToConstant: 62).isActive = true
            radioBtns.append(b)
        }
        radioButtons = radioBtns
        radioRow = makeRow([radioToggleBtn] + radioBtns, spacing: 4)

        // 控制区
        let playBtn = NSButton(title: "立即播放", target: self, action: #selector(playNow))
        playBtn.bezelStyle = .rounded
        // 不设 keyEquivalent="\r"：那是「默认按钮」，会被系统渲染成蓝色高亮。
        // 回车播放仍可用（地址栏自己的 action 就是 playNow）。
        playBtn.keyEquivalent = ""

        let stopBtn = NSButton(title: "停止", target: self, action: #selector(stopPlayback))
        stopBtn.bezelStyle = .rounded

        loopCheck.state = .off
        loopCheck.target = self
        loopCheck.action = #selector(saveSettings)

        let installBtn = NSButton(title: "安装解析组件", target: self, action: #selector(installHelper))
        installBtn.bezelStyle = .rounded
        installBtn.toolTip = "安装 yt-dlp，用于解析 YouTube / B站 等网页链接"

        let buttonRow = makeRow([playBtn, stopBtn, installBtn, loopCheck], spacing: 10)
        playBtn.widthAnchor.constraint(equalToConstant: 88).isActive = true
        stopBtn.widthAnchor.constraint(equalToConstant: 62).isActive = true
        installBtn.widthAnchor.constraint(equalToConstant: 108).isActive = true

        // 播放进度
        seekSlider.isContinuous = true
        seekSlider.minValue = 0
        seekSlider.maxValue = 1
        seekSlider.doubleValue = 0
        seekSlider.isEnabled = false
        seekSlider.target = self
        seekSlider.action = #selector(seekChanged)
        seekSlider.onBeginScrub = { [weak self] in
            self?.isScrubbing = true
        }
        seekSlider.onEndScrub = { [weak self] in
            guard let self = self else { return }
            self.isScrubbing = false
            self.commitSeek()
        }
        seekSlider.widthAnchor.constraint(equalToConstant: 312).isActive = true

        for l in [curTimeLabel, durTimeLabel] {
            l.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            l.textColor = .secondaryLabelColor
            l.alignment = .center
            l.widthAnchor.constraint(equalToConstant: 46).isActive = true
        }

        let progressRow = makeRow([curTimeLabel, seekSlider, durTimeLabel], spacing: 8)

        // 音量
        volumeSlider.minValue = 0
        volumeSlider.maxValue = 1
        volumeSlider.doubleValue = 0.7
        volumeSlider.target = self
        volumeSlider.action = #selector(volumeChanged)
        volumeSlider.widthAnchor.constraint(equalToConstant: 316).isActive = true

        let volumeRow = makeRow([makeLabel("音量", size: 12, weight: .medium, color: .secondaryLabelColor),
                                 volumeSlider], spacing: 10)
        // 与上方进度条的滑杆左边缘对齐（音量标签右缘 26 → 滑杆起点 52）
        volumeRow.setCustomSpacing(26, after: volumeRow.views[0])

        // 状态栏
        let separator = NSBox()
        separator.boxType = .separator

        statusLabel.font = NSFont.systemFont(ofSize: 11.5)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.preferredMaxLayoutWidth = 420
        statusLabel.cell?.wraps = false

        // 组装
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        root.setViews([title, subtitle, separator, urlTitle, urlField, historyRow, hint,
                       radioRow, buttonRow, progressRow, volumeRow, statusLabel],
                      in: .top)
        rootStack = root

        // 版式微调（须在 setViews 之后设置间距才生效）
        root.setCustomSpacing(2, after: title)
        root.setCustomSpacing(14, after: subtitle)
        root.setCustomSpacing(6, after: urlTitle)
        root.setCustomSpacing(6, after: urlField)
        root.setCustomSpacing(8, after: historyRow)
        root.setCustomSpacing(10, after: hint)
        root.setCustomSpacing(14, after: radioRow)
        root.setCustomSpacing(14, after: buttonRow)
        root.setCustomSpacing(10, after: progressRow)
        root.setCustomSpacing(12, after: volumeRow)

        content.addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),

            separator.widthAnchor.constraint(equalTo: root.widthAnchor),
            urlField.widthAnchor.constraint(equalTo: root.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: root.widthAnchor),
            progressRow.widthAnchor.constraint(equalTo: root.widthAnchor),
        ])

        refreshHistoryButtons()
        refreshRadioStates()
        fitWindowHeight()

        window.makeKeyAndOrderFront(nil)
        // 启动时不把焦点给地址栏：抢焦点会让文字变成蓝底选中态，看起来像「已经点过了」。
        // 窗口变 key 时 AppKit 会自动挑一个 firstResponder，所以要等一拍再清掉。
        window.initialFirstResponder = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.window.makeFirstResponder(nil)
        }

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(itemDidFinish(_:)),
                                               name: .AVPlayerItemDidPlayToEndTime,
                                               object: nil)
    }

    // 内置电台（流地址均已实测可达，直接流式播放，无需解析组件）
    private let radioStations: [(String, String)] = [
        ("中国之声", "https://ngcdn001.cnr.cn/live/zgzs/index.m3u8"),
        ("经济之声", "http://ngcdn002.cnr.cn/live/jjzs/index.m3u8"),
        ("音乐之声", "https://ngcdn001.cnr.cn/live/yyzs/index.m3u8"),
        ("新闻伴音", "https://piccpndali.v.myalicdn.com/audio/cctv13_2.m3u8"),
        ("环球资讯", "https://sk.cri.cn/905.m3u8"),
    ]

    // MARK: - 播放控制

    // 界面控件引用（收音机折叠 / 历史地址）
    private var rootStack: NSStackView!
    private var radioToggleBtn: NSButton!
    private var radioRow: NSStackView!
    private var radioButtons: [NSButton] = []
    private var historyButtons: [NSButton] = []
    private var activeRadio = ""          // 正在收听的电台名，空 = 未在听电台
    private var radioExpanded = false

    private let directAudioExts: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "aif",
                                                "flac", "ogg", "caf", "m3u8", "mp4", "m4v"]

    private func isDirectAudio(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if directAudioExts.contains(ext) { return true }
        if let q = url.query?.lowercased(), q.contains("mime=audio") { return true }
        return false
    }

    @objc private func playNow() {
        var raw = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            statusLabel.stringValue = "请先填入音频地址，或把本地音频文件拖进窗口"
            return
        }
        log("playNow: \(raw)")

        // 一旦走地址播放，就退出电台状态（按钮熄灭）
        if !activeRadio.isEmpty {
            activeRadio = ""
            refreshRadioStates()
        }
        pushHistory(raw)

        // 本地路径（含 ~ 开头）
        if raw.hasPrefix("~") {
            raw = NSString(string: raw).expandingTildeInPath
        }
        if raw.hasPrefix("/") {
            guard FileManager.default.fileExists(atPath: raw) else {
                statusLabel.stringValue = "找不到这个文件：\(raw)"
                return
            }
            startPlayback(URL(fileURLWithPath: raw))
            return
        }

        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "file" else {
            statusLabel.stringValue = "地址无效：需以 http(s):// 开头，或直接填本地文件路径"
            return
        }

        if isDirectAudio(url) {
            startPlayback(url)
        } else {
            playWebLink(url)   // 网页链接：走 yt-dlp 解析并缓存
        }
    }

    @objc private func radioClicked(_ sender: NSButton) {
        guard let idx = radioButtons.firstIndex(of: sender) else { return }
        let name = radioStations[idx].0
        let link = radioStations[idx].1
        guard let url = URL(string: link) else { return }

        // 再次点击当前电台 → 停止（按钮熄灭）
        if activeRadio == name {
            stopPlayback()
            return
        }

        activeRadio = name
        refreshRadioStates()
        // 注意：绝不把电台流写进「音乐地址」栏，否则点「立即播放」会重放电台
        cancelDownload()                 // 取消可能正在进行的网页解析
        startPlayback(url)
        log("radio: \(name) [\(link)]")
        statusLabel.stringValue = "正在收听电台：\(name)"
    }

    @objc private func toggleRadio() {
        radioExpanded.toggle()
        for b in radioButtons { b.isHidden = !radioExpanded }
        updateRadioToggleTitle()
        fitWindowHeight()
    }

    private func updateRadioToggleTitle() {
        let arrow = radioExpanded ? " ▾" : " ▸"
        radioToggleBtn.title = (activeRadio.isEmpty ? "收音机" : "● \(activeRadio)") + arrow
    }

    /// 电台按钮的“亮着”状态：选中项填充强调色 + 白字
    private func refreshRadioStates() {
        for (i, b) in radioButtons.enumerated() {
            let on = (activeRadio == radioStations[i].0)
            b.state = on ? .on : .off
            b.bezelColor = on ? NSColor.controlAccentColor : nil
            b.attributedTitle = NSAttributedString(
                string: radioStations[i].0,
                attributes: [.foregroundColor: on ? NSColor.white : NSColor.labelColor,
                             .font: NSFont.systemFont(ofSize: 11, weight: .medium)])
        }
        updateRadioToggleTitle()
    }

    /// 按内容自适应窗口高度（折叠 / 展开电台时调用）
    private func fitWindowHeight() {
        guard let content = window.contentView, let root = rootStack else { return }
        content.layoutSubtreeIfNeeded()
        let h = root.fittingSize.height + 22 + 16
        window.setContentSize(NSSize(width: 470, height: max(280, h)))
    }

    // MARK: - 最近地址（最多 3 条）

    private var historyURLs: [String] {
        UserDefaults.standard.stringArray(forKey: "historyURLs") ?? []
    }

    private func pushHistory(_ s: String) {
        guard s.lowercased().hasPrefix("http") else { return }
        if radioStations.contains(where: { $0.1 == s }) { return }   // 电台流不占历史
        var list = historyURLs.filter { $0 != s }
        list.insert(s, at: 0)
        UserDefaults.standard.set(Array(list.prefix(3)), forKey: "historyURLs")
        refreshHistoryButtons()
    }

    private func refreshHistoryButtons() {
        let list = historyURLs
        for (i, b) in historyButtons.enumerated() {
            if i < list.count {
                b.title = shortLabel(list[i])
                b.toolTip = list[i]
                b.isEnabled = true
            } else {
                b.title = "—"
                b.toolTip = "暂无记录"
                b.isEnabled = false
            }
        }
    }

    private func shortLabel(_ s: String) -> String {
        guard let u = URL(string: s) else { return String(s.prefix(13)) }
        let name = u.lastPathComponent
        if name.count > 4, name.lowercased() != "index.m3u8" {
            return String(name.prefix(13))
        }
        return u.host.map { String($0.prefix(14)) } ?? String(s.prefix(13))
    }

    @objc private func historyClicked(_ sender: NSButton) {
        let list = historyURLs
        guard sender.tag < list.count else { return }
        urlField.stringValue = list[sender.tag]
        playNow()
    }

    private func installTimeObserver() {
        if let o = timeObserver { player.removeTimeObserver(o); timeObserver = nil }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main) { [weak self] t in
                self?.updateProgress(t)
        }
    }

    /// 彻底停声：HLS 直播流在 replaceCurrentItem(nil) 后仍可能继续出声，
    /// 因此先静音 + 速率归零，再销毁实例重建，双保险。
    private func resetPlayer() {
        if let o = timeObserver { player.removeTimeObserver(o); timeObserver = nil }

        player.pause()
        player.rate = 0
        player.volume = 0
        player.isMuted = true                    // 哪怕系统仍持有旧会话，也保证无声

        let retired = player                    // 短暂持有静音实例，避免会话残留导致串音
        retired.replaceCurrentItem(with: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { _ = retired }

        player = AVPlayer()
        player.volume = volumeSlider.floatValue
        installTimeObserver()
        refreshDuration()
    }

    /// 让输入框退出焦点：既清掉蓝色选中底，也清掉焦点框，
    /// 使界面回到「未点击」的中性状态。
    private func clearFocus() {
        window.makeFirstResponder(nil)
    }

    private func startPlayback(_ url: URL) {
        resetPlayer()       // 先彻底掐断上一路声音（尤其是 HLS 电台流）
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.volume = volumeSlider.floatValue
        player.play()

        let name = url.lastPathComponent
        statusLabel.stringValue = "正在播放：\(name.isEmpty ? url.absoluteString : name)"
        log("play: \(url.absoluteString)")
        saveSettings()
        clearFocus()
    }

    /// 判断某个地址是否属于内置电台流（这类地址不应写进「音乐地址」）
    private func isRadioStream(_ s: String) -> Bool {
        radioStations.contains { $0.1 == s }
    }

    // MARK: - 网页链接解析（yt-dlp → 本地缓存 → 播放）

    private var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                           in: .userDomainMask).first!
        let d = base.appendingPathComponent("工作小伴", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private var cacheDirURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let d = base.appendingPathComponent("local.gongzuoxiaoban", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func log(_ text: String) {
        let line = "[\(Date())] \(text)\n"
        let path = NSHomeDirectory() + "/Library/Logs/工作小伴.log"
        if let fh = FileHandle(forWritingAtPath: path) {
            fh.seekToEndOfFile()
            fh.write(line.data(using: .utf8) ?? Data())
            fh.closeFile()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    /// 查找 yt-dlp：优先应用自带目录，其次常见安装位置与 PATH
    private func locateYtdlp() -> String? {
        if ytdlpChecked { return ytdlpPath }
        ytdlpChecked = true
        var candidates = [supportDir.appendingPathComponent("bin/yt-dlp").path,
                          "/opt/homebrew/bin/yt-dlp",
                          "/usr/local/bin/yt-dlp",
                          NSHomeDirectory() + "/.local/bin/yt-dlp"]
        if let found = runCapture("/bin/zsh", ["-lc", "command -v yt-dlp"]) {
            candidates.append(found)
        }
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
            ytdlpPath = c
            log("yt-dlp found: \(c)")
            return c
        }
        log("yt-dlp not found")
        return nil
    }

    private func runCapture(_ path: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (s?.isEmpty ?? true) ? nil : s
    }

    /// 读取系统代理（yt-dlp 不会自动继承 macOS 系统代理设置）
    private func proxyArgument() -> String? {
        let env = ProcessInfo.processInfo.environment
        for k in ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy"] {
            if let v = env[k], !v.isEmpty { return v }
        }
        guard let d = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return nil }
        if (d["HTTPSEnable"] as? Int) == 1,
           let host = d["HTTPSProxy"] as? String,
           let port = d["HTTPSPort"] as? Int {
            return "http://\(host):\(port)"
        }
        if (d["HTTPEnable"] as? Int) == 1,
           let host = d["HTTPProxy"] as? String,
           let port = d["HTTPPort"] as? Int {
            return "http://\(host):\(port)"
        }
        return nil
    }

    private func cachedFile(for key: String) -> String? {
        let map = defaults.dictionary(forKey: "cacheMap") as? [String: String] ?? [:]
        return map[key]
    }

    private func rememberCache(_ path: String, for key: String) {
        var map = defaults.dictionary(forKey: "cacheMap") as? [String: String] ?? [:]
        map[key] = path
        defaults.set(map, forKey: "cacheMap")
    }

    private func hashKey(_ s: String) -> String {
        let digest = SHA256.hash(data: Data(s.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(16).description
    }

    private func cachedPath(hash: String) -> String? {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: cacheDirURL.path) else {
            return nil
        }
        for f in files.sorted() where f.hasPrefix(hash + ".") && !f.hasSuffix(".done") {
            return cacheDirURL.appendingPathComponent(f).path
        }
        return nil
    }

    private func doneMarker(hash: String) -> String {
        return cacheDirURL.appendingPathComponent("\(hash).done").path
    }

    private func isComplete(hash: String) -> Bool {
        return FileManager.default.fileExists(atPath: doneMarker(hash: hash))
    }

    private func fileSize(_ path: String) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// 边下边播：文件长到 ~1MB（约 1 分钟音频）就先开播
    private func startPollTimer() {
        stopPollTimer()
        let t = Timer(timeInterval: 0.5, target: self, selector: #selector(pollCache), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private func stopPollTimer() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    @objc private func pollCache() {
        guard let h = downloadingHash, let path = cachedPath(hash: h) else { return }
        let size = fileSize(path)
        if !startedProgressive && size > 900_000 {
            startedProgressive = true
            startPlayback(URL(fileURLWithPath: path))
            statusLabel.stringValue = "播放中 · 后台缓存 \(size / 1_048_576)MB"
        } else if startedProgressive {
            statusLabel.stringValue = "播放中 · 已缓存 \(size / 1_048_576)MB"
        }
    }

    private func playWebLink(_ url: URL) {
        let key = url.absoluteString
        let h = hashKey(key)

        // 已完整缓存：直接本地播放
        if let f = cachedFile(for: key), FileManager.default.fileExists(atPath: f) {
            startPlayback(URL(fileURLWithPath: f))
            return
        }
        if isComplete(hash: h), let f = cachedPath(hash: h) {
            rememberCache(f, for: key)
            startPlayback(URL(fileURLWithPath: f))
            return
        }

        guard let bin = locateYtdlp() else {
            statusLabel.stringValue = "网页链接需要解析组件：点「安装解析组件」后重试"
            return
        }

        // 关键：开始解析前必须先停掉当前声音（否则收音机继续响，看起来像“切换没反应”）
        cancelDownload()
        resetPlayer()
        statusLabel.stringValue = "正在解析链接…"

        var args: [String] = ["--no-playlist", "--no-warnings", "--newline",
                              "--no-mtime", "--no-part"]
        if let p = proxyArgument() { args += ["--proxy", p] }
        args += ["-f", "bestaudio[ext=m4a]/best[ext=m4a]/bestaudio",
                 "-o", cacheDirURL.appendingPathComponent("\(h).%(ext)s").path,
                 url.absoluteString]

        let task = Process()
        task.executableURL = URL(fileURLWithPath: bin)
        task.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        task.standardOutput = outPipe
        task.standardError = errPipe

        isDownloading = true
        downloadTask = task
        downloadingHash = h
        downloadKey = key
        startedProgressive = false
        pendingPathLine = nil
        statusLabel.stringValue = "正在解析链接…"
        startPollTimer()

        let parseQueue = DispatchQueue(label: "ytdlp.parse")
        var buffer = ""

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            guard let self = self, !data.isEmpty,
                  let chunk = String(data: data, encoding: .utf8) else { return }
            parseQueue.sync {
                buffer += chunk
                var lines = buffer.components(separatedBy: "\n")
                buffer = lines.removeLast()
                for line in lines { self.handleYtdlpLine(line) }
            }
        }

        task.terminationHandler = { [weak self] proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8) ?? ""
            guard let self = self else { return }
            var resolved: String?
            parseQueue.sync {
                if !buffer.isEmpty { self.handleYtdlpLine(buffer); buffer = "" }
                resolved = self.pendingPathLine
            }
            DispatchQueue.main.async {
                self.stopPollTimer()
                self.downloadingHash = nil
                self.isDownloading = false
                self.downloadTask = nil
                let candidate = self.cachedPath(hash: h) ?? resolved
                if proc.terminationStatus == 0, let path = candidate,
                   FileManager.default.fileExists(atPath: path) {
                    self.rememberCache(path, for: key)
                    FileManager.default.createFile(atPath: self.doneMarker(hash: h), contents: Data())
                    if self.startedProgressive {
                        self.statusLabel.stringValue = "已缓存完成，继续播放"
                    } else {
                        self.startPlayback(URL(fileURLWithPath: path))
                    }
                } else {
                    let reason = self.lastErrorLine(errText)
                    self.statusLabel.stringValue = "解析失败：\(reason)"
                    self.log("yt-dlp exit=\(proc.terminationStatus) err=\(errText)")
                }
            }
        }

        do {
            try task.run()
            log("yt-dlp start: \(url.absoluteString) proxy=\(proxyArgument() ?? "none")")
        } catch {
            stopPollTimer()
            downloadingHash = nil
            isDownloading = false
            downloadTask = nil
            statusLabel.stringValue = "无法启动解析组件：\(error.localizedDescription)"
            log("yt-dlp launch failed: \(error)")
        }
    }

    /// 解析 yt-dlp 输出：进度百分比 + 最终文件路径
    private func handleYtdlpLine(_ line: String) {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("/") {
            pendingPathLine = t
            return
        }
        guard t.contains("[download]"),
              let pctIdx = t.firstIndex(of: "%") else { return }
        let head = t[t.startIndex..<pctIdx]
        let digits = head.filter { "0123456789.".contains($0) }
        if let v = Double(digits) {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.startedProgressive else { return }
                self.statusLabel.stringValue = String(format: "下载缓存中 %.1f%%", v)
            }
        }
    }

    private func lastErrorLine(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.hasPrefix("ERROR") }
        var msg = ""
        if let last = lines.last {
            msg = String(last.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        } else if let any = text.components(separatedBy: .newlines).last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            msg = any.trimmingCharacters(in: .whitespaces)
        } else {
            return "未知错误（详见 ~/Library/Logs/工作小伴.log）"
        }
        // 只取第一行并截断：yt-dlp 的报错常是数百字符的单行，直接显示会撑爆状态栏
        msg = msg.components(separatedBy: "\n").first ?? msg
        if msg.count > 48 { msg = String(msg.prefix(48)) + "…" }
        return msg
    }

    /// 打开「安装解析组件」脚本
    @objc private func installHelper() {
        let dir = (Bundle.main.bundlePath as NSString).deletingLastPathComponent
        let script = dir + "/安装解析组件.command"
        if FileManager.default.fileExists(atPath: script) {
            NSWorkspace.shared.open(URL(fileURLWithPath: script))
            statusLabel.stringValue = "安装完成后重新点「立即播放」即可"
            ytdlpChecked = false
        } else {
            statusLabel.stringValue = "找不到安装脚本，请手动执行：brew install yt-dlp"
        }
    }

    /// 清理 14 天前的缓存音频
    private func cleanOldCache() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: cacheDirURL,
                                                      includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let limit = Date().addingTimeInterval(-14 * 86400)
        for f in files {
            if let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               d < limit {
                try? fm.removeItem(at: f)
            }
        }
    }


    /// 取消正在进行的网页解析下载
    private func cancelDownload() {
        guard isDownloading else { return }
        downloadTask?.terminate()
        downloadTask = nil
        isDownloading = false
        stopPollTimer()
        downloadingHash = nil
        startedProgressive = false
    }

    @objc private func stopPlayback() {
        log("stop")
        cancelDownload()
        resetPlayer()        // 重建播放器，确保电台流真正静音

        // 停止时熄灭电台按钮、复位折叠标题
        if !activeRadio.isEmpty {
            activeRadio = ""
            refreshRadioStates()
        }
        statusLabel.stringValue = "已停止"
        clearFocus()        // 停止后不留任何高亮/焦点色
    }

    // MARK: - 进度条与跳转

    private func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                     : String(format: "%02d:%02d", m, s)
    }

    /// 拖动过程中只更新时间文字，避免频繁 seek 造成卡顿
    @objc private func seekChanged() {
        curTimeLabel.stringValue = timeString(seekSlider.doubleValue)
    }

    /// 松手后真正跳转
    private func commitSeek() {
        guard player.currentItem != nil else { return }
        let t = CMTime(seconds: seekSlider.doubleValue, preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func updateProgress(_ time: CMTime) {
        guard !isScrubbing else { return }
        let s = CMTimeGetSeconds(time)
        guard s.isFinite else { return }
        curTimeLabel.stringValue = timeString(s)
        if seekSlider.maxValue > 1 {
            seekSlider.doubleValue = min(max(s, 0), seekSlider.maxValue)
        }
    }

    private func refreshDuration() {
        guard let item = player.currentItem else {
            seekSlider.isEnabled = false
            seekSlider.maxValue = 1
            seekSlider.doubleValue = 0
            curTimeLabel.stringValue = "--:--"
            durTimeLabel.stringValue = "--:--"
            return
        }
        let d = CMTimeGetSeconds(item.duration)
        if d.isFinite && d > 1 {
            if abs(seekSlider.maxValue - d) > 0.5 {
                seekSlider.maxValue = d
                durTimeLabel.stringValue = timeString(d)
            }
            seekSlider.isEnabled = true
        } else {
            // 直播流没有总时长，禁用拖动
            seekSlider.isEnabled = false
            durTimeLabel.stringValue = "直播"
            curTimeLabel.stringValue = "--:--"
        }
    }

    @objc private func volumeChanged() {
        player.volume = volumeSlider.floatValue
        saveSettings()
    }

    @objc private func itemDidFinish(_ note: Notification) {
        guard let obj = note.object as? AVPlayerItem, obj === player.currentItem else { return }
        if loopCheck.state == .on {
            player.seek(to: .zero)
            player.play()
        } else {
            statusLabel.stringValue = "播放结束"
        }
    }

    // MARK: - 状态刷新

    private func startTicker() {
        let t = Timer(timeInterval: 1.0, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    @objc private func tick() {
        // 播放失败提示（网页链接、防盗链地址、网络不可达）
        if let item = player.currentItem, item.status == .failed {
            statusLabel.stringValue = "播放失败：不是可播放的音频资源（网页链接 / 防盗链 / 网络不通）"
        }

        refreshDuration()
    }

    // MARK: - 配置持久化

    /// 兼容旧版本（「定时音乐」/ local.dingshiyinyue）：迁移解析组件、缓存与设置
    private func migrateLegacyDataIfNeeded() {
        let fm = FileManager.default

        if let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let old = base.appendingPathComponent("定时音乐", isDirectory: true)
            let new = base.appendingPathComponent("工作小伴", isDirectory: true)
            if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) {
                do {
                    try fm.moveItem(at: old, to: new)
                    log("migrated support dir")
                } catch {
                    log("migrate support dir failed: \(error)")
                }
            }
        }

        if let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let old = base.appendingPathComponent("local.dingshiyinyue", isDirectory: true)
            let new = base.appendingPathComponent("local.gongzuoxiaoban", isDirectory: true)
            if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) {
                do {
                    try fm.moveItem(at: old, to: new)
                    log("migrated cache dir")
                } catch {
                    log("migrate cache dir failed: \(error)")
                }
            }
        }

        if defaults.string(forKey: "musicURL") == nil,
           let old = UserDefaults(suiteName: "local.dingshiyinyue") {
            for k in ["musicURL", "loop", "volume", "cacheMap"] {
                if let v = old.object(forKey: k) { defaults.set(v, forKey: k) }
            }
            log("migrated preferences")
        }
    }

    private func restoreSettings() {
        if let u = defaults.string(forKey: "musicURL"), !u.isEmpty {
            if isRadioStream(u) {
                // 旧版会把电台流写进地址栏，这里清理脏数据，避免下次点播放又放电台
                defaults.removeObject(forKey: "musicURL")
                log("cleaned radio URL from musicURL pref")
            } else {
                urlField.stringValue = u
            }
        }
        loopCheck.state = defaults.bool(forKey: "loop") ? .on : .off
        let vol = defaults.object(forKey: "volume") as? Double ?? 0.7
        volumeSlider.doubleValue = vol
        player.volume = Float(vol)
        refreshHistoryButtons()
        refreshRadioStates()
    }

    @objc private func saveSettings() {
        // 电台流不写入音乐地址，避免下次启动误重放电台
        let u = urlField.stringValue
        defaults.set(isRadioStream(u) ? "" : u, forKey: "musicURL")
        defaults.set(loopCheck.state == .on, forKey: "loop")
        defaults.set(volumeSlider.doubleValue, forKey: "volume")
    }
}

// MARK: - 启动

/// 调试：递归打印视图布局
func dumpView(_ v: NSView, depth: Int) {
    let ind = String(repeating: "  ", count: depth)
    let ident = v.identifier?.rawValue ?? (v is NSStackView ? "stack" : String(describing: type(of: v)))
    print("\(ind)\(ident) frame=\(v.frame) hidden=\(v.isHidden)")
    for sub in v.subviews { dumpView(sub, depth: depth + 1) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
