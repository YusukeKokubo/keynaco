import AppKit

/// 確定直後 Backspace で `penalizeAll` するための、直前確定の学習コンテキスト。
public struct LastConfirmedContext: Equatable {
    public let input: String
    public let output: String
}

/// 入力処理の本体。IMK・UI に依存しない純粋なロジック。
///
/// 機能ごとの実装は extension で別ファイルに分散している：
/// - `InputHandler+KeyDispatch.swift`    ：`handle()` ルーティング
/// - `InputHandler+NormalInput.swift`    ：ローマ字・記号・z シーケンス入力
/// - `InputHandler+CandidateInput.swift` ：候補表示中のキー処理
/// - `InputHandler+Candidates.swift`     ：候補リスト構築
/// - `InputHandler+BracketMode.swift`    ：括弧モード
public struct InputHandler {

    /// 英字直接入力モード。`InputHandler` インスタンスごとに保持（`InputController.handler` が正本）。
    ///
    /// 不変条件:
    /// - 英数キー（`KeyCode.eisu`）・かなキー（`KeyCode.kana`）・Escape（ASCII 中）・Caps Lock（`InputController.flagsChanged`）で更新
    /// - `activateServer` 直後の `ignoreNextModeSwitch` とは独立（IMK のモードキー echo 抑制専用）
    public var isAsciiMode = false

    /// 役割: この集合に含まれる読みには `CandidateScoreBuilder` の hiragana bonus（score 100）を付与する。
    public var hiraganaPreferredSet: Set<String> = []
    static let sentenceTerminators: Set<String> = ["。", "！", "？"]
    /// 文脈をリセットせず、かつ N-gram・履歴にも記録しない句読点。
    /// pushCommitted でスキップすることで直前単語が prev のまま維持される。
    static let readingPunctuations: Set<String> = ["、", "・", "…"]

    static func isPunctuation(_ text: String) -> Bool {
        readingPunctuations.contains(text) || sentenceTerminators.contains(text)
    }

    public var state = CompositionState()
    public var candidateSession = CandidateSession()
    /// `activateServer` 直後に IMK が英数/かなキーを echo するのを 1 回だけ無視する（bc3c628）。
    /// 英数キー押下そのものの二重送信ではない。
    ///
    /// | 操作 | 値 |
    /// |------|-----|
    /// | **set `true`** | `InputController.activateServer` のみ |
    /// | **clear `false`** | 次の `handle()` 入口で take 消費（英数/かな echo 抑制の有無に関わらず） |
    public var ignoreNextModeSwitch = false
    /// 本番 `InputController` のみ `true`。`.whileTyping` で AzooKey を同期呼ばず `pendingAzooKeyReading` を返す。
    public var deferAzooKeyWhileTyping = false
    /// 直近 `syncMarkedText` で IMK に送った内容。同一なら `setMarkedText` をスキップしてちらつきを抑える。
    private var lastSyncedMarkedText: String?
    private var lastSyncedMarkedSelection: NSRange?
    /// 直近 `handle()` の AzooKey 非同期取得対象読み（`deferAzooKeyWhileTyping` 有効時のみ非 nil になり得る）。
    public private(set) var pendingAzooKeyReading: String?
    #if DEBUG
    /// 直近の `assembleCandidateList` で初期行を決めたときの診断情報。
    public internal(set) var lastCandidateBuildDiagnostics: CandidateBuildDiagnostics?
    #endif

    mutating func clearPendingAzooKeyReading() {
        pendingAzooKeyReading = nil
    }

