import Foundation
import XCTest
@testable import JarvisCore

final class TextInteractionTests: XCTestCase {
    func testInsertRequiresKnownCaretOrEmptyField() throws {
        let unknown = try XCTUnwrap(TextReadback(value: nil, selection: nil))
        XCTAssertFalse(unknown.allows(.insert))
        XCTAssertFalse(unknown.allows(.replaceSelection))
        XCTAssertNil(unknown.expectedValue(inserting: "new"))

        let existing = try XCTUnwrap(TextReadback(value: "draft", selection: nil))
        XCTAssertFalse(existing.allows(.insert))
        XCTAssertFalse(existing.allows(.insertOrReplaceSelection, isSearchField: true))
        let empty = try XCTUnwrap(TextReadback(value: "", selection: nil))
        XCTAssertTrue(empty.allows(.insert))
        XCTAssertFalse(empty.allows(.replaceSelection))
        XCTAssertEqual(empty.expectedValue(inserting: "new"), "new")
    }

    func testInsertSplicesAtUTF16CaretAndRequiresEntireValue() throws {
        let before = try XCTUnwrap(TextReadback(value: "🪴go", selection: NSRange(location: 2, length: 0)))
        XCTAssertTrue(before.allows(.insert))
        XCTAssertFalse(before.allows(.replaceSelection))
        let expected = before.expectedValue(inserting: "go")
        XCTAssertEqual(expected, "🪴gogo")
        for wrong in ["🪴go", "go🪴go", "🪴go go", "go", "🪴gogo!"] {
            let after = try XCTUnwrap(TextReadback(value: wrong, selection: NSRange(location: 2, length: 0)))
            XCTAssertFalse(after.verifies(expected, replacing: before))
        }
        let movedOnly = try XCTUnwrap(TextReadback(value: nil, selection: NSRange(location: 4, length: 0), count: 6))
        XCTAssertFalse(movedOnly.verifies(expected, replacing: before))
        let exact = try XCTUnwrap(TextReadback(value: "🪴gogo", selection: NSRange(location: 4, length: 0)))
        XCTAssertTrue(exact.verifies(expected, replacing: before))
        XCTAssertFalse(exact.verifies(expected, replacing: exact))
    }

    func testSelectionNeedsExplicitIntentAndFindNeedsSearchField() throws {
        let before = try XCTUnwrap(TextReadback(value: "a🌱b", selection: NSRange(location: 1, length: 2)))
        XCTAssertFalse(before.allows(.insert))
        XCTAssertTrue(before.allows(.replaceSelection))
        XCTAssertFalse(before.allows(.insertOrReplaceSelection))
        XCTAssertTrue(before.allows(.insertOrReplaceSelection, isSearchField: true))
        XCTAssertEqual(before.expectedValue(inserting: "x\ny"), "ax\nyb")
        let entireField = try XCTUnwrap(TextReadback(value: "old", selection: NSRange(location: 0, length: 3)))
        XCTAssertFalse(entireField.allows(.insert))
        XCTAssertEqual(entireField.expectedValue(inserting: "new"), "new")
    }

    func testInvalidOrOversizedRangesCannotAuthorizeEdits() throws {
        for range in [NSRange(location: 1, length: 0), NSRange(location: 2, length: 1),
                      NSRange(location: -1, length: 1), NSRange(location: 0, length: -1),
                      NSRange(location: NSNotFound, length: 1), NSRange(location: 1, length: Int.max)] {
            XCTAssertNil(TextReadback(value: "🌱", selection: range))
        }
        XCTAssertNil(TextReadback(value: "🌱", selection: nil, count: 1))
        XCTAssertNil(TextReadback(value: "a🌱b", selection: NSRange(location: 1, length: 1)))
        XCTAssertNil(TextReadback(value: "a🌱b", selection: NSRange(location: 2, length: 1)))
        let plant = try XCTUnwrap(TextReadback(value: "a🌱b", selection: NSRange(location: 1, length: 2)))
        XCTAssertEqual(plant.expectedValue(inserting: "x"), "axb")
        let limit = String(repeating: "a", count: TextReadback.limit)
        XCTAssertNil(TextReadback(value: limit + "x", selection: nil))
        let full = try XCTUnwrap(TextReadback(value: limit, selection: NSRange(location: 0, length: 0)))
        XCTAssertNil(full.expectedValue(inserting: "x"))
    }

