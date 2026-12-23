import AppKit

// MARK: - 確定直後の続き
//
// 「ありがとう」を確定した瞬間に「ございます」を候補窓に出す（続きモード）。Tab・↓ で選ぶまでは marked text に出さず、
// 他のキーは続きが無いときと同じに扱う。選ぶと marked text に出て、通常の候補の明示選択と同じになる。
// 続きを打ち始めたら続きモードは終わり、`continuations` に残した続きが通常の候補列に混ざる。
// 効くのは確定直後の 1 語だけ。

extension InputHandler {

    /// Enter / F6-F10 の確定に続けて返すアクション。すぐ出せる続きがあれば続きモードに入る。
    mutating func continuationActionAfterCommit() -> CandidateAction {
        let rows = continuations.filter(\.showsImmediately).map {
            CandidateRow(text: $0.text, source: .continuation(isExact: true), trimsTrailingJoshi: false)
        }
        guard !rows.isEmpty else { return .dismiss }
        if pendingContinuationOutcome != nil { recordContinuationOutcome(.typedOther) }
        pendingContinuationOutcome = PendingContinuationOutcome(
            shownReadings: continuations.filter(\.showsImmediately).map(\.reading)
        )
        candidateSession.reset()
        candidateSession.beginContinuationMode()
        return .show(rows: rows, fixedEnd: 0)
    }

    /// 続きモードのキー処理。`nil` のときは続きモードを終えているので、呼び出し側が通常のキーとして処理する。
    mutating func handleContinuationModeKey(
        keyCode: UInt16,
        characters: String?,
        isBackspace: Bool,
        modifiers: NSEvent.ModifierFlags,
        client: TextInputClient
    ) -> (consumed: Bool, candidateAction: CandidateAction)? {
        let shift = modifiers.contains(.shift)
        let isPlain = modifiers.intersection([.command, .control, .option]).isEmpty

        guard candidateSession.isExplicitlySelected else {
            if isPlain, !shift, keyCode == KeyCode.tab || keyCode == KeyCode.downArrow { return (true, .selectNext) }
            candidateSession.reset()
            if Self.typesCharacter(keyCode: keyCode, characters: characters, modifiers: modifiers) {
                pendingContinuationOutcome?.awaitsFirstKana = true
            } else {
                recordContinuationOutcome(isPlain && keyCode == KeyCode.enter ? .ignoredEnter : .passedThrough)
            }
            return nil
        }

        if isPlain {
            switch keyCode {
            case KeyCode.tab where shift, KeyCode.upArrow:
                return (true, .selectPrev)
            case KeyCode.tab, KeyCode.downArrow:
                return (true, .selectNext)
            case _ where isBackspace || keyCode == KeyCode.escape:
                recordContinuationOutcome(.dismissed)
                continuations = []
                return (true, .dismiss)
            default:
                break
            }
        }
        confirmSelectedContinuation(client: client)
        if isPlain, !shift, keyCode == KeyCode.enter { return (true, .dismiss) }
        // このあと別のキーを処理するので、次の Backspace は確定の取り消しではない。
        lastConfirmedContext = nil
        return nil
    }

    /// 選んだ続きを確定し、続きモードを終える。選んでいなければ何もしない。
    mutating func confirmSelectedContinuation(client: TextInputClient) {
        guard candidateSession.isContinuationMode,
              let selected = continuation(text: candidateSession.selectedText) else { return }
        recordContinuationOutcome(candidateSession.selectedRow == 0 ? .accepted : .acceptedOther)
        commitContinuation(selected, client: client)
        candidateSession.reset()
    }

    // MARK: 結末の記録

    /// 結末待ちがなければ何もしないので、続き 1 回につき 1 件しか出ない。
    private mutating func recordContinuationOutcome(_ outcome: ContinuationOutcome) {
        guard let pending = pendingContinuationOutcome else { return }
        pendingContinuationOutcome = nil
        effects.continuationRecords.append(ContinuationRecord(
            ts: Int(Date().timeIntervalSince1970 * 1000), outcome: outcome, shownCount: pending.shownReadings.count
        ))
    }

    /// 文字を打って続きを消したあと、最初のかなか組成の終わりで結末を決める。子音だけの間は待つ。
    mutating func settleTypedContinuationOutcome() {
        guard let pending = pendingContinuationOutcome, pending.awaitsFirstKana else { return }
        let reading = state.composedHiragana
        if !reading.isEmpty {
            let matches = pending.shownReadings.contains { $0.hasPrefix(reading) }
            recordContinuationOutcome(matches ? .typedMatch : .typedOther)
        } else if !state.isComposing {
            recordContinuationOutcome(.typedOther)
        }
    }

    /// フォーカス移動。文字を打ち始めたあとなら、続きは打鍵で消えている。
    mutating func recordContinuationFocusLoss() {
        guard let pending = pendingContinuationOutcome else { return }
        recordContinuationOutcome(pending.awaitsFirstKana ? .typedOther : .focusLost)
    }

    /// 文字を打つキーか。矢印や F キーの `characters` は制御文字か U+F700 台の私用領域になる。
    private static func typesCharacter(
        keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        guard modifiers.intersection([.command, .control, .option]).isEmpty,
              keyCode != KeyCode.space, keyCode != KeyCode.eisu, keyCode != KeyCode.kana,
              let scalar = characters?.unicodeScalars.first else { return false }
        return scalar.value > 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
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
