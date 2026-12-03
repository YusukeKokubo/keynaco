import AppKit

/// keyDown 1 回と、それに続く AzooKey 非同期候補の到着までを受け持つ唯一の経路。
/// 本番 `InputController`・サンドボックス・ベンチマークは全部これを呼ぶ。
///
/// ホストごとに違うもの（左文脈の取り方・IMK surrounding・候補ウィンドウ描画）だけを `Environment` で受け取る。
/// 手順をホスト側に書き足すと本番とサンドボックスがまたずれる（PLAN260704 の `KeyEventPipeline` は
/// `handle()` 前後だけを共有した結果、後処理・非同期適用・ベンチマークが 3 通りに分岐した）。
@MainActor
public final class InputEngine {
    public var handler: InputHandler
    public let scheduler = AzooKeyAsyncScheduler()
    private let signpost = KeydownLatencySignpost()

    public init(handler: InputHandler) {
        self.handler = handler
    }

    public struct KeyStroke: Sendable {
        public let keyCode: UInt16
        public let characters: String?
        public let baseCharacters: String?
        public let modifiers: NSEvent.ModifierFlags

        public init(keyCode: UInt16, characters: String?, baseCharacters: String?, modifiers: NSEvent.ModifierFlags) {
            self.keyCode = keyCode
            self.characters = characters
            self.baseCharacters = baseCharacters
            self.modifiers = modifiers
        }
    }

    public struct Environment {
        /// keyDown 前の左文脈解決。本番は IMK キャッシュ + カーソル位置、サンドボックスは擬似ドキュメント。
        public var resolveLeftContext: (_ sessionBuffer: String, _ imkCache: inout LeftContextIMKCache) -> LeftContext
        /// 組成が空から始まった keyDown でだけ呼ばれる。IMK の無いホストは `nil` を返す。
        public var surroundingSnapshot: () -> IMKSurroundingSnapshot?
        /// 候補ウィンドウへの反映。`candidateSession` は反映済み。
        /// keyDown 直後は `preferInPlaceRefresh == false`、非同期到着は表示中なら `true`。
        public var renderCandidates: @MainActor (_ action: CandidateAction, _ preferInPlaceRefresh: Bool) -> Void

        public init(
            resolveLeftContext: @escaping (String, inout LeftContextIMKCache) -> LeftContext,
            surroundingSnapshot: @escaping () -> IMKSurroundingSnapshot?,
            renderCandidates: @escaping @MainActor (CandidateAction, Bool) -> Void
        ) {
            self.resolveLeftContext = resolveLeftContext
            self.surroundingSnapshot = surroundingSnapshot
            self.renderCandidates = renderCandidates
        }
    }

    public struct KeyDownResult: Sendable {
        public let consumed: Bool
        public let candidateAction: CandidateAction
        /// この keyDown でクライアントに確定送出したテキスト（送出順）。
        public let insertedTexts: [String]
        /// この keyDown が確定直後 Backspace の `penalizeAll` を走らせたか。
        public let penalized: Bool
        /// `commitComposition` / `doEscape` が書いたセッション記録。
        public let sessionRecord: InputSessionRecord?
        public let divergenceRecord: CandidateDivergenceRecord?
    }

