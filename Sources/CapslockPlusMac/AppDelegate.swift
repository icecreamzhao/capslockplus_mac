import Foundation
import AppKit
import ApplicationServices

private func handleTerminationSignal(_: Int32) {
    KeyRemap.remove()
    exit(0)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let caps = CapsState()
    private var engine: EventTapEngine?
    private var statusItem: NSStatusItem?
    /// 菜单栏两行读数（标签在上、数值在下）；图标也由它画，见 setStatusGlyph
    private var readoutView: StatusReadoutView?
    private var permissionItem: NSMenuItem?
    private var remapItem: NSMenuItem?
    private var gifToolItem: NSMenuItem?
    private var loginItemItem: NSMenuItem?
    private var secureInputItem: NSMenuItem?
    private var inputSourceItem: NSMenuItem?
    private var capsLockItem: NSMenuItem?
    private var windowBindingsMenu: NSMenu?
    private var secureInputTimer: Timer?
    private var secureInputOn = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.info("app=start")
        installSignalHandlers()
        Config.shared.loadOrCreate()
        AX.requestPermission()
        setupStatusItem()
        startSecureInputMonitor()
        WindowActions.preload()
        InputSource.startObserving()

        let engine = EventTapEngine(caps: caps)
        self.engine = engine
        if !engine.start() {
            removeStaleRemapIfNeeded()
            showTapFailureAlert()
        } else {
            removeStaleRemapIfNeeded()
            if !KeyRemap.apply() {
                Log.error("keyremap failed")
                showRemapFailureAlert()
            }
        }

        // 读数开关只管菜单栏那串数字；窗口自己会在需要时拉起采样
        NotificationCenter.default.addObserver(forName: SystemMonitor.didUpdate, object: nil,
                                               queue: .main) { [weak self] _ in
            self?.refreshStatusTitle()
        }
        if Config.shared.systemReadout {
            SystemMonitor.shared.start(sampleMs: Config.shared.systemSampleMs)
        }

        let systemEvents = SystemEvents.shared
        systemEvents.onWake = { [weak self] in
            self?.recover(reason: "wake")
        }
        systemEvents.onHIDDeviceChange = { [weak self] in
            self?.recover(reason: "hidchange")
        }
        systemEvents.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        secureInputTimer?.invalidate()
        secureInputTimer = nil
        SystemMonitor.shared.stop()
        SystemEvents.shared.stop()
        InputSource.stopObserving()
        KeyRemap.remove()
        engine?.stop()
        Log.info("app=stop")
    }

    /// caps 状态变化后刷新菜单栏：键盘 LED 不一定跟着变，只能靠图标旁的字确认
    @objc private func capsStateChanged() {
        refreshCapsIndicator()
    }

    func refreshCapsIndicator() {
        setStatusText(capsLockItem, "　　大写锁定：\(HIDCapsLock.shared.isLocked ? "开" : "关")")
        refreshStatusTitle()
    }

    /// 状态栏标题只有一处组装：CAPS 指示 + 系统读数。
    /// 之前 CAPS 直接写 button.title，加上读数后两边会互相覆盖，所以统一走这里。
    func refreshStatusTitle() {
        let locked = HIDCapsLock.shared.isLocked
        let readout = Config.shared.systemReadout ? SystemMonitor.shared.readoutParts : nil
        readoutView?.update(caps: locked,
                            cpu: readout?.cpu ?? "",
                            mem: readout?.mem ?? "",
                            down: readout?.down ?? "",
                            up: readout?.up ?? "",
                            power: readout?.power ?? "",
                            hotspot: readout?.hotspot ?? false)
        // 自绘视图的画布宽度要自己告诉状态栏
        if let view = readoutView {
            let width = view.requiredWidth()
            if let item = statusItem, abs(item.length - width) > 0.5 {
                item.length = width
            }
        }
        if !MenuBarProgressIndicator.shared.isActive {
            statusItem?.button?.toolTip = SystemMonitor.shared.readoutToolTip
        }
    }

    /// 状态栏图标统一入口：有自绘读数视图就交给它，否则退回按钮图标
    private func setStatusGlyph(_ image: NSImage?) {
        if let readoutView {
            readoutView.glyph = image
        } else {
            statusItem?.button?.image = image
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        gifToolItem?.title = GifTool.shared.isRunning ? "录屏转 GIF…（转换中）" : "录屏转 GIF…"
        gifToolItem?.isEnabled = !GifTool.shared.isRunning
        setStatusText(permissionItem, "　　辅助功能权限：\(AX.isTrusted ? "已授权" : "未授权")")
        remapItem?.title = remapTitle
        refreshLoginItemMenuItem()
        setStatusText(secureInputItem, "　　" + secureInputTitle)
        setStatusText(inputSourceItem, "　　输入法：\(InputSource.currentName() ?? "未知")")
        setStatusText(capsLockItem, "　　大写锁定：\(HIDCapsLock.shared.isLocked ? "开" : "关")")
        refreshWindowBindingsMenu()
        refreshCapsIndicator()
    }

    private func installSignalHandlers() {
        _ = signal(SIGTERM, handleTerminationSignal)
        _ = signal(SIGINT, handleTerminationSignal)
        _ = signal(SIGHUP, handleTerminationSignal)
    }

    private func removeStaleRemapIfNeeded() {
        guard KeyRemap.isApplied() else { return }
        KeyRemap.remove()
        Log.info("keyremap stale removed")
    }

    private func recover(reason: String) {
        if reason == "wake" && !AX.isTrusted {
            Log.error("ax revoked")
            engine?.stop()
            if let engine = engine {
                let ok = engine.start()
                Log.info("tap=recreated \(ok ? "ok" : "fail")")
            }
        } else {
            engine?.ensureHealthy()
        }

        if !KeyRemap.isApplied() {
            _ = KeyRemap.apply()
            Log.info("remap reapplied reason=\(reason)")
        } else {
            Log.info("remap ok reason=\(reason)")
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // 菜单栏内容全部由自绘视图负责（图标 + 两行读数），按钮本身不放标题
        let readout = StatusReadoutView(frame: NSRect(x: 0, y: 0, width: 60, height: 22))
        readout.autoresizingMask = [.width, .height]
        if let button = item.button {
            readout.frame = button.bounds
            button.addSubview(readout)
            button.title = ""
        }
        readoutView = readout
        setStatusGlyph(normalStatusImage())
        item.button?.toolTip = "Capslock+"

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(menuItem("重载键位 (Caps+F5)", action: #selector(reloadKeymap)))
        menu.addItem(menuItem("打开键位配置", action: #selector(openKeymap)))
        menu.addItem(menuItem("打开日志", action: #selector(openLog)))
        let remap = menuItem("重映射 Caps→F18：未知", action: #selector(toggleRemap))
        menu.addItem(remap)
        remapItem = remap

        let loginItem = menuItem(loginItemTitle, action: #selector(toggleLoginItem))
        loginItem.state = LoginItem.isEnabled() ? .on : .off
        menu.addItem(loginItem)
        loginItemItem = loginItem

        menu.addItem(.separator())

        menu.addItem(menuItem("活动监视器…", action: #selector(toggleSystemWindow)))

        let tools = NSMenuItem(title: "小工具", action: nil, keyEquivalent: "")
        let toolsMenu = NSMenu(title: "小工具")
        let gifItem = menuItem("录屏转 GIF…", action: #selector(convertRecordingToGIF))
        toolsMenu.addItem(gifItem)
        tools.submenu = toolsMenu
        menu.addItem(tools)
        gifToolItem = gifItem

        let windowBindings = NSMenuItem(title: "窗口绑定", action: nil, keyEquivalent: "")
        let windowBindingsSubmenu = NSMenu(title: "窗口绑定")
        windowBindings.submenu = windowBindingsSubmenu
        menu.addItem(windowBindings)
        windowBindingsMenu = windowBindingsSubmenu

        menu.addItem(.separator())

        let statusHeader = NSMenuItem(title: "状态", action: nil, keyEquivalent: "")
        statusHeader.attributedTitle = NSAttributedString(string: "状态", attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ])
        statusHeader.isEnabled = false
        menu.addItem(statusHeader)

        let permission = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        permission.isEnabled = false
        setStatusText(permission, "　　辅助功能权限：未知")
        menu.addItem(permission)
        permissionItem = permission

        let secureInput = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        secureInput.isEnabled = false
        setStatusText(secureInput, "　　" + secureInputTitle)
        menu.addItem(secureInput)
        secureInputItem = secureInput

        let inputSourceItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        inputSourceItem.isEnabled = false
        setStatusText(inputSourceItem, "　　输入法：未知")
        menu.addItem(inputSourceItem)
        self.inputSourceItem = inputSourceItem

        let capsLockItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        capsLockItem.isEnabled = false
        setStatusText(capsLockItem, "　　大写锁定：未知")
        menu.addItem(capsLockItem)
        self.capsLockItem = capsLockItem

        menu.addItem(.separator())
        menu.addItem(menuItem("退出", action: #selector(quit)))

        item.menu = menu
        statusItem = item
        if ProcessInfo.processInfo.environment["CAPSLOCK_DUMP_MENU"] != nil {
            dumpMenu(menu)
        }
        MenuBarProgressIndicator.shared.attach(item)
        NotificationCenter.default.addObserver(self, selector: #selector(capsStateChanged),
                                               name: .capsLockStateChanged, object: nil)
        refreshCapsIndicator()
    }

    private func refreshWindowBindingsMenu() {
        guard let submenu = windowBindingsMenu else { return }
        submenu.removeAllItems()
        let lines = WindowActions.statusLines()
        if lines.isEmpty {
            let item = NSMenuItem(
                title: "（未绑定，Caps+Option+数字 绑定当前窗口）",
                action: nil,
                keyEquivalent: ""
            )
            item.isEnabled = false
            submenu.addItem(item)
        } else {
            for line in lines {
                let item = NSMenuItem(title: line.text, action: nil, keyEquivalent: "")
                item.isEnabled = false
                submenu.addItem(item)
            }
        }
        submenu.addItem(.separator())
        submenu.addItem(menuItem("清除全部绑定", action: #selector(clearWindowBindings)))
    }

    private func startSecureInputMonitor() {
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.pollSecureInput()
        }
        timer.tolerance = 0.2
        secureInputTimer = timer
    }

    private func pollSecureInput() {
        let on = SecureInput.isEnabled()
        guard on != secureInputOn else { return }
        secureInputOn = on
        setStatusText(secureInputItem, "　　" + secureInputTitle)

        if on {
            let name = SecureInput.ownerName()
            let pid = SecureInput.ownerPID() ?? 0
            Log.warn("secureInput on app=\(name ?? "?") pid=\(pid)")
            caps.forceReset(reason: "secureInput")
            let image = statusImage(["lock.fill", "lock"], description: "安全输入")
            setStatusGlyph(image)
            statusItem?.button?.toolTip = "因 \(name ?? "某个 App") 开启安全输入，热键暂停"
        } else {
            Log.info("secureInput off")
            setStatusGlyph(normalStatusImage())
            statusItem?.button?.toolTip = "Capslock+"
            engine?.ensureHealthy()
        }
    }

    private func normalStatusImage() -> NSImage? {
        if let path = Bundle.main.path(forResource: "MenuCat", ofType: "pdf") {
            if let image = NSImage(contentsOfFile: path) {
                image.isTemplate = true
                image.size = NSSize(width: 18, height: 18)
                return image
            }
            Log.warn("menuIcon fallback reason=loadFailed path=\(path)")
        } else {
            Log.warn("menuIcon fallback reason=resourceMissing name=MenuCat.pdf")
        }

        let image = statusImage(["cat.fill", "capsule.portrait", "command"], description: "Capslock+")
        if image == nil {
            Log.warn("menuIcon fallback reason=symbolMissing")
        }
        return image
    }

    private func statusImage(_ names: [String], description: String) -> NSImage? {
        for name in names {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: description) {
                image.isTemplate = true
                image.size = NSSize(width: 18, height: 18)
                return image
            }
        }
        return nil
    }

    private var secureInputTitle: String {
        guard secureInputOn else { return "安全输入：关" }
        return "安全输入：开（\(SecureInput.ownerName() ?? "某个 App")）"
    }

    @objc private func toggleSystemWindow() {
        SystemWindowController.shared.toggle()
    }

    @objc private func convertRecordingToGIF() {
        GifTool.shared.pickAndConvert()
    }

    private func menuItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    /// 只读状态行统一走 attributedTitle，避免之后被 .title 覆盖回 13pt 默认样式
    private func setStatusText(_ item: NSMenuItem?, _ text: String) {
        guard let item else { return }
        let font = NSFont.systemFont(ofSize: 11)
        item.attributedTitle = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
    }

    /// CAPSLOCK_DUMP_MENU=1 启动时把菜单结构写进日志。
    /// SSH 会话里 osascript 没有辅助功能权限，读不到真实菜单，只能让程序自己报。
    private func dumpMenu(_ menu: NSMenu) {
        for entry in menu.items {
            if entry.isSeparatorItem {
                Log.info("menu: ────────────")
                continue
            }
            let text = entry.attributedTitle.length > 0 ? entry.attributedTitle.string : entry.title
            let size: CGFloat
            if entry.attributedTitle.length > 0,
               let font = entry.attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
                size = font.pointSize
            } else {
                size = 13
            }
            let suffix = entry.submenu == nil ? "" : " ▸"
            Log.info("menu: \(text)\(suffix) enabled=\(entry.isEnabled) size=\(Int(size))")
        }
    }

    private func showTapFailureAlert() {
        let alert = NSAlert()
        alert.messageText = "无法监听键盘事件"
        alert.informativeText = "请在「系统设置 > 隐私与安全性 > 辅助功能 / 输入监控」中允许 CapslockPlusMac，然后重新启动。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func showRemapFailureAlert() {
        let alert = NSAlert()
        alert.messageText = "无法把 Caps Lock 重映射为 F18"
        alert.informativeText = "请在终端执行 scripts/keyremap.sh on，或手动运行 hidutil，然后重新启动。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private var remapTitle: String {
        "重映射 Caps→F18：\(KeyRemap.isApplied() ? "开" : "关")"
    }

    private var loginItemTitle: String {
        "登录时启动：\(LoginItem.isEnabled() ? "开" : "关")"
    }

    private func refreshLoginItemMenuItem() {
        let enabled = LoginItem.isEnabled()
        loginItemItem?.title = "登录时启动：\(enabled ? "开" : "关")"
        loginItemItem?.state = enabled ? .on : .off
    }

    @objc private func reloadKeymap() {
        Config.shared.reload()
    }

    @objc private func openKeymap() {
        Config.shared.ensureExists()
        NSWorkspace.shared.open(Config.shared.fileURL)
    }

    @objc private func openLog() {
        Log.shared.ensureFile()
        NSWorkspace.shared.open(Log.shared.fileURL)
    }

    @objc private func toggleRemap() {
        if KeyRemap.isApplied() {
            KeyRemap.remove()
        } else if !KeyRemap.apply() {
            Log.error("keyremap failed")
        }
        remapItem?.title = remapTitle
    }

    @objc private func toggleLoginItem() {
        let ok = LoginItem.isEnabled() ? LoginItem.disable() : LoginItem.enable()
        if !ok {
            Log.error("loginItem toggle fail")
        }
        refreshLoginItemMenuItem()
    }

    @objc private func clearWindowBindings() {
        WindowActions.clearAll()
        refreshWindowBindingsMenu()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
