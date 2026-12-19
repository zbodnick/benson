import Foundation

/// Shared across SSE delivery, post-stream confirmation and the next model
/// turn. Only a successful observation may create a text dependency.
struct ExpectedEffects<Receipt> {
    private(set) var focusPoint: CGPoint?
    private(set) var edit: Receipt?
    private(set) var needsObservation = false
    private(set) var submitted = false
    private var unconfirmed = Set<LocalEffect>()

    /// A fresh desktop permits a new plan, not replay of a possibly accepted
    /// mutation. This set lives only for the current command.
    func wouldReplay(_ effect: LocalEffect) -> Bool {
        unconfirmed.contains(effect)
    }

    mutating func observedDesktop() {
        // A new screen can supersede a missed click. It cannot prove the edit
        // is still present: keep the receipt until a dependent mutation.
        needsObservation = false
        focusPoint = nil
    }

    mutating func verified(_ receipt: Receipt) {
        edit = receipt
        focusPoint = nil
        submitted = false
        unconfirmed.remove(LocalEffect(.submit))
    }

    mutating func consumeSubmit() {
        submitted = true
        edit = nil
    }

    static func isReturn(_ keys: [String]) -> Bool {
        keys.contains { key in
            key.split(separator: "+").contains { token in
                ["return", "enter", "kp_enter", "↩", "⌅"].contains(token.trimmingCharacters(in: .whitespaces).lowercased())
            }
        }
    }

    /// Only unambiguous leading commands can supply intent without asking.
    /// A word such as “send” inside the dictated body is not authorization.
    static func explicitSubmit(_ command: String, searchField: Bool) -> Bool {
        let text = command.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let negations: Set<Substring> = ["no", "not", "never", "without", "dont", "don"]
        guard !text.contains(where: \.isNewline),
              negations.isDisjoint(with: text.split(whereSeparator: { !$0.isLetter })),
              !["draft", "instead", "cancel", "actually"].contains(where: text.contains)
        else { return false }
        if text == "press enter" || text == "press return" { return true }
        return searchField && ["search ", "google ", "look up "].contains(where: text.hasPrefix)
    }

    mutating func record(op: String, failed: Bool, point: CGPoint?, mutatingUI: Bool,
                         unconfirmedEffect: LocalEffect? = nil) {
        if let unconfirmedEffect {
            unconfirmed.insert(unconfirmedEffect)
            needsObservation = true
        }
        if failed {
            needsObservation = true
            focusPoint = nil
            return
        }
        guard mutatingUI else { return }
        switch op {
        case "type_text", "replace_selection", "ax_set_value":
            // The actual write path installs a verified receipt.
            break
        case "click", "double_click", "ocr_click":
            focusPoint = point
            edit = nil
        case "scroll", "hover":
            break
        default:
            focusPoint = nil
            edit = nil
        }
    }

    static func needsBinding(_ op: String) -> Bool {
        op == "type_text" || op == "replace_selection"
    }

    /// Non-interactive steps (especially wait_ms) must not consume the proof.
    func prerequisite(for op: String) -> Receipt? {
        switch op {
        case "key", "hotkey", "click", "double_click", "ocr_click", "ax_press",
             "type_text", "replace_selection", "ax_set_value", "ax_menu":
            return edit
        default:
            return nil
        }
    }
}
