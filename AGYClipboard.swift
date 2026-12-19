import Cocoa
import Carbon
import UniformTypeIdentifiers

private let targetBundleID = "com.google.antigravity"
private let syntheticEventMarker: Int64 = 0x41475943 // "AGYC"
private let chunkIntervalSeconds: TimeInterval = 0.005

private func primaryModifiers(from flags: CGEventFlags) -> ModifierFlags {
    var mods: ModifierFlags = []
    if flags.contains(.maskCommand) { mods.insert(.command) }
    if flags.contains(.maskControl) { mods.insert(.control) }
    if flags.contains(.maskAlternate) { mods.insert(.option) }
    if flags.contains(.maskShift) { mods.insert(.shift) }
    return mods
}

private final class ClipboardController: NSObject, NSApplicationDelegate {
    private let app = NSApplication.shared
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusMenuItem = NSMenuItem(title: "正在启动", action: nil, keyEquivalent: "")
    private lazy var pauseMenuItem: NSMenuItem = {
        let item = NSMenuItem(title: "暂停快捷键助手", action: #selector(togglePause), keyEquivalent: "")
        item.target = self
        return item
    }()

    private let stateURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/io.github.zhangs-11.AGYClipboard.status")

    private var eventTap: CFMachPort?
    private var tapRunLoopSource: CFRunLoopSource?
    private var ownerPID: pid_t = 0
    private var lastState = ""
    private var paused = false
    private var isPasting = false
    private var pasteGeneration: UInt64 = 0
    private var workspaceObservers: [NSObjectProtocol] = []
    private var syncTimer: Timer?
    private var signalSources: [DispatchSourceSignal] = []

    func start() {
        if isAnotherInstanceRunning() {
            exit(0)
        }

        app.delegate = self
        app.setActivationPolicy(.accessory)
        setupMenu()
        installSignalHandlers()

        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if note.name != NSWorkspace.didActivateApplicationNotification {
                    self?.ownerPID = 0
                }
                self?.syncState()
            }
            workspaceObservers.append(obs)
        }

        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
        syncState()

        syncTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.syncState()
        }
        app.run()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelOngoingPaste()
        teardownEventTap()
        syncTimer?.invalidate()
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
    }

    private func isAnotherInstanceRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .contains { $0.processIdentifier != currentPID }
    }

    private func setupMenu() {
        statusItem.button?.title = "AGY ⌘"
        let menu = NSMenu()
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        menu.addItem(.separator())
        menu.addItem(pauseMenuItem)

        let grantItem = NSMenuItem(title: "辅助功能权限…", action: #selector(grantAccessibility), keyEquivalent: "")
        grantItem.target = self
        menu.addItem(grantItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出快捷键助手", action: #selector(quitApp), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.quitApp()
            }
            source.resume()
            signalSources.append(source)
        }
    }

    @discardableResult
    private func ensureEventTapInstalled() -> Bool {
        if let tap = eventTap {
            if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return CGEvent.tapIsEnabled(tap: tap)
        }

        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<ClipboardController>.fromOpaque(userInfo).takeUnretainedValue()
                return controller.handleTapEvent(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        tapRunLoopSource = source
        return CGEvent.tapIsEnabled(tap: tap)
    }

    private func teardownEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let source = tapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            tapRunLoopSource = nil
        }
        ownerPID = 0
    }

    /// Runs synchronously inside the session CGEventTap. Must stay ultra-fast (<0.1ms)
    /// and never block on Accessibility IPC so macOS never disables the tap for timeout.
    private func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap, !paused {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        // Always pass through our own synthetic events (typing, Shift+Insert, Backspace, native pass-through).
        if event.getIntegerValueField(.eventSourceUserData) == syntheticEventMarker {
            return Unmanaged.passUnretained(event)
        }

        guard !paused else {
            return Unmanaged.passUnretained(event)
        }

        let pid = foregroundAntigravityPID()
        guard pid != 0 else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let mods = primaryModifiers(from: event.flags)
        guard let command = matchShortcut(keyCode: keyCode, modifiers: mods) else {
            return Unmanaged.passUnretained(event)
        }

        // Swallow key auto-repeat so holding Cmd+V over remote desktop does not double-paste.
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            return nil
        }

        DispatchQueue.main.async { [weak self] in
            self?.perform(command, targetPID: pid)
        }
        return nil
    }

    private func axAttribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func axElement(_ item: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = axAttribute(item, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func readSelectedRange(_ item: AXUIElement) -> CFRange? {
        guard let raw = axAttribute(item, kAXSelectedTextRangeAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = raw as! AXValue
        guard AXValueGetType(axValue) == .cfRange else { return nil }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(axValue, .cfRange, &range) else { return nil }
        return range
    }

    private func readSelectedText(_ item: AXUIElement) -> String? {
        let direct = axAttribute(item, kAXSelectedTextAttribute) as? String
        if let direct, !direct.isEmpty {
            return direct
        }
        let value = axAttribute(item, kAXValueAttribute) as? String
        let range = readSelectedRange(item)
        return extractSelectedText(
            selectedText: direct,
            value: value,
            selectedRangeLocation: range?.location,
            selectedRangeLength: range?.length
        )
    }

    private func isEditableField(_ item: AXUIElement) -> Bool {
        let role = axAttribute(item, kAXRoleAttribute) as? String
        let editable = axAttribute(item, "AXEditable") as? Bool == true
        return role == kAXTextAreaRole || role == kAXTextFieldRole || role == kAXComboBoxRole || editable
    }

    private func foregroundAntigravityPID() -> pid_t {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == targetBundleID else {
            return 0
        }
        return front.processIdentifier
    }

    private func show(_ title: String, forceWrite: Bool = false) {
        let changed = (lastState != title)
        guard changed || forceWrite else { return }
        lastState = title
        if forceWrite || (title != "等待切换到 Antigravity" && !title.hasPrefix("已启用")) {
            let parent = stateURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            _ = FileManager.default.createFile(
                atPath: stateURL.path,
                contents: Data(title.utf8),
                attributes: [.posixPermissions: 0o600]
            )
        }
        statusItem.button?.toolTip = title
        statusMenuItem.title = title
    }

    private func cancelOngoingPaste() {
        pasteGeneration &+= 1
        isPasting = false
    }

    private func syncState() {
        if paused {
            if let tap = eventTap, CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: false)
            }
            ownerPID = 0
            statusItem.button?.title = "AGY ⏸"
            show("已暂停（使用原生快捷键）")
            return
        }

        statusItem.button?.title = "AGY ⌘"

        guard AXIsProcessTrusted() else {
            cancelOngoingPaste()
            teardownEventTap()
            show("需要辅助功能权限")
            return
        }

        guard ensureEventTapInstalled() else {
            cancelOngoingPaste()
            teardownEventTap()
            show("事件监听启动失败，请检查辅助功能权限")
            return
        }

        let pid = foregroundAntigravityPID()
        guard pid != 0 else {
            cancelOngoingPaste()
            ownerPID = 0
            show("等待切换到 Antigravity")
            return
        }

        if pid != ownerPID {
            cancelOngoingPaste()
            let targetApp = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(targetApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            ownerPID = pid
            show("已启用 ⌘C、⌘X、⌘V 和 Control+V（支持远控）")
        }
    }

    private func makeEventSource() -> CGEventSource? {
        CGEventSource(stateID: .privateState)
    }

    private func postKeyStroke(code: CGKeyCode, flags: CGEventFlags, to pid: pid_t) -> Bool {
        let source = makeEventSource()
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else {
            return false
        }
        down.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
        down.flags = flags
        up.flags = flags
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    /// Forwards a native shortcut straight to Antigravity without unregistering any listener,
    /// tagged with `syntheticEventMarker` so our CGEventTap passes it through immediately.
    private func passThrough(_ command: ShortcutCommand, to pid: pid_t) {
        switch command {
        case .copy:
            _ = postKeyStroke(code: CGKeyCode(kVK_ANSI_C), flags: .maskCommand, to: pid)
        case .cut:
            _ = postKeyStroke(code: CGKeyCode(kVK_ANSI_X), flags: .maskCommand, to: pid)
        case .pasteCmdV:
            _ = postKeyStroke(code: CGKeyCode(kVK_ANSI_V), flags: .maskCommand, to: pid)
        case .pasteCtrlV:
            _ = postKeyStroke(code: CGKeyCode(kVK_ANSI_V), flags: .maskControl, to: pid)
        }
    }

    // macOS 的 Help 键对应扩展键盘的 Insert。让 AGY 自行读取系统剪贴板。
    private func pasteImage(into pid: pid_t) {
        guard postKeyStroke(code: CGKeyCode(kVK_Help), flags: .maskShift, to: pid) else {
            show("无法创建图片粘贴按键", forceWrite: true)
            return
        }
        show("已向 AGY 发送图片粘贴按键", forceWrite: true)
    }

    private func readPasteboardAction(_ board: NSPasteboard) -> PasteAction {
        let types = (board.types ?? []).map { $0.rawValue }
        let fileURLs = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let plainText = board.string(forType: .string)
        return decidePasteAction(types: types, fileURLs: fileURLs, plainText: plainText)
    }

    private func perform(_ command: ShortcutCommand, targetPID: pid_t) {
        guard !paused else { return }
        let pid = foregroundAntigravityPID()
        guard pid != 0, pid == targetPID else { return }

        if ownerPID != pid {
            let targetApp = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(targetApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            ownerPID = pid
        }

        let isPaste = (command == .pasteCmdV || command == .pasteCtrlV)
        if isPaste && isPasting {
            show("正在输入文本，请稍候", forceWrite: true)
            return
        }

        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.4)
        guard let field = axElement(root, kAXFocusedUIElementAttribute),
              let window = axElement(root, kAXFocusedWindowAttribute) else {
            if command != .pasteCtrlV {
                passThrough(command, to: pid)
                show("未找到文本框焦点，已透传原生快捷键", forceWrite: true)
            } else {
                show("未找到可用焦点", forceWrite: true)
            }
            return
        }

        // Never inspect or extract text from password / secure text fields.
        if axAttribute(field, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
            if command == .pasteCmdV {
                passThrough(.pasteCmdV, to: pid)
                show("密码框已透传原生 ⌘V", forceWrite: true)
            } else {
                show("密码框已保护，跳过接管", forceWrite: true)
            }
            return
        }

        func isStillFocused() -> Bool {
            guard !paused,
                  foregroundAntigravityPID() == pid,
                  let current = axElement(root, kAXFocusedUIElementAttribute),
                  let active = axElement(root, kAXFocusedWindowAttribute) else {
                return false
            }
            return CFEqual(field, current) && CFEqual(window, active)
        }

        let board = NSPasteboard.general
        switch command {
        case .copy:
            cancelOngoingPaste()
            guard let selected = readSelectedText(field), isStillFocused() else {
                passThrough(.copy, to: pid)
                show("未检测到选区，已透传原生 ⌘C", forceWrite: true)
                return
            }
            board.clearContents()
            show(board.setString(selected, forType: .string) ? "已复制文本" : "复制失败", forceWrite: true)
            return

        case .cut:
            cancelOngoingPaste()
            guard isEditableField(field) else {
                passThrough(.cut, to: pid)
                show("非输入框焦点，已透传原生 ⌘X", forceWrite: true)
                return
            }
            guard let selected = readSelectedText(field), isStillFocused() else {
                passThrough(.cut, to: pid)
                show("未检测到选区，已透传原生 ⌘X", forceWrite: true)
                return
            }
            let before = axAttribute(field, kAXValueAttribute) as? String
            board.clearContents()
            guard board.setString(selected, forType: .string) else {
                show("剪切失败：无法写入剪贴板", forceWrite: true)
                return
            }
            guard isStillFocused() else {
                show("已复制到剪贴板，焦点变化未删除原文本", forceWrite: true)
                return
            }
            guard postKeyStroke(code: CGKeyCode(kVK_Delete), flags: [], to: pid) else {
                show("已复制到剪贴板，无法发送删除按键", forceWrite: true)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard isStillFocused() else {
                    self.show("已复制到剪贴板，焦点变化未能确认删除", forceWrite: true)
                    return
                }
                guard let before else {
                    self.show("已剪切文本", forceWrite: true)
                    return
                }
                let after = self.axAttribute(field, kAXValueAttribute) as? String
                if after != before {
                    self.show("已剪切文本", forceWrite: true)
                    return
                }
                if self.readSelectedText(field) == selected {
                    let status = AXUIElementSetAttributeValue(
                        field,
                        kAXSelectedTextAttribute as CFString,
                        "" as CFTypeRef
                    )
                    if status == .success,
                       (self.axAttribute(field, kAXValueAttribute) as? String) != before {
                        self.show("已剪切文本", forceWrite: true)
                        return
                    }
                }
                self.show("已复制到剪贴板，但未能删除原文本", forceWrite: true)
            }
            return

        case .pasteCmdV, .pasteCtrlV:
            guard isEditableField(field) else {
                if command == .pasteCmdV {
                    passThrough(.pasteCmdV, to: pid)
                    show("非输入框焦点，已透传原生 ⌘V", forceWrite: true)
                } else {
                    show("请先点击聊天输入框", forceWrite: true)
                }
                return
            }

            let version = board.changeCount
            let action = readPasteboardAction(board)
            switch action {
            case .unsupportedFile:
                show("不支持直接粘贴普通文件", forceWrite: true)
                return
            case .empty:
                show("剪贴板没有可输入的文字或图片", forceWrite: true)
                return
            case .pasteImage:
                guard isStillFocused(), board.changeCount == version else {
                    show("焦点或剪贴板已变化", forceWrite: true)
                    return
                }
                pasteImage(into: pid)
                return
            case .pasteText(let input):
                guard isStillFocused() else {
                    show("焦点发生变化", forceWrite: true)
                    return
                }
                guard let chunks = chunkTextForTyping(input) else {
                    show("字符长度超出限制", forceWrite: true)
                    return
                }
                guard !chunks.isEmpty else {
                    show("剪贴板没有可输入的文字", forceWrite: true)
                    return
                }

                let before = axAttribute(field, kAXValueAttribute) as? String
                pasteGeneration &+= 1
                let generation = pasteGeneration
                isPasting = true
                show("正在输入文本", forceWrite: true)

                let source = makeEventSource()
                // 异步分批发送 Unicode 文本，保持菜单栏响应，且换行不模拟回车键。
                func sendBatch(at index: Int) {
                    guard generation == self.pasteGeneration else { return }
                    guard isStillFocused() else {
                        self.isPasting = false
                        self.show("焦点变化，已停止输入", forceWrite: true)
                        return
                    }

                    if index >= chunks.count {
                        self.isPasting = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                            guard generation == self.pasteGeneration else { return }
                            guard isStillFocused(),
                                  let after = self.axAttribute(field, kAXValueAttribute) as? String else {
                                self.show("未能读取输入框结果", forceWrite: true)
                                return
                            }
                            if after == before {
                                self.show("输入框内容没有变化", forceWrite: true)
                                return
                            }
                            self.show(
                                after.contains(input) ? "输入框已包含粘贴文本" : "输入框内容变化，未匹配完整文本",
                                forceWrite: true
                            )
                        }
                        return
                    }

                    let units = chunks[index]
                    for isDown in [true, false] {
                        guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown) else {
                            self.isPasting = false
                            self.show("文本输入失败", forceWrite: true)
                            return
                        }
                        event.setIntegerValueField(.eventSourceUserData, value: syntheticEventMarker)
                        event.flags = []
                        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                        event.postToPid(pid)
                    }

                    DispatchQueue.main.asyncAfter(deadline: .now() + chunkIntervalSeconds) {
                        sendBatch(at: index + 1)
                    }
                }

                sendBatch(at: 0)
            }
        }
    }

    @objc private func togglePause() {
        paused.toggle()
        pauseMenuItem.title = paused ? "恢复快捷键助手" : "暂停快捷键助手"
        if paused {
            cancelOngoingPaste()
        }
        syncState()
    }

    @objc private func grantAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        cancelOngoingPaste()
        teardownEventTap()
        app.terminate(nil)
    }
}

@main
enum AGYClipboardMain {
    static func main() {
        ClipboardController().start()
    }
}