    mutating func notePendingAzooKeyReading(_ reading: String?) {
        pendingAzooKeyReading = reading
    }
    public var isBracketMode: Bool { candidateSession.isBracketMode }
    /// 確定直後の Backspace を「誤変換の訂正」として扱うために保持する直前 1 件の学習キー。
    /// 不変条件: Backspace 以外のキー入力・ペナルティ実行後は `nil`。
    public var lastConfirmedContext: LastConfirmedContext? = nil
    /// 直前の確定の読み（`commitText` 時の `finalizedText`）。
    public var lastCommittedReading: String? = nil
    /// 現在変換セッションの打鍵蓄積。セッション終了（確定/Escape）でリセット。
    public var sessionTracker = InputSessionTracker()
    /// 操作中に溜まったホスト向けの記録。`InputEngine` が操作のたびに取り出して空にする。
    public internal(set) var effects = InputEffects()
    /// 左文脈の解決結果。`LeftContextSource` で組み立て、`InputController` / サンドボックスが各 keyDown 前に設定。
    public var leftContext: LeftContext = .empty
    /// IMK surrounding キャッシュ。`.invalidated` は `LeftContextSource.applyPostKeyDown` が `.empty` に遷移させる。
    ///
    /// | 操作 | 箇所 |
    /// |------|------|
    /// | **`.invalidated` にセット** | `pushCommitted` の文末記号（`。` `！` `？`）、ASCII モード Enter、組成空 Enter |
    /// | **`.empty` に遷移** | `LeftContextSource.applyPostKeyDown` |
    public var leftContextIMKCache = LeftContextIMKCache()
    public var committedHistory: [String] = []
    /// Zenzai 左文脈用。確定語ごとに加算（上限 50 字）。`leftContext.sessionBuffer` の素材 — 詳細は `LeftContextSource` MARK。
    public var sessionTextBuffer: String = ""
    public mutating func pushCommitted(_ text: String) {
        if InputHandler.sentenceTerminators.contains(text) {
            committedHistory.removeAll()
            leftContextIMKCache = .invalidated
            return
        }
        if InputHandler.readingPunctuations.contains(text) { return }
        committedHistory.append(text)
        if committedHistory.count > 5 { committedHistory.removeFirst() }
    }

    public mutating func appendToSessionBuffer(_ text: String) {
        guard !InputHandler.readingPunctuations.contains(text) else { return }
        sessionTextBuffer += text
        if sessionTextBuffer.count > 50 {
            sessionTextBuffer = String(sessionTextBuffer.suffix(50))
        }
    }

    public let db: DatabaseManager
    public var azooKeyConverter: any AzooKeyConverting
    /// peek で集めたローカルソースを同読みの inject まで再利用する（PLAN260718）。確定で消す。
    var localSourcesCache: (reading: String, sources: CandidateListSources)?

    /// 直前に確定した語の続き。組成なしのキーを挟むか、次の確定・Escape で空になる。
    public internal(set) var continuations: [Continuation] = []

    /// 出した続きの結末待ち。結末が決まったら `effects.continuationRecords` に 1 件出して `nil` に戻す。
    var pendingContinuationOutcome: PendingContinuationOutcome?

    public init(db: DatabaseManager = .shared, azooKeyConverter: (any AzooKeyConverting)? = nil) {
        self.db = db
        self.azooKeyConverter = azooKeyConverter ?? AzooKeyConverter()
        self.hiraganaPreferredSet = db.fetchHiraganaPreferredSet()
    }

    // MARK: - 公開インターフェース（`handle` は InputHandler+KeyDispatch.swift）

