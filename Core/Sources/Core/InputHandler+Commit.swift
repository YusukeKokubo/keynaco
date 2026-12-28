import Foundation

// MARK: - 確定

/// 何を確定するか。
enum CommitTarget {
    /// 打った読みのまま。
    case reading
    /// 候補の選択行。打鍵中の候補列に混ざった続きもここに入る。
    case candidate(CandidateContext, text: String)
    /// F6–F10 の変換結果。
    case converted(String)
    /// 続きモードで選んだ続き。
    case continuation(Continuation)
    /// 組成なしで入れる記号など。
    case direct(String)
}

extension InputHandler {

    /// 学習を済ませた確定の中身。
    private struct Commitment {
        /// 入力欄へ送る文字列。
        let text: String
        /// 学習の対象になる語。直後 Backspace のペナルティと POS 分類に使う。記号は語ではないので `nil`。
        var word: CommittedWord?
        /// 数字・日時の読みから作った結果。
        var isGenerated = false
        var continuations: [Continuation] = []
    }

    /// 確定の唯一の経路（ASCII モードの英字の直接入力だけは通らない）。
    /// 学習 → 文脈の更新 → 送出 → 続きの準備 → 記録の順に行う。
    /// 再変換で元の語のまま確定したときは、学習せず元に戻すだけにする。
    mutating func commit(_ target: CommitTarget, client: TextInputClient) {
        if let reconversion, text(of: target) == reconversion.output {
            restoreReconvertedWord(outcome: .unchanged, client: client)
            return
        }
        let reading = state.finalizedText
        let commitment = learn(target, inputKey: learningReading(for: target))
        let text = commitment.text

        let previousReading = lastCommittedReading
        if state.isComposing, !commitment.isGenerated, !Self.isPunctuation(text), committedHistory.last != nil {
            lastCommittedReading = reading
        }
        if let word = commitment.word {
            lastConfirmedContext = LastConfirmedContext(input: word.reading, output: word.output)
            effects.commits.append(word)
            rememberForReconversion(word)
        }
        pushCommitted(text)
        appendToSessionBuffer(text)

        invalidateMarkedTextSyncCache()
        client.insertText(text)
        state = CompositionState()
        localSourcesCache = nil
        continuations = commitment.continuations

        // 再変換の打鍵は入力の質の記録に混ぜない（読みを打っていないし、前の語と同じ読みになる）。
        if let original = endReconversion(.replaced) {
            db.penalizeAll(input: original.reading, output: original.output)
            sessionTracker.reset()
            return
        }
        recordCommit(target, reading: reading, committedText: text, previousReading: previousReading)
        sessionTracker.reset()
    }

    private func text(of target: CommitTarget) -> String {
        switch target {
        case .reading: state.finalizedText
        case .candidate(_, let text), .converted(let text), .direct(let text): text
        case .continuation(let continuation): continuation.text
        }
    }

    // MARK: 学習

    /// 学習に使う読み。候補は未確定の子音を除いた読みで出していて、確定するとその子音は捨てられる。
    /// `finalizedText` で覚えると、`めあd` のような打ち終わらない読みの行が履歴に残る。
    private func learningReading(for target: CommitTarget) -> String {
        if case .candidate = target, !state.composedHiragana.isEmpty { return state.composedHiragana }
        return state.finalizedText
    }

    private func learn(_ target: CommitTarget, inputKey: String) -> Commitment {
        let normalizedInput = inputKey.allSatisfy({ $0.isASCII }) ? inputKey.lowercased() : inputKey
        switch target {
        case .direct(let text):
            // 続きは変えない。
            return Commitment(text: text, continuations: continuations)

        case .continuation(let continuation):
            // 学習は元の語に付け、「ございます」だけの行や途中の読みの行を作らない。
            db.recordPrefixes(reading: continuation.wholeReading, output: continuation.wholeText)
            return Commitment(
                text: continuation.text,
                word: CommittedWord(output: continuation.wholeText, reading: continuation.wholeReading)
            )

        case .reading:
            return learnWord(inputKey, inputKey: inputKey, historyReading: normalizedInput)

        case .converted(let text):
            guard !Self.isGenerated(text, from: normalizedInput) else {
                return Commitment(text: text, word: CommittedWord(output: text, reading: inputKey), isGenerated: true)
            }
            return learnWord(text, inputKey: inputKey, historyReading: inputKey)

        case .candidate(let candidate, let text):
            let source = candidate.rows.indices.contains(candidate.selectedRow) ? candidate.rows[candidate.selectedRow].source : nil
            if case .continuation(let isExact) = source, let continuation = continuation(text: text) {
                // 読みを最後まで打ったときだけ、続きの部分も単独の語として学習する。
                if isExact { db.recordPrefixes(reading: continuation.reading, output: text) }
                return learn(.continuation(continuation), inputKey: inputKey)
            }
            // 下の `resolvedHistoryReading` が変換器のキャッシュを引き終わってから、変換器に学習させる。
            let conv = azooKeyConverter
            defer { Task.detached(priority: .utility) { conv.commit(reading: inputKey, text: text) } }
            // 行の source は dedup で履歴や AzooKey に上書きされうるので作り直し照合もする。
            // 作り直しは表示後に分が変わると外れるので source も見る。
            guard source != .number, source != .dateTime, !Self.isGenerated(text, from: normalizedInput) else {
                return Commitment(text: text, word: CommittedWord(output: text, reading: inputKey), isGenerated: true)
            }
            // 途中の読みで選んだ登録語は、登録した読みで覚える（`めあ` だけの行を作らない）。
            let registeredReading = source == .userDict(isExact: false)
                ? db.userDictFullReading(from: normalizedInput, output: text) : nil
            return learnWord(
                text, inputKey: inputKey,
                historyReading: registeredReading ?? resolvedHistoryReading(userReading: normalizedInput, inputKey: inputKey, output: text),
                trimTrailingParticle: candidate.selectedShouldTrimTrailingJoshi
            )
        }
    }

