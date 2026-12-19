import Foundation

/// Closed, single-effect grammar. A miss inside the grammar must not fall through
/// to e.g. "start screen recording" or "new terminal tab" embedded in a query.
enum LocalBrowserCommand: Equatable, Sendable {
    case search(URL)
    case navigate(URL)
    case selectTab(String)
    case deferToModel
    case unrelated

    var action: ActionStep? {
        switch self {
        case .search(let url), .navigate(let url): ActionStep(op: "open_url", url: url.absoluteString)
        case .selectTab(let digit): ActionStep(op: "hotkey", keys: ["cmd", digit])
        case .deferToModel, .unrelated: nil
        }
    }

    /// A display name alone isn't enough. Cmd+number can mean a favorite or
    /// workspace in other browsers, and must never be sent to a background app.
    static func supportsTabSelection(bundleID: String, secureInput: Bool, background: Bool) -> Bool {
        guard !secureInput, !background,
              let browser = SystemToolsEngine.canonicalSupportedBrowserName(appName: nil, bundleID: bundleID) else {
            return false
        }
        return ["Google Chrome", "Brave Browser", "Microsoft Edge", "Firefox"].contains(browser)
    }

    private static let searchBases = [
        "google": "https://www.google.com/search?q=",
        "youtube": "https://www.youtube.com/results?search_query=",
        "github": "https://github.com/search?q=",
        "reddit": "https://www.reddit.com/search/?q=",
        "amazon": "https://www.amazon.com/s?k=",
        "wikipedia": "https://en.wikipedia.org/w/index.php?search=",
        "google maps": "https://www.google.com/maps/search/?api=1&query="
    ]

    private static let destinations = [
        "youtube subscriptions": "https://www.youtube.com/feed/subscriptions",
        "youtube history": "https://www.youtube.com/feed/history",
        "youtube watch later": "https://www.youtube.com/playlist?list=WL",
        "github notifications": "https://github.com/notifications",
        "github pull requests": "https://github.com/pulls",
        "github issues": "https://github.com/issues",
        "google drive recent": "https://drive.google.com/drive/recent",
        "google drive starred": "https://drive.google.com/drive/starred"
    ]

    private static let navigation = ["open up ", "open ", "go to ", "take me to ", "navigate to ", "pull up "]
    private static let tabLeads = ["switch to ", "go to ", "jump to "]
    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth"]