    /// 未確定テキストを確定する。candidate に明示的な選択がある場合はそちらを確定する。
    public mutating func commitComposition(client: TextInputClient, candidate: CandidateContext = .hidden) {
        guard state.isComposing else { return }
        azooKeyConverter.latencyStats.recordConfirmation(selectionDepth: candidate.isVisible ? candidate.selectedRow : nil)
        let inputKey = state.finalizedText
        let normalizedInput = inputKey.allSatisfy({ $0.isASCII }) ? inputKey.lowercased() : inputKey
        // commitText が lastCommittedReading を更新するため先に退避する
        let prevReadingForReTyped = lastCommittedReading
        let committedText: String
        var nextContinuations: [Continuation] = []
        if candidate.isVisible, let selected = candidate.selectedText {
            // 数字・日時は読みから毎回作る候補なので学習しない。行の source は dedup で履歴や AzooKey に
            // 上書きされうるので作り直し照合もする。作り直しは表示後に分が変わると外れるので source も見る。
            let source = candidate.rows.indices.contains(candidate.selectedRow) ? candidate.rows[candidate.selectedRow].source : nil
            if case .continuation(let isExact) = source, let continuation = continuation(text: selected) {
                // 読みを最後まで打ったときだけ、続きの部分も単独の語として学習する。
                if isExact { db.recordPrefixes(reading: continuation.reading, output: selected) }
                commitContinuation(continuation, client: client)
            } else {
                let isGenerated = source == .number || source == .dateTime
                    || Self.generateDateTimeCandidates(for: normalizedInput).contains(selected)
                    || Self.generateNumberCandidates(for: normalizedInput).contains(selected)
                if !isGenerated && !Self.isPunctuation(selected) {
                    let reading = resolvedHistoryReading(userReading: normalizedInput, inputKey: inputKey, output: selected)
                    // 学習の書き込みを待たずに済むよう、記録より先に引く。
                    nextContinuations = db.fetchContinuations(reading: reading, output: selected)
                    db.recordPrefixes(
                        reading: reading,
                        output: selected,
                        trimTrailingParticle: candidate.selectedShouldTrimTrailingJoshi
                    )
                }
                let conv = azooKeyConverter; let r = inputKey; let t = selected
                Task.detached(priority: .utility) { conv.commit(reading: r, text: t) }
                commitText(text: selected, skipHistory: isGenerated, client: client)
            }
            committedText = selected
        } else {
            if !Self.isPunctuation(inputKey) {
                nextContinuations = db.fetchContinuations(reading: normalizedInput, output: inputKey)
                db.recordPrefixes(reading: normalizedInput, output: inputKey)
            }
            commitText(text: inputKey, client: client)
            committedText = inputKey
        }
        continuations = nextContinuations
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        var anomaly: [String] = []
        if sessionTracker.scrollCount >= 4 { anomaly.append("deep_scroll") }
        if !inputKey.isEmpty, inputKey == prevReadingForReTyped { anomaly.append("re_typed") }
        // ユーザーが ↓↑ / Space で row N に動かしたのに、確定時の selectedRow が N より小さいと
        // 巻き戻り（async fetch の `.show` で row 0 にリセットされた等）が起きている。
        if candidate.isVisible, candidate.selectedRow < sessionTracker.maxObservedSelectedRow {
            anomaly.append("row_snapped_back")
        }
        effects.sessionRecord = sessionTracker.makeSessionRecord(
            ts: nowMs,
            reading: inputKey,
            committed: committedText,
            candidateDepth: candidate.isVisible ? candidate.selectedRow : nil,
            wasExplicit: candidate.isExplicitlySelected,
            anomaly: anomaly
        )
        recordCandidateDivergenceIfAny(
            reading: inputKey,
            committedText: committedText,
            wasExplicit: candidate.isExplicitlySelected,
            nowMs: nowMs
        )
        sessionTracker.reset()
        localSourcesCache = nil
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

    // MARK: - 共通ヘルパー（extension からも参照される）

    public mutating func commitText(
        text: String,
        skipHistory: Bool = false,
        client: TextInputClient
    ) {
        if state.isComposing && !skipHistory && !Self.isPunctuation(text),
           committedHistory.last != nil {
            lastCommittedReading = state.finalizedText
        }
        lastConfirmedContext = LastConfirmedContext(
            input: state.finalizedText,
            output: text
        )
        if !text.isEmpty {
            effects.commits.append(CommittedWord(output: text, reading: state.finalizedText))
        }
        pushCommitted(text)
        appendToSessionBuffer(text)
        invalidateMarkedTextSyncCache()
        client.insertText(text)
        state = CompositionState()
        localSourcesCache = nil
        continuations = []
    }

    /// F6–F10 の変換確定。composingText が空なら false を返す。
    public mutating func handleFunctionKey(keyCode: UInt16, client: TextInputClient) -> Bool {
        guard state.isComposing else { return false }
        state.absorbPendingIntoComposed()
        let hiragana = state.composedHiragana
        let text: String
        switch keyCode {
        case KeyCode.f6:  text = hiragana
        case KeyCode.f7:  text = KanaUtils.hiraganaToKatakana(hiragana)
        case KeyCode.f8:  text = KanaUtils.hiraganaToHankakuKatakana(hiragana)
        case KeyCode.f9:  text = KanaUtils.toZenkakuAscii(RomajiConverter.hiraganaToRomaji(hiragana))
        case KeyCode.f10: text = RomajiConverter.hiraganaToRomaji(hiragana)
        default: return false
        }
        let nextContinuations = db.fetchContinuations(reading: hiragana, output: text)
        db.recordPrefixes(reading: hiragana, output: text)
        commitText(text: text, client: client)
        continuations = nextContinuations
        return true
    }

    /// `CandidateAction` を `candidateSession` に反映し marked text を同期する。
    /// `.deleteSelected` は Shift+Delete（キー）専用。候補 UI の削除ボタンは `removeCandidate` 経路（`InputController.onDelete`）。
    /// 候補ウィンドウ更新は `InputController` のみ。
    public mutating func applyCandidateAction(_ action: CandidateAction, client: TextInputClient) {
        if case .deleteSelected = action,
           let text = candidateSession.selectedText {
            db.deleteHistory(output: text)
            invalidateLocalSourcesCache()
        }
        candidateSession.apply(action)
        sessionTracker.trackSelectedRow(candidateSession.selectedRow)
        syncMarkedText(client: client)
    }

    /// 組成中に履歴・辞書を書き換えた直後（Shift+Delete / 候補 UI 削除等）に呼ぶ。
    /// 同読みのリビルドが `localSourcesCache` の古いローカルソースを再利用して、
    /// 削除済み候補が復活するのを防ぐ（確定時は `commitComposition` 等が破棄する）。
    public mutating func invalidateLocalSourcesCache() {
        localSourcesCache = nil
    }

    /// `commitText` 後など、次の `syncMarkedText` で dedup しないようキャッシュを破棄する。
    public mutating func invalidateMarkedTextSyncCache() {
        lastSyncedMarkedText = nil
        lastSyncedMarkedSelection = nil
    }

    /// 組成バッファと `candidateSession` の選択行から marked text を組み立てる。
    /// 通常は `applyCandidateAction` 経由。キー外（候補 UI 削除など）は `syncMarkedText` を直接呼ぶ。
    public mutating func syncMarkedText(client: TextInputClient) {
        let session = candidateSession
        let text = MarkedTextSync.resolve(
            isBracketMode: isBracketMode,
            candidateVisible: session.isVisible,
            isExplicitlySelected: session.isExplicitlySelected,
            composedHiragana: state.composedHiragana,
            pendingRomaji: state.pendingRomaji,
            composingText: state.composingText,
            selectedCandidate: session.selectedText
        )
        let selection = NSRange(location: text.utf16.count, length: 0)
        if text == lastSyncedMarkedText, selection == lastSyncedMarkedSelection {
            return
        }
        lastSyncedMarkedText = text
        lastSyncedMarkedSelection = selection
        client.setMarkedText(text, selectionRange: selection)
    }

    public mutating func doBackspace(client: TextInputClient) -> (consumed: Bool, candidateAction: CandidateAction) {
        let wasExplicitBeforeBackspace = candidateSession.isVisible && candidateSession.isExplicitlySelected
        let (handled, _) = state.backspace()
        if handled {
            sessionTracker.trackBackspaceContext(
                wasExplicit: wasExplicitBeforeBackspace,
                composedAfter: state.composedHiragana.count
            )
        }
        if !handled, let ctx = lastConfirmedContext {
            db.penalizeAll(
                input: ctx.input,
                output: ctx.output
            )
            lastConfirmedContext = nil
            effects.penalized = true
        }
        guard handled else { return (false, .none) }
        // BS は読みを 1 戻す操作なので常に .whileTyping で rebuild する。
        // explicit を維持して rebuild すると selectedRow=0 で別語に強制スナップし
        // marked text がちらつく（例: 幹事 row=1 → BS → 間 row=0 が即 marked される）。
        // .whileTyping なら row=0 でも passive 扱いで markedText がひらがな組成のまま落ち着く。
        //
        // 打鍵側の `>=2` 閾値（`state.backspace()` が返す `needsRefresh`）は
        // 「2 char で初めて候補を出す」ためのもの。BS では「2 char で出ていた候補が
        // 1 BS で消える」体感を避けるため、composedHiragana が残っている限り rebuild する。
        // 1 char passive 候補は Space 経由でも到達可能な状態なので新規リスクはない。
        let shouldRefresh = !state.composedHiragana.isEmpty
        let action: CandidateAction = shouldRefresh ? buildCandidateListForTrigger(.whileTyping) : .dismiss
        return (true, action)
    }

    public mutating func doEscape(client: TextInputClient) -> (consumed: Bool, candidateAction: CandidateAction) {
        let reading = state.finalizedText
        let wasExplicit = candidateSession.isExplicitlySelected
        guard state.reset() else { return (false, .none) }
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        var anomaly: [String] = []
        if reading.count >= 3 { anomaly.append("escaped_long") }
        effects.sessionRecord = sessionTracker.makeSessionRecord(
            ts: nowMs,
            reading: reading,
            committed: nil,
            candidateDepth: nil,
            wasExplicit: wasExplicit,
            anomaly: anomaly
        )
        sessionTracker.reset()
        localSourcesCache = nil
        continuations = []
        return (true, .dismiss)
    }
}