    private func learnWord(
        _ text: String, inputKey: String, historyReading: String, trimTrailingParticle: Bool = false
    ) -> Commitment {
        var commitment = Commitment(text: text, word: CommittedWord(output: text, reading: inputKey))
        guard !Self.isPunctuation(text) else { return commitment }
        // 学習の書き込みを待たずに済むよう、記録より先に引く。
        commitment.continuations = db.fetchContinuations(reading: historyReading, output: text)
        db.recordPrefixes(reading: historyReading, output: text, trimTrailingParticle: trimTrailingParticle)
        return commitment
    }

    /// 数字・日時の読みから毎回作れる結果か。作れるものは学習しない。
    private static func isGenerated(_ text: String, from reading: String) -> Bool {
        generateDateTimeCandidates(for: reading).contains(text) || generateNumberCandidates(for: reading).contains(text)
    }

    // MARK: 記録

    /// 組成を終わらせた確定だけを input_log に残す。続きモードの続きと記号には組成が無い。
    private mutating func recordCommit(
        _ target: CommitTarget, reading: String, committedText: String, previousReading: String?
    ) {
        let candidate: CandidateContext
        switch target {
        case .continuation, .direct: return
        case .reading, .converted: candidate = .hidden
        case .candidate(let selected, _): candidate = selected
        }
        let depth = candidate.isVisible ? candidate.selectedRow : nil
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        var anomaly: [String] = []
        if sessionTracker.scrollCount >= 4 { anomaly.append("deep_scroll") }
        if !reading.isEmpty, reading == previousReading { anomaly.append("re_typed") }
        // ユーザーが ↓↑ / Space で row N に動かしたのに、確定時の selectedRow が N より小さいと
        // 巻き戻り（async fetch の `.show` で row 0 にリセットされた等）が起きている。
        if let depth, depth < sessionTracker.maxObservedSelectedRow {
            anomaly.append("row_snapped_back")
        }
        effects.sessionRecord = sessionTracker.makeSessionRecord(
            ts: nowMs,
            reading: reading,
            committed: committedText,
            candidateDepth: depth,
            wasExplicit: candidate.isExplicitlySelected,
            anomaly: anomaly
        )
        // F6–F10 は候補を選ぶ操作ではないので、候補の順位の良し悪しには数えない。
        if case .converted = target { return }
        azooKeyConverter.latencyStats.recordConfirmation(selectionDepth: depth)
        recordCandidateDivergenceIfAny(
            reading: reading,
            committedText: committedText,
            wasExplicit: candidate.isExplicitlySelected,
            nowMs: nowMs
        )
    }

    /// Zenzai が推した Z1（`candidateSession.azooKeyApiOrder.first`）と実確定が違うときだけ 1 件残す。
    /// Zenzai 無効 / 文脈なし時（`azooKeyApiOrder` 空）と、句読点・数字・日時の確定は対象外。
    private mutating func recordCandidateDivergenceIfAny(
        reading: String,
        committedText: String,
        wasExplicit: Bool,
        nowMs: Int
    ) {
        let apiOrder = candidateSession.azooKeyApiOrder
        guard let z1 = apiOrder.first, z1 != committedText else { return }
        guard !Self.isPunctuation(committedText) else { return }
        let candidatesTop = Array(candidateSession.candidates.prefix(8))
        let row = candidateSession.selectedRow
        let confirmedSource: String
        if candidateSession.rows.indices.contains(row), let source = candidateSession.rows[row].source {
            confirmedSource = CandidateRowMetadata.divergenceConfirmedSource(for: source)
        } else {
            confirmedSource = "dict"
        }
        #if DEBUG
        let scoredSources = lastCandidateBuildDiagnostics?.scoredSources
        #else
        let scoredSources: [String]? = nil
        #endif
        effects.divergenceRecord = CandidateDivergenceRecord(
            ts: nowMs,
            reading: reading,
            z1: z1,
            confirmed: committedText,
            selectedRow: row,
            wasExplicit: wasExplicit,
            candidates: candidatesTop,
            leftContext: leftContext.azooKeyValue,
            confirmedSource: confirmedSource,
            scoredSources: scoredSources
        )
    }

    /// prefix-focus で短い読みで確定した場合に canonical reading（AzooKey のキャッシュ ruby）を返す。
    /// `userReading` が canonical の前方一致になっているときのみ置き換える。
    func resolvedHistoryReading(userReading: String, inputKey: String, output: String) -> String {
        guard let canonical = azooKeyConverter.canonicalReading(for: inputKey, text: output),
              DatabaseManager.isReadingPrefix(userReading, of: canonical) else {
            return userReading
        }
        return canonical
    }
}
