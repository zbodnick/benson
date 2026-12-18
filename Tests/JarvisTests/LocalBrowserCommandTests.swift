import Foundation
import XCTest
@testable import JarvisCore

final class LocalBrowserCommandTests: XCTestCase {
    func testSearchTargetsCompileToOneExactOperation() throws {
        let cases = [
            ("um, could you please look up C++ on GitHub?", "https://github.com/search?q=C%2B%2B"),
            ("open YouTube and search for Lo-Fi & jazz", "https://www.youtube.com/results?search_query=Lo-Fi%20%26%20jazz"),
            ("search for USB C on Amazon", "https://www.amazon.com/s?k=USB%20C"),
            ("search SwiftUI on Reddit", "https://www.reddit.com/search/?q=SwiftUI"),
            ("search You Tube for high effort", "https://www.youtube.com/results?search_query=high%20effort"),
            ("find Ada Lovelace on Wikipedia", "https://en.wikipedia.org/w/index.php?search=Ada%20Lovelace"),
            ("search Google Maps for cafés", "https://www.google.com/maps/search/?api=1&query=caf%C3%A9s"),
            ("go to Google and search for C# 12", "https://www.google.com/search?q=C%23%2012"),
            ("search on Google for x=100%&q=2", "https://www.google.com/search?q=x%3D100%25%26q%3D2")
        ]
        for (input, expected) in cases {
            let plan = JarvisOrchestrator.resolveLocalBrowserCommand(from: input)
            let action = try XCTUnwrap(plan.action, input)
            XCTAssertEqual(action.op, "open_url")
            XCTAssertEqual(action.url, expected, input)
            XCTAssertNil(action.text)
            XCTAssertNil(action.keys)
            XCTAssertEqual(JarvisOrchestrator.resolveDirectSearchURL(from: input)?.absoluteString, expected)
        }
    }

    func testNamedDestinationsAreNotQueriesOrArbitraryLinks() {
        for (input, url) in [
            ("open my YouTube subscriptions", "https://www.youtube.com/feed/subscriptions"),
            ("navigate to GitHub pull requests", "https://github.com/pulls"),
            ("take me to my GitHub notifications.", "https://github.com/notifications"),
            ("pull up Google Drive starred", "https://drive.google.com/drive/starred")
        ] {
            let plan = JarvisOrchestrator.resolveLocalBrowserCommand(from: input)
            XCTAssertEqual(plan.action?.url, url)
            XCTAssertNil(JarvisOrchestrator.resolveDirectSearchURL(from: input))
        }
    }

    func testTabNavigationRequiresAnExactPositionAndCompatibleBrowser() {
        for (input, digit) in [
            ("switch to the first tab", "1"), ("go to tab four", "4"),
            ("jump to the eighth tab", "8"), ("switch to the last tab", "9")
        ] {
            let plan = JarvisOrchestrator.resolveLocalBrowserCommand(from: input)
            XCTAssertEqual(plan.action?.keys, ["cmd", digit])
            XCTAssertEqual(plan.action?.op, "hotkey")
        }
        for bundle in ["", "com.apple.Terminal", "com.apple.Safari", "company.thebrowser.Browser"] {
            XCTAssertFalse(LocalBrowserCommand.supportsTabSelection(bundleID: bundle, secureInput: false, background: false))
        }
        let chrome = "com.google.Chrome"
        XCTAssertTrue(LocalBrowserCommand.supportsTabSelection(bundleID: chrome, secureInput: false, background: false))
        XCTAssertFalse(LocalBrowserCommand.supportsTabSelection(bundleID: chrome, secureInput: true, background: false))
        XCTAssertFalse(LocalBrowserCommand.supportsTabSelection(bundleID: chrome, secureInput: false, background: true))
    }

    func testRejectsAmbiguityWithoutFallingThroughToLooseLocalHandlers() {
        for input in [
            "search for that on YouTube", "look up my selection on Google", "find it on GitHub",
            "search for cats", "search local files for receipts", "search on youtube for", "google for",
            "google maps", "google cats and then open Calendar", "google high effort, start screen recording",
            "open youtube and search for cats and play the first result", "open GitHub issues then copy",
            "search github for new terminal tab", "search youtube for cats on reddit",
            "search YouTube for cats in GitHub", "search for what I copied on Google",
            "search on reddit for cats in Chrome", "look up tigers on GitHub or Google",
            "go to tab nine", "jump to the ninth tab", "switch to tab 0", "go to tab 10",
            "switch to the second tab and refresh", "search Google for when I say hello",
            "search youtube for line\nbreak", "search youtube for https://example.org",
            "look up tea on localhost", "search YouTube for " + String(repeating: "a", count: 201)
        ] {
            XCTAssertEqual(JarvisOrchestrator.resolveLocalBrowserCommand(from: input), .deferToModel, input)
        }
    }

    func testUnrelatedFastPathsRetainOwnership() {
        for input in [
            "find on page Pricing", "find Pricing on this page", "search the page for pricing",
            "type search YouTube for cats", "open YouTube", "open a new tab", "tab nine",
            "switch to Safari", "go to the halfway point in the video", "open a new terminal tab"
        ] {
            XCTAssertEqual(JarvisOrchestrator.resolveLocalBrowserCommand(from: input), .unrelated, input)
        }
        for input in ["don't search for cats on YouTube", "if I say open YouTube subscriptions", "open https://localhost"] {
            XCTAssertNil(JarvisOrchestrator.resolveLocalBrowserCommand(from: input).action, input)
        }
    }

    func testOnlyExplicitTrustedCommandsGetNewEffects() {
        for input in [
            "search Google Maps for Paris", "open YouTube and search for cats", "find tea on Reddit",
            "switch to tab 3", "open YouTube history"
        ] {
            XCTAssertNotNil(JarvisOrchestrator.resolveLocalBrowserCommand(from: input).action, input)
            XCTAssertEqual(JarvisOrchestrator.resolveLocalBrowserCommand(from: input, fromOpenSession: true), .deferToModel)
            XCTAssertEqual(JarvisOrchestrator.resolveLocalBrowserCommand(from: input, untrustedOrigin: true), .deferToModel)
        }
        let legacy = "search YouTube for jazz"
        XCTAssertNotNil(JarvisOrchestrator.resolveLocalBrowserCommand(from: legacy, fromOpenSession: true).action)
        XCTAssertNil(JarvisOrchestrator.resolveLocalBrowserCommand(from: legacy, untrustedOrigin: true).action)
    }

    func testCompiledStepsStillSubjectToSafetyGate() throws {
        let secret = "sk-" + String(repeating: "x", count: 24)
        let search = try XCTUnwrap(JarvisOrchestrator.resolveLocalBrowserCommand(from: "find \(secret) on Reddit").action)
        XCTAssertTrue(SafetyGate.evaluateRisk(for: search)?.hardBlocked == true)
        let long = String(repeating: "word ", count: 16)
        let outbound = try XCTUnwrap(JarvisOrchestrator.resolveLocalBrowserCommand(from: "look up \(long) on GitHub").action)
        XCTAssertNil(SafetyGate.evaluateRisk(for: outbound))
        XCTAssertNotNil(SafetyGate.evaluateRisk(for: outbound, webTainted: true))
        let tab = try XCTUnwrap(JarvisOrchestrator.resolveLocalBrowserCommand(from: "go to tab three").action)
        XCTAssertTrue(SafetyGate.evaluateRisk(for: tab, frontmostApp: "Firefox", excludedAppNames: ["Firefox"])?.hardBlocked == true)
    }
}
