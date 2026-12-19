import Foundation

enum TextEditMode: Sendable {
    case insert
    case replaceSelection
    case insertOrReplaceSelection
}

enum TextFieldPolicy {
    static let sensitiveHints = [
        "password", "passcode", "pin", "cvv", "cvc", "otp", "secret", "api key", "private key", "token"
    ]

    static func sensitive(role: String, subrole: String, labels: [String]) -> Bool {
        if [role, subrole].contains(where: { $0.lowercased().contains("secure") }) { return true }
        return labels.contains { label in
            let lower = label.lowercased()
            return sensitiveHints.contains { lower.contains($0) }
        }
    }

    /// nil means unsafe or not a recognized text editor.
    static func searchStatus(role: String, subrole: String, labels: [String]) -> Bool? {
        guard ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(role)
                || subrole == "AXContentEditable" || subrole == "AXSearchField",
              !sensitive(role: role, subrole: subrole, labels: labels) else { return nil }
        if role == "AXSearchField" || subrole == "AXSearchField" { return true }
        guard role != "AXTextArea", subrole != "AXContentEditable" else { return false }
        return labels.contains { label in
            let words = label.lowercased().split { !$0.isLetter }
            return words.first == "find" || words.first == "search"
        }
    }
}

/// Posting an event is not evidence that an editor accepted it. In particular,
/// an AX timeout may still have applied the write; it is never safe to replay.
enum TextDispatchOutcome: Sendable, Equatable {
    case notSent
    case partial
    case posted
    case axWrite
    case uncertainAXWrite

    var dispatched: Bool { self != .notSent }
}

enum TextDispatchRoute: Equatable {
    case unicode, paste, refused

    static func choose(_ text: String, inlineLimit: Int, pasteAllowed: Bool) -> Self {
        guard !text.isEmpty, !text.utf8.contains(0) else { return .refused }
        // Control characters (including tabs) must not navigate or submit.
        if text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || CharacterSet.newlines.contains($0) }) {
            return pasteAllowed ? .paste : .refused
        }
        return pasteAllowed && text.utf16.count > inlineLimit ? .paste : .unicode
    }
}

/// Only exists on the stack for a single edit. Ranges and character counts from
/// Accessibility are UTF-16 offsets, not Swift Character or UTF-8 indices.
struct TextReadback {
    static let limit = 32_768
    let value: String?
    let selection: NSRange?
    let count: Int?

    /// Never request a document of unknown size. Some single-line controls omit
    /// AXNumberOfCharacters; check their NSString length before bridging to Swift.
    static func canReadValue(role: String, subrole: String, count: Int?) -> Bool {
        if let count { return (0...limit).contains(count) }
        return subrole != "AXContentEditable" && ["AXTextField", "AXSearchField", "AXComboBox"].contains(role)
    }

    init?(value: String?, selection: NSRange?, count: Int? = nil) {
        let length = value?.utf16.count
        if let length, length > Self.limit { return nil }
        if let count, count < 0 || (length != nil && length != count) { return nil }
        if let range = selection {
            guard range.location >= 0, range.location != NSNotFound, range.length >= 0,
                  range.length <= Int.max - range.location else { return nil }
            if let bound = length ?? count, NSMaxRange(range) > bound { return nil }
            if let value {
                // Darwin Foundation can accept a zero-width NSRange between
                // surrogate halves. Validate both UTF-16 endpoints explicitly.
                let units = value.utf16
                for offset in [range.location, NSMaxRange(range)] where offset < units.count {
                    let index = units.index(units.startIndex, offsetBy: offset)
                    guard !(0xDC00...0xDFFF).contains(units[index]) else { return nil }
                }
                guard Range(range, in: value) != nil else { return nil }
            }
        }
        self.value = value
        self.selection = selection
        self.count = length ?? count
    }

    func allows(_ mode: TextEditMode, isSearchField: Bool = false) -> Bool {
        switch mode {
        case .insert: return selection?.length == 0 || count == 0
        case .replaceSelection: return (selection?.length ?? 0) > 0
        case .insertOrReplaceSelection: return isSearchField && (selection != nil || count == 0)
        }
    }

    func expectedValue(inserting text: String) -> String? {
        if count == 0, text.utf16.count <= Self.limit { return text }
        guard let value, let selection, let range = Range(selection, in: value),
              text.utf16.count <= Self.limit - value.utf16.count + selection.length else { return nil }
        return value.replacingCharacters(in: range, with: text)
    }

    /// Do not accept a substring, a moved caret, an unchanged value, or even
    /// canonical equivalence if it conceals changes to surrounding UTF-16 units.
    func verifies(_ expected: String?, replacing before: TextReadback) -> Bool {
        guard let expected, let value, value.utf16.elementsEqual(expected.utf16) else { return false }
        if before.count == 0 { return !value.isEmpty }
        guard let original = before.value else { return false }
        return !original.utf16.elementsEqual(value.utf16)
    }

    /// A per-process fingerprint for subsequent submit/undo checks, never field
    /// content. Swift's String.hashValue would fold canonically equivalent values.
    struct Stamp: Equatable, Sendable {
        let fingerprint: Int
        let selection: NSRange?
    }

    var stamp: Stamp? {
        guard let value else { return nil }
        var hasher = Hasher()
        for unit in value.utf16 { hasher.combine(unit) }
        return Stamp(fingerprint: hasher.finalize(), selection: selection)
    }
}
