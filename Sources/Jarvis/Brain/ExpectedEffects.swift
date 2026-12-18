import Foundation

/// Shared across SSE delivery, post-stream confirmation and the next model
/// turn. Only a successful observation may create a text dependency.
struct ExpectedEffects<Receipt> {
    private(set) var focusPoint: CGPoint?
    private(set) var edit: Receipt?
    private(set) var needsObservation = false

    mutating func observedDesktop() {
        // A new screen can supersede a missed click. It cannot prove the edit
        // is still present: keep the receipt until a dependent mutation.
        needsObservation = false
        focusPoint = nil
    }

    mutating func verified(_ receipt: Receipt) {
        edit = receipt
        focusPoint = nil
    }

    mutating func record(op: String, failed: Bool, point: CGPoint?, mutatingUI: Bool) {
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
