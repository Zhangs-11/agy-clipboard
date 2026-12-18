import Cocoa
import Carbon
import UniformTypeIdentifiers

let target = "com.google.antigravity"
let signatureID: UInt32 = 0x41475943
let app = NSApplication.shared
let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
var registrations: [EventHotKeyRef] = []
var owner: pid_t = 0
func isImage(_ board: NSPasteboard) -> Bool {
    (board.types ?? []).contains { type in
        type == .png || type == .tiff || UTType(type.rawValue)?.conforms(to: .image) == true
    }
}
let stateURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/io.github.zhangs-11.AGYClipboard.status")
var lastState = ""

func get(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
    return value
}
func element(_ item: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = get(item, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}
func foreground() -> pid_t {
    guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == target else { return 0 }
    return front.processIdentifier
}
func show(_ title: String) {
    guard lastState != title else { return }
    lastState = title
    if title != "等待切换到 Antigravity" && !title.hasPrefix("已启用") {
        _ = FileManager.default.createFile(atPath: stateURL.path, contents: Data(title.utf8), attributes: [.posixPermissions: 0o600])
    }
    status.button?.toolTip = title
    status.menu?.items.first?.title = title
}
func releaseKeys() {
    for ref in registrations { UnregisterEventHotKey(ref) }
    registrations.removeAll()
    owner = 0
}
func syncKeys() {
    let pid = foreground()
    guard AXIsProcessTrusted() else {
        releaseKeys()
        show("需要辅助功能权限")
        return
    }
    guard pid != 0 else {
        releaseKeys()
        show("等待切换到 Antigravity")
        return
    }
    if pid == owner { return }
    releaseKeys()
    let targetApp = AXUIElementCreateApplication(pid)
    AXUIElementSetAttributeValue(targetApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    for (code, modifier) in [(kVK_ANSI_C, cmdKey), (kVK_ANSI_V, cmdKey), (kVK_ANSI_V, controlKey)] {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signatureID, id: UInt32(code) | (modifier == controlKey ? 256 : 0))
        guard RegisterEventHotKey(UInt32(code), UInt32(modifier), id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref else {
            releaseKeys()
            show("快捷键注册失败")
            return
        }
        registrations.append(ref)
    }
    owner = pid
    show("已启用 ⌘C、⌘V 和 Control V")
}

// macOS 的 Help 键对应扩展键盘的 Insert。让 AGY 自行读取系统剪贴板。
func pasteImage(into pid: pid_t) {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Help), keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Help), keyDown: false) else {
        show("无法创建图片粘贴按键")
        return
    }
    down.flags = .maskShift
    up.flags = .maskShift
    down.postToPid(pid)
    up.postToPid(pid)
    show("已向 AGY 发送图片粘贴按键")
}

func perform(_ copy: Bool) {
    let pid = foreground()
    guard pid != 0, pid == owner else { return }
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.4)
    guard let field = element(root, kAXFocusedUIElementAttribute),
          let window = element(root, kAXFocusedWindowAttribute),
          get(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else {
        show("未找到可用焦点")
        return
    }
    func focused() -> Bool {
        guard foreground() == pid, let current = element(root, kAXFocusedUIElementAttribute),
              let active = element(root, kAXFocusedWindowAttribute) else { return false }
        return CFEqual(field, current) && CFEqual(window, active)
    }
    let board = NSPasteboard.general
    if copy {
        guard let selected = get(field, kAXSelectedTextAttribute) as? String, !selected.isEmpty, focused() else {
            show("未取得所选文本")
            return
        }
        board.clearContents()
        show(board.setString(selected, forType: .string) ? "已复制文本" : "复制失败")
        return
    }
    let role = get(field, kAXRoleAttribute) as? String
    guard role == kAXTextAreaRole || role == kAXTextFieldRole || role == kAXComboBoxRole || get(field,"AXEditable") as? Bool == true else {
        show("请先点击聊天输入框")
        return
    }
    let version = board.changeCount
    if isImage(board) {
        guard focused(), board.changeCount == version else {
            show("焦点或剪贴板已变化")
            return
        }
        pasteImage(into: pid)
        return
    }
    guard let text = board.string(forType: .string), !text.isEmpty else {
        show("剪贴板没有可输入的文字")
        return
    }
    guard focused() else { show("焦点发生变化"); return }
    let before = get(field, kAXValueAttribute) as? String
    let input = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    show("正在输入文本")
    // 只发送 Unicode 文本，换行不模拟回车键。
    var remaining = input[...]
    while !remaining.isEmpty {
        guard focused() else { show("焦点变化，已停止输入"); return }
        var units = [UniChar]()
        while let ch = remaining.first {
            let next = String(ch).utf16
            if !units.isEmpty && units.count + next.count > 16 { break }
            guard next.count <= 20 else { show("字符长度超出限制"); return }
            units.append(contentsOf: next)
            remaining.removeFirst()
        }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { show("文本输入失败"); return }
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.postToPid(pid)
        }
        usleep(5000)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
        guard focused(), let after = get(field, kAXValueAttribute) as? String else {
            show("未能读取输入框结果")
            return
        }
        if after == before { show("输入框内容没有变化"); return }
        show(after.contains(input) ? "输入框已包含粘贴文本" : "输入框内容变化，未匹配完整文本")
    }
}
final class Controls: NSObject {
    @objc func grant() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func quit() { releaseKeys(); app.terminate(nil) }
}
let controls = Controls()
app.setActivationPolicy(.accessory)
status.button?.title = "AGY ⌘"
let menu = NSMenu()
menu.addItem(withTitle: "正在启动", action: nil, keyEquivalent: "")
menu.addItem(withTitle: "辅助功能权限…", action: #selector(Controls.grant), keyEquivalent: "").target = controls
menu.addItem(withTitle: "退出快捷键助手", action: #selector(Controls.quit), keyEquivalent: "").target = controls
status.menu = menu
var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
    var id = EventHotKeyID()
    let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard result == noErr, id.signature == signatureID else { return OSStatus(eventNotHandledErr) }
    perform(id.id == UInt32(kVK_ANSI_C))
    return noErr
}, 1, &kind, nil, nil)
precondition(installed == noErr)
let observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in syncKeys() }
let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
let trusted = AXIsProcessTrustedWithOptions(prompt)
syncKeys()
Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in syncKeys() }
app.run()