    func testValueReadPolicy() {
        XCTAssertTrue(TextReadback.canReadValue(role: "AXTextField", subrole: "", count: nil))
        XCTAssertFalse(TextReadback.canReadValue(role: "AXTextArea", subrole: "", count: nil))
        XCTAssertFalse(TextReadback.canReadValue(role: "AXTextField", subrole: "AXContentEditable", count: nil))
        XCTAssertTrue(TextReadback.canReadValue(role: "AXTextArea", subrole: "AXContentEditable", count: 50))
        XCTAssertFalse(TextReadback.canReadValue(role: "AXTextField", subrole: "", count: -1))
        XCTAssertFalse(TextReadback.canReadValue(role: "AXTextField", subrole: "", count: TextReadback.limit + 1))
    }

    func testReceiptFingerprintTracksExactUTF16AndSelection() throws {
        let caret = NSRange(location: 0, length: 0)
        let composed = try XCTUnwrap(TextReadback(value: "é", selection: caret))
        let decomposed = try XCTUnwrap(TextReadback(value: "e\u{301}", selection: caret))
        let moved = try XCTUnwrap(TextReadback(value: "é", selection: NSRange(location: 1, length: 0)))
        XCTAssertEqual(composed.stamp, TextReadback(value: "é", selection: caret)?.stamp)
        XCTAssertNotEqual(composed.stamp, decomposed.stamp)
        XCTAssertNotEqual(composed.stamp, moved.stamp)
        XCTAssertNil(TextReadback(value: nil, selection: caret)?.stamp)
        XCTAssertFalse(decomposed.verifies("é", replacing: moved))
    }

    func testProtectedMetadataAndSearchIdentification() {
        XCTAssertNil(TextFieldPolicy.searchStatus(role: "AXButton", subrole: "", labels: ["Search"]))
        XCTAssertNil(TextFieldPolicy.searchStatus(role: "AXTextField", subrole: "AXSecureTextField", labels: []))
        XCTAssertNil(TextFieldPolicy.searchStatus(role: "AXTextField", subrole: "", labels: ["Find", "PASSWORD"]))
        XCTAssertEqual(TextFieldPolicy.searchStatus(role: "AXTextField", subrole: "AXSearchField", labels: []), true)
        XCTAssertEqual(TextFieldPolicy.searchStatus(role: "AXTextField", subrole: "", labels: ["Find in page"]), true)
        XCTAssertEqual(TextFieldPolicy.searchStatus(role: "AXTextField", subrole: "", labels: ["Finder"]), false)
        XCTAssertEqual(TextFieldPolicy.searchStatus(role: "AXTextArea", subrole: "", labels: ["Search"]), false)
    }

    func testMultilineAndControlTextNeverUsesKeyboardEvents() {
        for separator in ["\n", "\r", "\r\n", "\u{85}", "\u{2028}", "\u{2029}", "\t"] {
            let text = "a" + separator + "b"
            XCTAssertEqual(TextDispatchRoute.choose(text, inlineLimit: 120, pasteAllowed: true), .paste)
            XCTAssertEqual(TextDispatchRoute.choose(text, inlineLimit: 120, pasteAllowed: false), .refused)
        }
        XCTAssertEqual(TextDispatchRoute.choose("a\0b", inlineLimit: 120, pasteAllowed: true), .refused)
        XCTAssertEqual(TextDispatchRoute.choose("👩🏾‍💻", inlineLimit: 120, pasteAllowed: false), .unicode)
        XCTAssertEqual(TextDispatchRoute.choose("long", inlineLimit: 3, pasteAllowed: true), .paste)
        XCTAssertTrue(TextDispatchOutcome.uncertainAXWrite.dispatched)
        XCTAssertTrue(TextDispatchOutcome.partial.dispatched)
        XCTAssertFalse(TextDispatchOutcome.notSent.dispatched)
    }
}