    /// Input has already passed Tier 0's wake/hypothetical and filler normalization.
    /// Neither selecting a plan nor building its ActionStep touches the desktop.
    static func compile(_ cleaned: String, fromOpenSession: Bool, untrustedOrigin: Bool) -> Self {
        let low = cleaned.lowercased()
        let explicit = !untrustedOrigin && !fromOpenSession
        if let lead = tabLeads.first(where: low.hasPrefix) {
            var target = String(low.dropFirst(lead.count))
            if target.hasPrefix("the ") { target.removeFirst(4) }
            if target.hasPrefix("tab ") || target.hasSuffix(" tab") || target.contains(" tab ") {
                guard explicit else { return .deferToModel }
                // Cmd+9 means *last*, not necessarily ninth, in Chromium and Firefox.
                if target == "last tab" { return .selectTab("9") }
                if let index = ordinals.firstIndex(where: { target == "\($0) tab" }) {
                    return .selectTab(String(index + 1))
                }
                if let digit = JarvisOrchestrator.parseTabIndexDigit(from: target), digit != "9" {
                    return .selectTab(digit)
                }
                return .deferToModel
            }
        }

        if let lead = navigation.first(where: low.hasPrefix) {
            let target = String(low.dropFirst(lead.count))
            let name = target.hasPrefix("my ") ? String(target.dropFirst(3)) : target
            if let destination = destinations[name], let url = URL(string: destination) {
                return explicit ? .navigate(url) : .deferToModel
            }
            // A provider plus its search is one URL, never "open" followed by keys.
            guard target.split(separator: " ").contains("search") else {
                return destinations.keys.contains(where: { name.hasPrefix($0 + " ") }) ? .deferToModel : .unrelated
            }
            let body = cleaned.dropFirst(lead.count)
            guard explicit, let separator = body.range(of: " and search for ", options: .caseInsensitive) else {
                return .deferToModel
            }
            return search(provider: body[..<separator.lowerBound].lowercased(), query: body[separator.upperBound...])
        }

        if low.hasPrefix("google ") {
            let body = cleaned.dropFirst("google ".count)
            let hasFor = body.lowercased().hasPrefix("for ")
            // Product names are not implicit Google queries.
            let products = ["maps", "drive", "docs", "sheets", "calendar", "chrome", "meet", "slides"]
            guard !untrustedOrigin, let first = body.split(separator: " ").first,
                  hasFor || !products.contains(first.lowercased()) else {
                return .deferToModel
            }
            return search(provider: "google", query: hasFor ? body.dropFirst(4) : body)
        }

        if (low.hasPrefix("search ") || low.hasPrefix("find ")),
           JarvisOrchestrator.parsePageFindQuery(from: cleaned) != nil { return .unrelated }

        guard let lead = ["search for ", "look up ", "find ", "search "].first(where: low.hasPrefix) else {
            return .unrelated
        }
        let body = cleaned.dropFirst(lead.count)
        if lead == "search ", let separator = body.range(of: " for ", options: .caseInsensitive) {
            let prefix = body[..<separator.lowerBound].lowercased()
            let provider = prefix.hasPrefix("on ") ? String(prefix.dropFirst(3)) : prefix
            // Preserve the original direct-search forms in trusted open sessions.
            let legacy = ["google", "youtube", "github", "reddit", "amazon"].contains(provider)
            guard !untrustedOrigin, explicit || legacy else { return .deferToModel }
            return search(provider: provider, query: body[separator.upperBound...])
        }
        guard let separator = body.range(of: " on ", options: [.caseInsensitive, .backwards]) else {
            return lead == "find " ? .unrelated : .deferToModel
        }
        guard explicit, !low.hasPrefix("search on ") else { return .deferToModel }
        return search(provider: body[separator.upperBound...].lowercased(), query: body[..<separator.lowerBound])
    }

    private static let ambiguousWords: Set<String> = [
        "and", "then", "or", "also", "but", "instead", "next", "after", "before", "when", "if", "unless",
        "not", "dont", "don", "cancel", "actually", "never", "except", "without",
        "it", "this", "that", "these", "those", "them", "here", "there", "my", "me", "our",
        "clipboard", "selection", "selected", "highlighted", "copied", "screenshot", "password", "token",
        "open", "click", "press", "close", "send", "post", "paste", "copy", "type", "summarize",
        "delete", "submit", "purchase", "buy", "upload", "reply", "share", "forward",
        "play", "scroll", "switch", "tab", "window", "incognito", "private", "browser", "search",
        "chrome", "safari", "firefox", "brave", "edge", "arc"
    ]

    private static func search(provider: String, query: Substring) -> Self {
        let provider = ["git hub": "github", "you tube": "youtube"][provider] ?? provider
        guard let base = searchBases[provider], query.count <= 200 else { return .deferToModel }
        let low = query.lowercased()
        let words = low.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty,
              words != ["for"], ambiguousWords.isDisjoint(with: words),
              !query.contains(where: { ",;!?".contains($0) }), !query.contains(". "),
              !query.contains("://"), !query.contains("@"),
              !low.contains(" on "), !low.hasPrefix("on "),
              !searchBases.keys.contains(where: { low.hasSuffix(" in " + $0) }) else { return .deferToModel }
        // Only the value is interpolated. In particular "+" must survive form decoding.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#?%")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: base + encoded) else { return .deferToModel }
        return .search(url)
    }
}
