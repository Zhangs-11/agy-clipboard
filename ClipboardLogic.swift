import Foundation
import UniformTypeIdentifiers

enum PasteAction: Equatable {
    case pasteImage
    case pasteText(String)
    case unsupportedFile
    case empty
}

enum ShortcutCommand: Equatable {
    case copy
    case cut
    case pasteCmdV
    case pasteCtrlV
}

struct ModifierFlags: OptionSet, Equatable {
    let rawValue: UInt64

    static let command = ModifierFlags(rawValue: 1 << 0)
    static let control = ModifierFlags(rawValue: 1 << 1)
    static let option = ModifierFlags(rawValue: 1 << 2)
    static let shift = ModifierFlags(rawValue: 1 << 3)
}

enum ShortcutKeyCode {
    static let ansiC: Int64 = 8
    static let ansiX: Int64 = 7
    static let ansiV: Int64 = 9
}

/// Matches supported clipboard shortcuts using only the four primary modifier keys
/// (Command, Control, Option, Shift) so Caps Lock, Fn, or remote-desktop auxiliary
/// flags never break matching, while Shift+Cmd+V or Option+Cmd+C pass through untouched.
func matchShortcut(
    keyCode: Int64,
    modifiers: ModifierFlags
) -> ShortcutCommand? {
    let primary = modifiers.intersection([.command, .control, .option, .shift])
    switch (keyCode, primary) {
    case (ShortcutKeyCode.ansiC, .command):
        return .copy
    case (ShortcutKeyCode.ansiX, .command):
        return .cut
    case (ShortcutKeyCode.ansiV, .command):
        return .pasteCmdV
    case (ShortcutKeyCode.ansiV, .control):
        return .pasteCtrlV
    default:
        return nil
    }
}

func normalizeLineEndings(_ text: String) -> String {
    text
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
}

/// Extracts currently selected text from Accessibility attributes.
///
/// Prefers `kAXSelectedTextAttribute`. Some Electron / Chromium editable inputs
/// leave `kAXSelectedTextAttribute` empty while still exposing `kAXValueAttribute`
/// and `kAXSelectedTextRangeAttribute` (a UTF-16 CFRange), so fall back to slicing
/// `value.utf16` safely when bounds are valid.
func extractSelectedText(
    selectedText: String?,
    value: String?,
    selectedRangeLocation: Int?,
    selectedRangeLength: Int?
) -> String? {
    if let direct = selectedText, !direct.isEmpty {
        return direct
    }
    guard let value,
          let location = selectedRangeLocation,
          let length = selectedRangeLength,
          location >= 0,
          length > 0 else {
        return nil
    }
    let utf16 = value.utf16
    guard location <= utf16.count, length <= utf16.count - location else {
        return nil
    }
    let start = utf16.index(utf16.startIndex, offsetBy: location)
    let end = utf16.index(start, offsetBy: length)
    guard let slice = String(utf16[start..<end]), !slice.isEmpty else {
        return nil
    }
    return slice
}

private func isImageUTI(_ rawType: String) -> Bool {
    if rawType == "public.png" || rawType == "public.tiff" {
        return true
    }
    return UTType(rawType)?.conforms(to: .image) == true
}

private func isRichTextMarker(_ rawType: String) -> Bool {
    switch rawType {
    case "public.rtf",
         "com.apple.flat-rtfd",
         "com.apple.webarchive",
         "public.html":
        return true
    default:
        return false
    }
}

private func isImageFileURL(_ url: URL) -> Bool {
    let ext = url.pathExtension
    guard !ext.isEmpty else { return false }
    return UTType(filenameExtension: ext)?.conforms(to: .image) == true
}

/// Decides how a pasteboard payload should be pasted into Antigravity chat.
///
/// Rules:
/// 1. File URLs copied from Finder often include a generic `public.tiff` file icon.
///    If any copied file is not an image file, do not misclassify the icon as a screenshot.
///    If all copied files are image files, let Antigravity handle the image paste via Shift+Insert.
/// 2. Rich text copied from apps like Word/Pages/Keynote may include both plain text,
///    an RTF/HTML representation, and a rendered `public.tiff` preview (without PNG/other raster types).
///    Prefer typing the plain text in that case instead of pasting a preview image.
/// 3. Direct screenshots and copied images (with or without mixed plain text) use `.pasteImage`.
/// 4. Otherwise fall back to normalized plain text or `.empty`.
func decidePasteAction(
    types: [String],
    fileURLs: [URL],
    plainText: String?
) -> PasteAction {
    if !fileURLs.isEmpty {
        return fileURLs.allSatisfy(isImageFileURL) ? .pasteImage : .unsupportedFile
    }

    let imageTypes = types.filter(isImageUTI)
    let hasRichText = types.contains(where: isRichTextMarker)
    let hasPlainText = (plainText?.isEmpty == false)

    if !imageTypes.isEmpty {
        let onlyTiffPreview = imageTypes.allSatisfy { $0 == "public.tiff" }
        if onlyTiffPreview && hasRichText && hasPlainText, let text = plainText {
            return .pasteText(normalizeLineEndings(text))
        }
        return .pasteImage
    }

    if let text = plainText, !text.isEmpty {
        return .pasteText(normalizeLineEndings(text))
    }

    return .empty
}

/// Splits text into UTF-16 code-unit batches without breaking Swift `Character`
/// (extended grapheme cluster) boundaries. Returns `nil` if a single character
/// exceeds `maxSingleCharacterUnits`.
func chunkTextForTyping(
    _ text: String,
    maxUTF16Units: Int = 16,
    maxSingleCharacterUnits: Int = 20
) -> [[UInt16]]? {
    let normalized = normalizeLineEndings(text)
    guard !normalized.isEmpty else { return [] }

    var chunks: [[UInt16]] = []
    var current: [UInt16] = []

    for ch in normalized {
        let units = Array(String(ch).utf16)
        guard units.count <= maxSingleCharacterUnits else {
            return nil
        }
        if !current.isEmpty && current.count + units.count > maxUTF16Units {
            chunks.append(current)
            current = []
        }
        current.append(contentsOf: units)
    }

    if !current.isEmpty {
        chunks.append(current)
    }
    return chunks
}