    public func keyDown(_ key: KeyStroke, client: TextInputClient, environment env: Environment) -> KeyDownResult {
        let recorder = InsertRecordingClient(client)
        handler.leftContext = env.resolveLeftContext(handler.sessionTextBuffer, &handler.leftContextIMKCache)
        warmRichCacheBeforeExplicitIfNeeded(keyCode: key.keyCode)
        let keyDownID = scheduler.recordKeyDown()
        signpost.onKeyDown(keyDownID: keyDownID)

        let composedHiraganaBefore = handler.state.composedHiragana
        let (consumed, action) = handler.handle(
            keyCode: key.keyCode,
            characters: key.characters,
            baseCharacters: key.baseCharacters,
            modifiers: key.modifiers,
            candidate: handler.candidateSession.makeContext(),
            client: recorder
        )
        let settled = scheduler.settleKeyDown(
            composedHiraganaBefore: composedHiraganaBefore,
            composedHiraganaAfter: handler.state.composedHiragana,
            leftContextAfter: handler.leftContext.azooKeyValue,
            requestedReading: handler.pendingAzooKeyReading,
            consumed: consumed,
            converter: handler.azooKeyConverter
        )
        if !settled.keptPending { signpost.discardOpenFetch() }

        let logs = drainLogs()
        let result = KeyDownResult(
            consumed: consumed,
            candidateAction: action,
            insertedTexts: recorder.insertedTexts,
            penalized: handler.lastKeyDownDidPenalize,
            sessionRecord: logs.sessionRecord,
            divergenceRecord: logs.divergenceRecord
        )

        let composedHiraganaWasEmpty = composedHiraganaBefore.isEmpty
        let newSnapshot = composedHiraganaWasEmpty && !handler.state.composedHiragana.isEmpty
            ? env.surroundingSnapshot()
            : nil
        handler.applyPostKeyDownCandidateAndIMK(
            consumed: consumed,
            action: action,
            client: recorder,
            composedHiraganaWasEmpty: composedHiraganaWasEmpty,
            didInsertText: !recorder.insertedTexts.isEmpty,
            newIMKSnapshot: newSnapshot
        )
        env.renderCandidates(consumed ? action : .none, false)
        signpost.endPeekUpdate(generation: keyDownID, stats: handler.azooKeyConverter.latencyStats)

        scheduleAzooKeyFetchIfNeeded(
            generation: settled.generation,
            consumed: consumed && !settled.keptPending,
            render: env.renderCandidates
        )
        return result
    }

    public func cancelAsyncWork() {
        scheduler.cancelPendingWork()
    }

    /// 入力ソースが有効になった直後（`activateServer`）。前のアプリの組成・文脈・候補を持ち越さない。
    public func activate(appBundleID: String?) {
        cancelAsyncWork()
        handler.state = CompositionState()
        handler.invalidateMarkedTextSyncCache()
        handler.committedHistory = []
        handler.sessionTextBuffer = ""
        LeftContextSource.resetCache(&handler.leftContextIMKCache)
        handler.leftContext = .empty
        handler.ignoreNextModeSwitch = true
        handler.deferAzooKeyWhileTyping = true
        handler.candidateSession.reset()
        handler.currentAppBundleID = appBundleID
    }

    /// IMK の `commitComposition`（フォーカス移動・入力ソース切替）。表示中の選択で組成を確定し、文脈を捨てる。
    /// 組成ひらがな無しで候補だけ出とる状態（括弧モード以外）は確定せず `nil` を返す。
    public func commitForDeactivation(client: TextInputClient) -> SessionLogs? {
        cancelAsyncWork()
        let session = handler.candidateSession
        guard !(session.isVisible && handler.state.composedHiragana.isEmpty && !session.isBracketMode) else {
            return nil
        }
        handler.commitComposition(client: client, candidate: session.makeContext(), trigger: .deactivate)
        let logs = drainLogs()
        handler.candidateSession.reset()
        LeftContextSource.resetCache(&handler.leftContextIMKCache)
        handler.leftContext = .empty
        return logs
    }

    /// 候補ウィンドウの削除ボタン（キー経路外）。履歴から消して行を除く。marked text の同期はホストが行う。
    /// キーボードの Shift+Delete は `CandidateAction.deleteSelected` 経由で、こちらは通らない。
    public func deleteCandidate(text: String, at row: Int) {
        handler.db.deleteHistory(output: text)
        handler.invalidateLocalSourcesCache()
        handler.candidateSession.removeCandidate(at: row)
    }

    public struct SessionLogs: Sendable {
        public let sessionRecord: InputSessionRecord?
        public let divergenceRecord: CandidateDivergenceRecord?
    }

    /// `commitComposition` / `doEscape` が `InputHandler` に置いた記録を引き取る。
    private func drainLogs() -> SessionLogs {
        defer {
            handler.pendingSessionRecord = nil
            handler.pendingDivergenceRecord = nil
        }
        return SessionLogs(
            sessionRecord: handler.pendingSessionRecord,
            divergenceRecord: handler.pendingDivergenceRecord
        )
    }

