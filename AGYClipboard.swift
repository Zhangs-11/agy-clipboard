import Cocoa
import Carbon
import UniformTypeIdentifiers

private let targetBundleID = "com.google.antigravity"
private let signatureID: UInt32 = 0x41475943
private let hotKeyIDCopy: UInt32 = UInt32(kVK_ANSI_C)
private let hotKeyIDCmdV: UInt32 = UInt32(kVK_ANSI_V)
private let hotKeyIDCtrlV: UInt32 = UInt32(kVK_ANSI_V) | 256
private let chunkIntervalSeconds: TimeInterval = 0.005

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

    private var registrations: [EventHotKeyRef] = []
    private var ownerPID: pid_t = 0
    private var lastState = ""
    private var paused = false
    private var isPasting = false
    private var pasteGeneration: UInt64 = 0
    private var workspaceObserver: NSObjectProtocol?
    private var syncTimer: Timer?
    private var signalSources: [DispatchSourceSignal] = []

    func start() {
        if isAnotherInstanceRunning() {
            exit(0)
        }

        app.delegate = self
        app.setActivationPolicy(.accessory)
        setupMenu()
        installHotKeyHandler()
        installSignalHandlers()

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncKeys()
        }

        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
        syncKeys()

        syncTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.syncKeys()
        }
        app.run()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelOngoingPaste()
        releaseKeys()
        syncTimer?.invalidate()
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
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

    private func installHotKeyHandler() {
        var kind = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let userData else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let result = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &id
                )
                guard result == noErr, id.signature == signatureID else {
                    return OSStatus(eventNotHandledErr)
                }
                let controller = Unmanaged<ClipboardController>.fromOpaque(userData).takeUnretainedValue()
                controller.perform(copy: id.id == hotKeyIDCopy)
                return noErr
            },
            1,
            &kind,
            userData,
            nil
        )
        precondition(installed == noErr)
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

    private func axAttribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func axElement(_ item: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = axAttribute(item, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func foregroundAntigravityPID() -> pid_t {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == targetBundleID else {
            return 0
        }
        return front.processIdentifier
    }

    private func show(_ title: String) {
        guard lastState != title else { return }
        lastState = title
        if title != "等待切换到 Antigravity" && !title.hasPrefix("已启用") && !title.hasPrefix("已暂停") {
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

    private func releaseKeys() {
        for ref in registrations {
            UnregisterEventHotKey(ref)
        }
        registrations.removeAll()
        ownerPID = 0
    }

    private func cancelOngoingPaste() {
        pasteGeneration &+= 1
        isPasting = false
    }

    private func syncKeys() {
        if paused {
            releaseKeys()
            statusItem.button?.title = "AGY ⏸"
            show("已暂停（使用原生快捷键）")
            return
        }

        statusItem.button?.title = "AGY ⌘"

        guard AXIsProcessTrusted() else {
            cancelOngoingPaste()
            releaseKeys()
            show("需要辅助功能权限")
            return
        }

        let pid = foregroundAntigravityPID()
        guard pid != 0 else {
            cancelOngoingPaste()
            releaseKeys()
            show("等待切换到 Antigravity")
            return
        }

        if pid == ownerPID { return }
        cancelOngoingPaste()
        releaseKeys()

        let targetApp = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(targetApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        let bindings: [(Int, Int, UInt32)] = [
            (kVK_ANSI_C, cmdKey, hotKeyIDCopy),
            (kVK_ANSI_V, cmdKey, hotKeyIDCmdV),
            (kVK_ANSI_V, controlKey, hotKeyIDCtrlV),
        ]
        for (code, modifier, hotKeyNumber) in bindings {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: signatureID, id: hotKeyNumber)
            guard RegisterEventHotKey(UInt32(code), UInt32(modifier), id, GetApplicationEventTarget(), 0, &ref) == noErr,
                  let ref else {
                releaseKeys()
                show("快捷键注册失败")
                return
            }
            registrations.append(ref)
        }
        ownerPID = pid
        show("已启用 ⌘C、⌘V 和 Control V")
    }

    private func makeEventSource() -> CGEventSource? {
        CGEventSource(stateID: .privateState)
    }

    // macOS 的 Help 键对应扩展键盘的 Insert。让 AGY 自行读取系统剪贴板。
    private func pasteImage(into pid: pid_t) {
        let source = makeEventSource()
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Help), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Help), keyDown: false) else {
            show("无法创建图片粘贴按键")
            return
        }
        down.flags = .maskShift
        up.flags = .maskShift
        down.postToPid(pid)
        up.postToPid(pid)
        show("已向 AGY 发送图片粘贴按键")
    }

    private func readPasteboardAction(_ board: NSPasteboard) -> PasteAction {
        let types = (board.types ?? []).map { $0.rawValue }
        let fileURLs = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let plainText = board.string(forType: .string)
        return decidePasteAction(types: types, fileURLs: fileURLs, plainText: plainText)
    }

    private func perform(copy: Bool) {
        guard !paused else { return }
        let pid = foregroundAntigravityPID()
        guard pid != 0, pid == ownerPID else { return }

        if !copy && isPasting {
            show("正在输入文本，请稍候")
            return
        }

        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.4)
        guard let field = axElement(root, kAXFocusedUIElementAttribute),
              let window = axElement(root, kAXFocusedWindowAttribute),
              axAttribute(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else {
            show("未找到可用焦点")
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
        if copy {
            cancelOngoingPaste()
            guard let selected = axAttribute(field, kAXSelectedTextAttribute) as? String,
                  !selected.isEmpty,
                  isStillFocused() else {
                show("未取得所选文本")
                return
            }
            board.clearContents()
            show(board.setString(selected, forType: .string) ? "已复制文本" : "复制失败")
            return
        }

        let role = axAttribute(field, kAXRoleAttribute) as? String
        let editable = axAttribute(field, "AXEditable") as? Bool == true
        guard role == kAXTextAreaRole || role == kAXTextFieldRole || role == kAXComboBoxRole || editable else {
            show("请先点击聊天输入框")
            return
        }

        let version = board.changeCount
        let action = readPasteboardAction(board)
        switch action {
        case .unsupportedFile:
            show("不支持直接粘贴普通文件")
            return
        case .empty:
            show("剪贴板没有可输入的文字或图片")
            return
        case .pasteImage:
            guard isStillFocused(), board.changeCount == version else {
                show("焦点或剪贴板已变化")
                return
            }
            pasteImage(into: pid)
            return
        case .pasteText(let input):
            guard isStillFocused() else {
                show("焦点发生变化")
                return
            }
            guard let chunks = chunkTextForTyping(input) else {
                show("字符长度超出限制")
                return
            }
            guard !chunks.isEmpty else {
                show("剪贴板没有可输入的文字")
                return
            }

            let before = axAttribute(field, kAXValueAttribute) as? String
            pasteGeneration &+= 1
            let generation = pasteGeneration
            isPasting = true
            show("正在输入文本")

            let source = makeEventSource()
            // 异步分批发送 Unicode 文本，保持菜单栏响应，且换行不模拟回车键。
            func sendBatch(at index: Int) {
                guard generation == self.pasteGeneration else { return }
                guard isStillFocused() else {
                    self.isPasting = false
                    self.show("焦点变化，已停止输入")
                    return
                }

                if index >= chunks.count {
                    self.isPasting = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        guard generation == self.pasteGeneration else { return }
                        guard isStillFocused(),
                              let after = self.axAttribute(field, kAXValueAttribute) as? String else {
                            self.show("未能读取输入框结果")
                            return
                        }
                        if after == before {
                            self.show("输入框内容没有变化")
                            return
                        }
                        self.show(after.contains(input) ? "输入框已包含粘贴文本" : "输入框内容变化，未匹配完整文本")
                    }
                    return
                }

                let units = chunks[index]
                for isDown in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown) else {
                        self.isPasting = false
                        self.show("文本输入失败")
                        return
                    }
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

    @objc private func togglePause() {
        paused.toggle()
        pauseMenuItem.title = paused ? "恢复快捷键助手" : "暂停快捷键助手"
        if paused {
            cancelOngoingPaste()
        }
        syncKeys()
    }

    @objc private func grantAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        cancelOngoingPaste()
        releaseKeys()
        app.terminate(nil)
    }
}

@main
enum AGYClipboardMain {
    static func main() {
        ClipboardController().start()
    }
}
