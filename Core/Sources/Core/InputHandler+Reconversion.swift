import AppKit

// MARK: - 確定した語の再変換
//
// Control+Shift+R（macOS 標準の日本語入力と同じ）で、カーソルのすぐ左にある最近確定した語を読みに戻し、候補を開く。
// Backspace で始める案は、確定直後の Backspace のほとんどが打ち直しではないので不採用（rejected.md E-1）。

extension InputHandler {

    static let maxRecentCommits = 20

    static func isReconversionKey(baseCharacters: String?, modifiers: NSEvent.ModifierFlags) -> Bool {
        baseCharacters?.lowercased() == "r"
            && modifiers.intersection([.command, .control, .option, .shift]) == [.control, .shift]
    }

    mutating func rememberForReconversion(_ word: CommittedWord) {
        recentCommits.append(word)
        if recentCommits.count > Self.maxRecentCommits { recentCommits.removeFirst() }
    }

    /// 対象の語が無い・アプリが本文を返さないときは消費せず、キーをアプリに渡す。
    mutating func beginReconversion(client: TextInputClient) -> (consumed: Bool, candidateAction: CandidateAction) {
        let cursor = client.selectedRange()
        guard cursor.location != NSNotFound else { return skipReconversion(.unsupported) }
        let length = min(cursor.location, LeftContextSource.maxBeforeLength)
        let beforeRange = NSRange(location: cursor.location - length, length: length)
        guard let before = client.text(in: beforeRange), before.utf16.count == length else {
            return skipReconversion(.unsupported)
        }
        guard cursor.length == 0, let word = recentCommit(endingAt: before) else { return skipReconversion(.noTarget) }

        let wordLength = word.output.utf16.count
        let context = (before as NSString).substring(to: length - wordLength)
        // 元の語を左文脈に残すと、変換器が「元の語の続き」として候補を並べる。
        sessionTextBuffer = ""
        appendToSessionBuffer(context)
        leftContext = LeftContext(sessionBuffer: sessionTextBuffer, imkBefore: context, combined: context)
        continuations = []
        reconversion = word
        state.composedHiragana = word.reading

        client.setMarkedText(
            word.reading,
            selectionRange: NSRange(location: word.reading.utf16.count, length: 0),
            replacementRange: NSRange(location: cursor.location - wordLength, length: wordLength)
        )
        invalidateMarkedTextSyncCache()
        return (true, selectingFirstAlternative(to: word.output, in: buildCandidateList(trigger: .explicit)))
    }

    /// 再変換をやめ、元の語を入力欄に戻す。学習はしない。
    mutating func restoreReconvertedWord(outcome: ReconversionOutcome, client: TextInputClient) {
        guard let original = endReconversion(outcome) else { return }
        client.insertText(original.output)
        appendToSessionBuffer(original.output)
        invalidateMarkedTextSyncCache()
        state = CompositionState()
        localSourcesCache = nil
        continuations = []
        sessionTracker.reset()
    }

    /// 再変換中なら結末を記録して終える。再変換中でなければ何もしない。
    @discardableResult
    mutating func endReconversion(_ outcome: ReconversionOutcome) -> CommittedWord? {
        guard let original = reconversion else { return nil }
        reconversion = nil
        recordReconversion(outcome)
        return original
    }

    /// カーソル左の本文の末尾に一致する語。続きを足した語（「ありがとうございます」）を優先するため、一番長いものを選ぶ。
    private func recentCommit(endingAt before: String) -> CommittedWord? {
        recentCommits
            .filter { before.utf16.suffix($0.output.utf16.count).elementsEqual($0.output.utf16) }
            .reversed()
            .max { $0.output.utf16.count < $1.output.utf16.count }
    }

    private func selectingFirstAlternative(to original: String, in action: CandidateAction) -> CandidateAction {
        guard let shown = action.showPayload else { return action }
        return .show(
            rows: shown.rows, fixedEnd: shown.fixedEnd, azooKeyApiOrder: shown.azooKeyApiOrder,
            initialIsExplicitlySelected: shown.initialIsExplicitlySelected,
            initialRow: shown.candidates.firstIndex { $0 != original } ?? 0
        )
    }

    private mutating func skipReconversion(
        _ outcome: ReconversionOutcome
    ) -> (consumed: Bool, candidateAction: CandidateAction) {
        recordReconversion(outcome)
        return (false, .none)
    }

    private mutating func recordReconversion(_ outcome: ReconversionOutcome) {
        effects.reconversionRecords.append(
            ReconversionRecord(ts: Int(Date().timeIntervalSince1970 * 1000), outcome: outcome)
        )
    }
}
