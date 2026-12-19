import Foundation

public enum DictationMode: Equatable, Sendable {
    case live(targetBox: String?)
    case smart
}

/// Match a field label, never its current value or a substring of another
/// control's label (e.g. "Search chat" is not the "chat" composer).
enum DictationField {
    static func matches(_ name: String, role: String, label: String) -> Bool {
        // Snapshots encode role/subrole, whereas live hit tests pass the
        // effective role. Accept only the subroles DictationTarget recognizes.
        var role = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        switch role {
        case "TextField/SearchField", "ComboBox/SearchField": role = "SearchField"
        case "TextArea/ContentEditable", "TextField/ContentEditable": role = "ContentEditable"
        default: break
        }
        guard ["TextField", "TextArea", "SearchField", "ComboBox", "ContentEditable"].contains(role) else {
            return false
        }
        let requested = canonical(name)
        guard !requested.isEmpty else { return false }
        if role == "SearchField" { return requested == "search" }
        return canonical(label) == requested
    }

    private static func canonical(_ label: String) -> String {
        let words = label.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        switch words {
        case "chat box", "chatbox": return "chat"
        case "search bar", "search box": return "search"
        case "message box": return "message"
        case "reply box": return "reply"
        case "comment box": return "comment"
        case "textbox": return "text box"
        default: return words
        }
    }
}

/// Keep consuming a declined or interrupted utterance until EOS. Its private
/// content must not be reinterpreted as a fresh command or a new target.
struct LiveDictationCapture {
    enum Update: Equatable {
        case none
        case append(UUID, String)
        case cancel(UUID)
    }

    private(set) var id: UUID?
    private let targetBox: String?
    private var committed: [String] = []

    init(id: UUID?, targetBox: String?) {
        self.id = id
        self.targetBox = targetBox
    }

    mutating func update(_ match: LiveDictationMatch?, includeLast: Bool) -> Update {
        guard let id else { return .none }
        guard let match, match.targetBox == targetBox else {
            self.id = nil
            committed.removeAll()
            return .cancel(id)
        }
        let words = match.body.split(whereSeparator: \.isWhitespace).map(String.init)
        let diff = WakeAndSTTManager.liveDictationSuffixWords(
            committed: committed, updated: words, commitLimit: includeLast ? words.count : words.count - 1
        )
        guard !diff.newWords.isEmpty else { return .none }
        let prefix = committed.isEmpty ? "" : " "
        committed = diff.nextCommitted
        return .append(id, prefix + diff.newWords.joined(separator: " "))
    }
}

/// One producer (speech recognition) and one serial consumer per utterance.
/// EOS seals the stream but leaves the consumer cancellable through the last receipt.
@MainActor
final class DictationSession {
    private(set) var id: UUID?
    private var input: AsyncStream<String>.Continuation?
    private var worker: Task<Void, Never>?
    private var trace: InteractionTrace?

    /// Resolve focus once, in parallel with speech. A failed bind or an unverified
    /// edit terminates the stream; neither is permission to try a different field.
    @discardableResult
    func start<Target, Edit>(
        id: UUID,
        interrupted: @escaping @MainActor () -> Bool,
        bind: @escaping @MainActor () async -> Target?,
        insert: @escaping @MainActor (Target, String) async -> Edit?,
        validateLast: @escaping @MainActor (Edit) async -> Bool = { _ in true },
        complete: @escaping @MainActor ([Edit]?) -> Void
    ) -> Task<Void, Never> {
        cancel()
        let (stream, continuation) = AsyncStream<String>.makeStream()
        self.id = id
        input = continuation
        let trace = InteractionTrace.begin(.dictation)
        self.trace = trace
        let task = Task { @MainActor [weak self] in
            defer { trace?.finish(cancelled: Task.isCancelled || interrupted()) }
            guard !Task.isCancelled, self?.id == id else { return }
            defer {
                if self?.id == id { self?.clear() }
            }
            guard !interrupted() else { return }
            guard let target = await bind() else {
                if !Task.isCancelled && !interrupted() { complete(nil) }
                return
            }
            var verified: [Edit] = []
            for await chunk in stream {
                guard !Task.isCancelled, self?.id == id, !interrupted() else { return }
                trace?.count(.attempted)
                guard let edit = await insert(target, chunk) else {
                    trace?.outcome(.uncertain)
                    if !Task.isCancelled && !interrupted() { complete(nil) }
                    return
                }
                verified.append(edit)
                trace?.count(.verifiedEdit)
            }
            // The final partial may already have been committed well before EOS.
            guard !Task.isCancelled, self?.id == id, !interrupted(), let last = verified.last else { return }
            let valid = await validateLast(last)
            guard !Task.isCancelled, self?.id == id, !interrupted() else { return }
            trace?.outcome(valid ? .verifiedDictation : .uncertain)
            complete(valid ? verified : nil)
        }
        worker = task
        return task
    }

    func append(_ delta: String, id: UUID) {
        guard self.id == id, !delta.isEmpty else { return }
        input?.yield(delta)
    }

    func finish(id: UUID) {
        guard self.id == id else { return }
        input?.finish()
        input = nil
    }

    func cancel(id: UUID? = nil) {
        guard id == nil || self.id == id else { return }
        trace?.stopping()
        worker?.cancel()
        clear()
    }

    private func clear() {
        input?.finish()
        input = nil
        worker = nil
        trace = nil
        id = nil
    }
}