    /// Space 押下で debounce を潰す前に rich キャッシュを温める。
    private func warmRichCacheBeforeExplicitIfNeeded(keyCode: UInt16) {
        guard keyCode == KeyCode.space else { return }
        let state = handler.state
        guard !state.composedHiragana.isEmpty || !state.pendingRomaji.isEmpty else { return }
        scheduler.warmRichCacheForExplicit(
            reading: state.composedHiraganaAfterAbsorbingPending(),
            leftSideContext: handler.leftContext.azooKeyValue,
            converter: handler.azooKeyConverter
        )
    }

    private func scheduleAzooKeyFetchIfNeeded(
        generation: Int,
        consumed: Bool,
        render: @escaping @MainActor (CandidateAction, Bool) -> Void
    ) {
        guard consumed, let reading = handler.pendingAzooKeyReading else { return }
        signpost.beginFetchComplete(generation: generation)
        let converter = handler.azooKeyConverter
        let debounceNs = AzooKeyDebouncePolicy.nanoseconds(
            interKeyIntervalMs: scheduler.lastInterKeyIntervalMs,
            pendingRomaji: handler.state.pendingRomaji,
            reading: reading
        )
        converter.latencyStats.recordDebounce(ms: Double(debounceNs) / 1_000_000)
        if let interKeyMs = scheduler.lastInterKeyIntervalMs {
            converter.latencyStats.recordInterKey(ms: interKeyMs)
        }
        scheduler.schedule(
            generation: generation,
            reading: reading,
            leftSideContext: handler.leftContext.azooKeyValue,
            converter: converter,
            debounceNanoseconds: debounceNs
        ) { [weak self] candidates in
            self?.applyAsyncAzooKeyResult(
                generation: generation,
                reading: reading,
                candidates: candidates,
                render: render
            )
        }
    }

    private func applyAsyncAzooKeyResult(
        generation: Int,
        reading: String,
        candidates: [AzooKeyCandidate],
        render: @MainActor (CandidateAction, Bool) -> Void
    ) {
        let context = AsyncCandidateArrival.ApplyContext(
            candidateGeneration: scheduler.candidateGeneration,
            arrivalGeneration: generation,
            reading: reading,
            composedHiragana: handler.state.composedHiragana,
            isExplicitlySelected: handler.candidateSession.isExplicitlySelected,
            isComposing: handler.state.isComposing
        )
        guard AsyncCandidateArrival.shouldApply(context) else { return }

        let action = handler.rebuildCandidateList(
            reading: reading,
            azooKeyCandidates: candidates,
            trigger: .whileTyping
        )
        if case .none = action {
            signpost.endFetchComplete(generation: generation, stats: handler.azooKeyConverter.latencyStats)
            return
        }
        let wasVisible = handler.candidateSession.isVisible
        AsyncCandidateArrival.applyCandidateAction(
            session: &handler.candidateSession,
            action: action,
            preservation: AsyncCandidateArrival.rowPreservationSnapshot(from: handler.candidateSession)
        )
        render(action, wasVisible)
        signpost.endFetchComplete(generation: generation, stats: handler.azooKeyConverter.latencyStats)
    }
}

/// `handle()` 中の確定送出を記録する。didInsertText（IMK キャッシュ更新）と POS 分類の入力に使う。
private final class InsertRecordingClient: TextInputClient {
    private let base: TextInputClient
    private(set) var insertedTexts: [String] = []

    init(_ base: TextInputClient) {
        self.base = base
    }

    func insertText(_ text: String) {
        insertedTexts.append(text)
        base.insertText(text)
    }

    func setMarkedText(_ text: String, selectionRange: NSRange) {
        base.setMarkedText(text, selectionRange: selectionRange)
    }

    func setMarkedText(_ text: NSAttributedString, selectionRange: NSRange) {
        base.setMarkedText(text, selectionRange: selectionRange)
    }

    func selectedRange() -> NSRange {
        base.selectedRange()
    }

    func setMarkedText(_ text: String, selectionRange: NSRange, replacementRange: NSRange) {
        base.setMarkedText(text, selectionRange: selectionRange, replacementRange: replacementRange)
    }

    func cursorRect() -> NSRect {
        base.cursorRect()
    }
}
