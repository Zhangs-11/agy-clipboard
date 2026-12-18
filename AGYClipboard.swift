import Cocoa
import Carbon
import UniformTypeIdentifiers

private let targetBundleID = "com.google.antigravity"
private let signatureID: UInt32 = 0x41475943
private let hotKeyIDCopy: UInt32 = UInt32(kVK_ANSI_C)
private let hotKeyIDCut: UInt32 = UInt32(kVK_ANSI_X)
private let hotKeyIDCmdV: UInt32 = UInt32(kVK_ANSI_V)
private let hotKeyIDCtrlV: UInt32 = UInt32(kVK_ANSI_V) | 256
private let chunkIntervalSeconds: TimeInterval = 0.005
private let passThroughReregisterDelay: TimeInterval = 0.06

private enum ClipboardCommand {
    case copy
    case cut
    case pasteCmdV
    case pasteCtrlV
}

private struct HotKeyEntry {
    let id: UInt32
    let code: Int
    let carbonModifier: Int
    let ref: EventHotKeyRef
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

    private var registrations: [HotKeyEntry] = []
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
                switch id.id {
                case hotKeyIDCopy:
                    controller.perform(.copy)
                case hotKeyIDCut:
                    controller.perform(.cut)
                case hotKeyIDCmdV:
                    controller.perform(.pasteCmdV)
                case hotKeyIDCtrlV:
                    controller.perform(.pasteCtrlV)
                default:
                    return OSStatus(eventNotHandledErr)
                }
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
        for entry in registrations {
            UnregisterEventHotKey(entry.ref)
        }
        registrations.removeAll()
        ownerPID = 0
    }

    @discardableResult
    private func registerSingleHotKey(code: Int, carbonModifier: Int, hotKeyID: UInt32) -> Bool {
        if registrations.contains(where: { $0.id == hotKeyID }) {
            return true
        }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signatureID, id: hotKeyID)
        guard RegisterEventHotKey(UInt32(code), UInt32(carbonModifier), id, GetApplicationEventTarget(), 0, &ref) == noErr,
              let ref else {
            return false
        }
        registrations.append(HotKeyEntry(id: hotKeyID, code: code, carbonModifier: carbonModifier, ref: ref))
        return true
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
            (kVK_ANSI_X, cmdKey, hotKeyIDCut),
            (kVK_ANSI_V, cmdKey, hotKeyIDCmdV),
            (kVK_ANSI_V, controlKey, hotKeyIDCtrlV),
        ]
        for (code, modifier, hotKeyNumber) in bindings {
            guard registerSingleHotKey(code: code, carbonModifier: modifier, hotKeyID: hotKeyNumber) else {
                releaseKeys()
                show("快捷键注册失败")
                return
            }
        }
        ownerPID = pid
        show("已启用 ⌘C、⌘X、⌘V 和 Control+V")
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
        down.flags = flags
        up.flags = flags
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    /// Temporarily releases a single registered hotkey and forwards the native shortcut
    /// directly to Antigravity (e.g., terminal paste, editor line copy/cut, password fields).
    private func passThrough(hotKeyID: UInt32, cgFlags: CGEventFlags, to pid: pid_t) {
        guard let index = registrations.firstIndex(where: { $0.id == hotKeyID }) else { return }
        let entry = registrations.remove(at: index)
        UnregisterEventHotKey(entry.ref)
        _ = postKeyStroke(code: CGKeyCode(entry.code), flags: cgFlags, to: pid)

        let expectedPID = pid
        DispatchQueue.main.asyncAfter(deadline: .now() + passThroughReregisterDelay) { [weak self] in
            guard let self,
                  !self.paused,
                  self.ownerPID == expectedPID,
                  self.foregroundAntigravityPID() == expectedPID else {
                return
            }
            _ = self.registerSingleHotKey(
                code: entry.code,
                carbonModifier: entry.carbonModifier,
                hotKeyID: entry.id
            )
        }
    }

    // macOS 的 Help 键对应扩展键盘的 Insert。让 AGY 自行读取系统剪贴板。
    private func pasteImage(into pid: pid_t) {
        guard postKeyStroke(code: CGKeyCode(kVK_Help), flags: .maskShift, to: pid) else {
            show("无法创建图片粘贴按键")
            return
        }
        show("已向 AGY 发送图片粘贴按键")
    }

    private func readPasteboardAction(_ board: NSPasteboard) -> PasteAction {
        let types = (board.types ?? []).map { $0.rawValue }
        let fileURLs = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let plainText = board.string(forType: .string)
        return decidePasteAction(types: types, fileURLs: fileURLs, plainText: plainText)
    }

    private func perform(_ command: ClipboardCommand) {
        guard !paused else { return }
        let pid = foregroundAntigravityPID()
        guard pid != 0, pid == ownerPID else { return }

        let isPaste = (command == .pasteCmdV || command == .pasteCtrlV)
        if isPaste && isPasting {
            show("正在输入文本，请稍候")
            return
        }

        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.4)
        guard let field = axElement(root, kAXFocusedUIElementAttribute),
              let window = axElement(root, kAXFocusedWindowAttribute) else {
            if command == .pasteCmdV {
                passThrough(hotKeyID: hotKeyIDCmdV, cgFlags: .maskCommand, to: pid)
                show("未找到文本框焦点，已透传原生 ⌘V")
            } else if command == .copy {
                passThrough(hotKeyID: hotKeyIDCopy, cgFlags: .maskCommand, to: pid)
                show("未找到文本焦点，已透传原生 ⌘C")
            } else if command == .cut {
                passThrough(hotKeyID: hotKeyIDCut, cgFlags: .maskCommand, to: pid)
                show("未找到文本焦点，已透传原生 ⌘X")
            } else {
                show("未找到可用焦点")
            }
            return
        }

        // Never inspect or extract text from password / secure text fields.
        if axAttribute(field, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
            if command == .pasteCmdV {
                passThrough(hotKeyID: hotKeyIDCmdV, cgFlags: .maskCommand, to: pid)
                show("密码框已透传原生 ⌘V")
            } else {
                show("密码框已保护，跳过接管")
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
                passThrough(hotKeyID: hotKeyIDCopy, cgFlags: .maskCommand, to: pid)
                show("未检测到选区，已透传原生 ⌘C")
                return
            }
            board.clearContents()
            show(board.setString(selected, forType: .string) ? "已复制文本" : "复制失败")
            return

        case .cut:
            cancelOngoingPaste()
            guard isEditableField(field) else {
                passThrough(hotKeyID: hotKeyIDCut, cgFlags: .maskCommand, to: pid)
                show("非输入框焦点，已透传原生 ⌘X")
                return
            }
            guard let selected = readSelectedText(field), isStillFocused() else {
                passThrough(hotKeyID: hotKeyIDCut, cgFlags: .maskCommand, to: pid)
                show("未检测到选区，已透传原生 ⌘X")
                return
            }
            let before = axAttribute(field, kAXValueAttribute) as? String
            board.clearContents()
            guard board.setString(selected, forType: .string) else {
                show("剪切失败：无法写入剪贴板")
                return
            }
            guard isStillFocused() else {
                show("已复制到剪贴板，焦点变化未删除原文本")
                return
            }
            guard postKeyStroke(code: CGKeyCode(kVK_Delete), flags: [], to: pid) else {
                show("已复制到剪贴板，无法发送删除按键")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard isStillFocused() else {
                    self.show("已复制到剪贴板，焦点变化未能确认删除")
                    return
                }
                guard let before else {
                    self.show("已剪切文本")
                    return
                }
                let after = self.axAttribute(field, kAXValueAttribute) as? String
                if after != before {
                    self.show("已剪切文本")
                    return
                }
                // Fallback: if synthetic Backspace was ignored and the exact selection is still active,
                // clear selected text via Accessibility without risking unrelated edits.
                if self.readSelectedText(field) == selected {
                    let status = AXUIElementSetAttributeValue(
                        field,
                        kAXSelectedTextAttribute as CFString,
                        "" as CFTypeRef
                    )
                    if status == .success,
                       (self.axAttribute(field, kAXValueAttribute) as? String) != before {
                        self.show("已剪切文本")
                        return
                    }
                }
                self.show("已复制到剪贴板，但未能删除原文本")
            }
            return

        case .pasteCmdV, .pasteCtrlV:
            guard isEditableField(field) else {
                if command == .pasteCmdV {
                    passThrough(hotKeyID: hotKeyIDCmdV, cgFlags: .maskCommand, to: pid)
                    show("非输入框焦点，已透传原生 ⌘V")
                } else {
                    show("请先点击聊天输入框")
                }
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
