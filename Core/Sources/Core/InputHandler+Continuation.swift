import AppKit

// MARK: - 確定直後の続き
//
// 「ありがとう」を確定した瞬間に「ございます」を marked text と候補窓に出す（続きモード）。
// 続きを打ち始めたら続きモードは終わり、`continuations` に残した続きが通常の候補列に混ざる。
// 効くのは確定直後の 1 語だけ。

extension InputHandler {

    /// Enter / F6-F10 の確定に続けて返すアクション。すぐ出せる続きがあれば続きモードに入る。
    mutating func continuationActionAfterCommit() -> CandidateAction {
        let rows = continuations.filter(\.showsImmediately).map {
            CandidateRow(text: $0.text, source: .continuation(isExact: true), trimsTrailingJoshi: false)
        }
        guard !rows.isEmpty else { return .dismiss }
        candidateSession.reset()
        candidateSession.beginContinuationMode()
        return .show(rows: rows, fixedEnd: 0)
    }

    /// 続きモードのキー処理。`nil` のときは続きを消し終えているので、呼び出し側が通常のキーとして処理する。
    mutating func handleContinuationModeKey(
        keyCode: UInt16,
        isBackspace: Bool,
        modifiers: NSEvent.ModifierFlags,
        client: TextInputClient
    ) -> (consumed: Bool, candidateAction: CandidateAction)? {
        let shift = modifiers.contains(.shift)
        if modifiers.intersection([.command, .control, .option]).isEmpty {
            switch keyCode {
            case KeyCode.tab where shift, KeyCode.upArrow:
                return (true, .selectPrev)
            case KeyCode.tab, KeyCode.downArrow:
                return (true, .selectNext)
            case KeyCode.enter where !shift:
                if let selected = continuation(text: candidateSession.selectedText) {
                    commitContinuation(selected, client: client)
                }
                return (true, .dismiss)
            case KeyCode.escape:
                continuations = []
                return (true, .dismiss)
            default:
                if isBackspace {
                    continuations = []
                    return (true, .dismiss)
                }
            }
        }
        // 先に消しておく。残したまま次のキーを処理すると、左文脈の取得が続きの文字まで本文として読む。
        candidateSession.reset()
        syncMarkedText(client: client)
        return nil
    }

    /// 続きを確定する。学習は元の語に付け、「ございます」だけの行や途中の読みの行を作らない。
    mutating func commitContinuation(_ continuation: Continuation, client: TextInputClient) {
        db.recordPrefixes(reading: continuation.wholeReading, output: continuation.wholeText)
        commitText(text: continuation.text, client: client)
        lastConfirmedContext = LastConfirmedContext(
            input: continuation.wholeReading, output: continuation.wholeText
        )
        if !effects.commits.isEmpty {
            effects.commits[effects.commits.count - 1] = CommittedWord(
                output: continuation.wholeText, reading: continuation.wholeReading
            )
        }
    }

    func continuation(text: String?) -> Continuation? {
        continuations.first { $0.text == text }
    }

    /// 打っている読みに合う続き。
    func matchingContinuations(for reading: String) -> [Continuation] {
        guard !reading.isEmpty else { return [] }
        return continuations.filter { $0.reading.hasPrefix(reading) }
    }
}
