import Foundation

private var passedCount = 0
private var failedCount = 0

private func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ name: String,
    file: StaticString = #file,
    line: UInt = #line
) {
    if actual == expected {
        passedCount += 1
        print("PASS: \(name)")
    } else {
        failedCount += 1
        fputs("FAIL: \(name) (\(file):\(line))\n  expected: \(expected)\n  actual:   \(actual)\n", stderr)
    }
}

@main
enum ClipboardLogicTestRunner {
    static func main() {
        // 1. Direct screenshots (PNG / TIFF)
        expectEqual(
            decidePasteAction(types: ["public.png"], fileURLs: [], plainText: nil),
            .pasteImage,
            "screenshot png triggers image paste"
        )
        expectEqual(
            decidePasteAction(types: ["public.tiff"], fileURLs: [], plainText: nil),
            .pasteImage,
            "screenshot tiff triggers image paste"
        )

        // 2. Finder non-image files with macOS icon TIFF must NOT be misclassified as screenshots
        expectEqual(
            decidePasteAction(
                types: ["public.file-url", "public.tiff", "public.utf8-plain-text"],
                fileURLs: [URL(fileURLWithPath: "/tmp/report.pdf")],
                plainText: "report.pdf"
            ),
            .unsupportedFile,
            "finder pdf file with icon tiff is rejected as unsupported file"
        )
        expectEqual(
            decidePasteAction(
                types: ["public.file-url", "public.tiff"],
                fileURLs: [URL(fileURLWithPath: "/tmp/main.py")],
                plainText: nil
            ),
            .unsupportedFile,
            "finder source file with icon tiff is rejected as unsupported file"
        )

        // 3. Finder image files vs mixed image + non-image files
        expectEqual(
            decidePasteAction(
                types: ["public.file-url", "public.tiff"],
                fileURLs: [URL(fileURLWithPath: "/tmp/shot.png")],
                plainText: "shot.png"
            ),
            .pasteImage,
            "finder png file allows image paste"
        )
        expectEqual(
            decidePasteAction(
                types: ["public.file-url", "public.tiff"],
                fileURLs: [
                    URL(fileURLWithPath: "/tmp/shot.png"),
                    URL(fileURLWithPath: "/tmp/notes.txt"),
                ],
                plainText: nil
            ),
            .unsupportedFile,
            "finder mixed image and text files rejected as unsupported file"
        )

        // 4. Rich text with rendered TIFF preview (Word/Pages/Keynote) prefers plain text
        expectEqual(
            decidePasteAction(
                types: ["public.rtf", "public.utf8-plain-text", "public.tiff"],
                fileURLs: [],
                plainText: "Hello\r\nWorld"
            ),
            .pasteText("Hello\nWorld"),
            "rich text with only tiff preview pastes normalized plain text"
        )

        // 5. Mixed PNG + plain text (e.g. webpage image + alt/caption) keeps image path
        expectEqual(
            decidePasteAction(
                types: ["public.html", "public.png", "public.utf8-plain-text"],
                fileURLs: [],
                plainText: "caption"
            ),
            .pasteImage,
            "explicit png with text keeps image paste"
        )

        // 6. Plain text and empty clipboard
        expectEqual(
            decidePasteAction(types: ["public.utf8-plain-text"], fileURLs: [], plainText: "line1\rline2\r\nline3"),
            .pasteText("line1\nline2\nline3"),
            "plain text normalizes CR and CRLF"
        )
        expectEqual(
            decidePasteAction(types: ["public.utf8-plain-text"], fileURLs: [], plainText: ""),
            .empty,
            "empty string returns empty"
        )
        expectEqual(
            decidePasteAction(types: [], fileURLs: [], plainText: nil),
            .empty,
            "empty pasteboard returns empty"
        )

        // 7. UTF-16 chunking preserves grapheme clusters and surrogate pairs
        let asciiChunks = chunkTextForTyping(String(repeating: "a", count: 35))
        expectEqual(asciiChunks?.map(\.count), [16, 16, 3], "ascii splits into 16-unit batches")

        let emojiText = String(repeating: "😀", count: 9) // 9 * 2 = 18 UTF-16 units
        let emojiChunks = chunkTextForTyping(emojiText)
        expectEqual(emojiChunks?.map(\.count), [16, 2], "surrogate pair emojis never split mid-character")
        let reconstructed = emojiChunks?.flatMap { $0 } ?? []
        expectEqual(String(utf16CodeUnits: reconstructed, count: reconstructed.count), emojiText, "reconstructed emoji matches original")

        let cjkNewlines = chunkTextForTyping("你好\r\n世界\r测试")
        let cjkDecoded = cjkNewlines.map { units in
            let flat = units.flatMap { $0 }
            return String(utf16CodeUnits: flat, count: flat.count)
        }
        expectEqual(cjkDecoded, "你好\n世界\n测试", "cjk text preserves characters and normalized newlines")

        let oversizedGrapheme = "e" + String(repeating: "\u{0301}", count: 25) // 26 UTF-16 units in one Character
        expectEqual(chunkTextForTyping(oversizedGrapheme), nil, "single grapheme exceeding limit returns nil")

        // 8. Accessibility selected text extraction (direct + UTF-16 range fallback for Copy & Cut)
        expectEqual(
            extractSelectedText(selectedText: "direct", value: "ignored", selectedRangeLocation: 0, selectedRangeLength: 2),
            "direct",
            "direct AX selected text takes precedence"
        )
        expectEqual(
            extractSelectedText(selectedText: "", value: "hello world", selectedRangeLocation: 6, selectedRangeLength: 5),
            "world",
            "empty direct selected text falls back to UTF-16 range slice"
        )
        expectEqual(
            extractSelectedText(selectedText: nil, value: "😀你好世界", selectedRangeLocation: 2, selectedRangeLength: 2),
            "你好",
            "UTF-16 range handles leading emoji surrogate pair offsets accurately"
        )
        expectEqual(
            extractSelectedText(selectedText: nil, value: "😀你好", selectedRangeLocation: 0, selectedRangeLength: 2),
            "😀",
            "UTF-16 range extracts full emoji surrogate pair"
        )
        expectEqual(
            extractSelectedText(selectedText: nil, value: "😀你好", selectedRangeLocation: 0, selectedRangeLength: 1),
            nil,
            "invalid half-surrogate UTF-16 slice returns nil safely"
        )
        expectEqual(
            extractSelectedText(selectedText: nil, value: "abc", selectedRangeLocation: 1, selectedRangeLength: 0),
            nil,
            "zero-length range returns nil"
        )
        expectEqual(
            extractSelectedText(selectedText: nil, value: "abc", selectedRangeLocation: 2, selectedRangeLength: 5),
            nil,
            "out-of-bounds range returns nil safely"
        )
        expectEqual(
            extractSelectedText(selectedText: nil, value: "abc", selectedRangeLocation: -1, selectedRangeLength: 2),
            nil,
            "negative location returns nil safely"
        )

        // 9. Session CGEventTap shortcut matching (physical keyboard + remote desktop tools)
        expectEqual(
            matchShortcut(keyCode: ShortcutKeyCode.ansiC, modifiers: .command),
            .copy,
            "Cmd+C matches copy"
        )
        expectEqual(
            matchShortcut(keyCode: ShortcutKeyCode.ansiX, modifiers: .command),
            .cut,
            "Cmd+X matches cut"
        )
        expectEqual(
            matchShortcut(keyCode: ShortcutKeyCode.ansiV, modifiers: .command),
            .pasteCmdV,
            "Cmd+V matches pasteCmdV"
        )
        expectEqual(
            matchShortcut(keyCode: ShortcutKeyCode.ansiV, modifiers: .control),
            .pasteCtrlV,
            "Control+V matches pasteCtrlV"
        )
        expectEqual(
            matchShortcut(keyCode: ShortcutKeyCode.ansiV, modifiers: [.command, .shift]),
            nil,
            "Shift+Cmd+V passes through untouched"
        )
        expectEqual(
            matchShortcut(keyCode: ShortcutKeyCode.ansiC, modifiers: [.command, .option]),
            nil,
            "Option+Cmd+C passes through untouched"
        )
        expectEqual(
            matchShortcut(keyCode: ShortcutKeyCode.ansiV, modifiers: [.command, .control]),
            nil,
            "Control+Cmd+V passes through untouched"
        )
        expectEqual(
            matchShortcut(keyCode: ShortcutKeyCode.ansiV, modifiers: ModifierFlags(rawValue: ModifierFlags.command.rawValue | (1 << 16))),
            .pasteCmdV,
            "auxiliary non-primary modifier flags (e.g. remote desktop / CapsLock) do not break Cmd+V"
        )
        expectEqual(
            matchShortcut(keyCode: 0, modifiers: .command),
            nil,
            "Cmd+A is not intercepted"
        )

        print("Summary: \(passedCount) passed, \(failedCount) failed")
        if failedCount > 0 {
            exit(1)
        }
    }
}
