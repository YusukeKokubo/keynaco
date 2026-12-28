import XCTest
@testable import KeynacoCore
@testable import KeynacoTestSupport

/// 本番・サンドボックス共通の keyDown → 非同期候補到着までの流れ。
@MainActor
final class InputEngineTests: XCTestCase {
    private var client: MockTextClient!
    private var renders: [(action: CandidateAction, preferInPlaceRefresh: Bool)] = []

    private func makeEngine(lines: [String] = ["漢字", "感じ"]) -> InputEngine {
        let db = DatabaseManager(inMemory: true)
        db.seedHiraganaPreferredWords()
        var handler = InputHandler(db: db, azooKeyConverter: LinesStub(lines: lines))
        handler.deferAzooKeyWhileTyping = true
        client = MockTextClient()
        renders = []
        return InputEngine(handler: handler)
    }

    private var environment: InputEngine.Environment {
        InputEngine.Environment(
            resolveLeftContext: { _, _ in .empty },
            surroundingSnapshot: { nil },
            renderCandidates: { [weak self] action, inPlace in
                self?.renders.append((action, inPlace))
            }
        )
    }

    @discardableResult
    private func type(_ engine: InputEngine, _ romaji: String) -> InputEngine.KeyDownResult? {
        var last: InputEngine.KeyDownResult?
        for c in romaji {
            let s = String(c)
            last = engine.keyDown(
                .init(keyCode: 0, characters: s, baseCharacters: s, modifiers: []),
                client: client,
                environment: environment
            )
        }
        return last
    }

    private func press(_ engine: InputEngine, _ keyCode: UInt16) -> InputEngine.KeyDownResult {
        engine.keyDown(
            .init(keyCode: keyCode, characters: nil, baseCharacters: nil, modifiers: []),
            client: client,
            environment: environment
        )
    }

    private func historyCount(_ engine: InputEngine, reading: String, output: String) -> Int? {
        engine.handler.db.fetchAllHistory().first { $0.input == reading && $0.output == output }?.count
    }

    func testDeferredFetchArrivesAsPassiveCandidates() async {
        let engine = makeEngine()
        type(engine, "kanzi")
        XCTAssertEqual(engine.handler.pendingAzooKeyReading, "かんじ")

        let idle = await engine.scheduler.waitUntilIdle(timeoutNanoseconds: 1_000_000_000)
        XCTAssertTrue(idle)
        XCTAssertTrue(engine.handler.candidateSession.candidates.contains("漢字"))
        XCTAssertEqual(engine.handler.candidateSession.panelInteraction, .passive)
        XCTAssertEqual(client.markedText, "かんじ")
        guard case .show = renders.last?.action else {
            return XCTFail("async arrival should render .show, got \(String(describing: renders.last))")
        }
    }

    /// AzooKey の到着前に登録語だけが 1 行目に来て Enter で確定される、を起こさない。
    func testUserDictWordWaitsForAzooKeyAndStaysBelowFirstRow() async {
        let engine = makeEngine(lines: ["メア"])
        engine.handler.db.addUserDict(input: "めあど", output: "a@example.com")
        type(engine, "mea")
        XCTAssertFalse(engine.handler.candidateSession.candidates.contains("a@example.com"))

        let idle = await engine.scheduler.waitUntilIdle(timeoutNanoseconds: 1_000_000_000)
        XCTAssertTrue(idle)
        XCTAssertEqual(Array(engine.handler.candidateSession.candidates.prefix(2)), ["メア", "a@example.com"])

        _ = press(engine, KeyCode.downArrow)
        _ = press(engine, KeyCode.enter)
        XCTAssertEqual(client.inserted.last, "a@example.com")
        XCTAssertEqual(historyCount(engine, reading: "めあど", output: "a@example.com"), 1)
    }

    /// 文頭（確定履歴なし）の確定でも、POS 分類に渡す読みが付く（ISSUE261203）。
    func testEnterReturnsCommitWithReadingAndSessionRecord() {
        let engine = makeEngine()
        type(engine, "ai")
        let result = press(engine, KeyCode.enter)
        XCTAssertTrue(result.consumed)
        XCTAssertEqual(result.effects.commits, [CommittedWord(output: "あい", reading: "あい")])
        XCTAssertEqual(result.effects.sessionRecord?.committed, "あい")
        XCTAssertNil(engine.handler.effects.sessionRecord)
        XCTAssertTrue(engine.handler.effects.commits.isEmpty)
        guard case .dismiss = renders.last?.action else {
            return XCTFail("enter should render .dismiss, got \(String(describing: renders.last))")
        }
    }

    /// 未消費キーでも invalidated な IMK キャッシュは片付ける（ASCII 以外の矢印キー等）。
    func testUnconsumedKeyStillClearsInvalidatedIMKCache() {
        let engine = makeEngine()
        engine.handler.leftContextIMKCache = .invalidated
        let result = press(engine, KeyCode.leftArrow)
        XCTAssertFalse(result.consumed)
        XCTAssertFalse(engine.handler.leftContextIMKCache.isInvalidated)
        guard case CandidateAction.none? = renders.last?.action else {
            return XCTFail("unconsumed key renders .none, got \(String(describing: renders.last))")
        }
    }

    func testActivateDropsCompositionAndContextFromPreviousApp() {
        let engine = makeEngine()
        type(engine, "ai")
        engine.handler.sessionTextBuffer = "前の文"
        engine.activate()

        XCTAssertFalse(engine.handler.state.isComposing)
        XCTAssertEqual(engine.handler.sessionTextBuffer, "")
        XCTAssertEqual(engine.handler.candidateSession.panelInteraction, .hidden)
        XCTAssertFalse(engine.scheduler.hasPendingWork)
    }

    func testCommitForDeactivationCommitsCompositionAndReturnsLogs() {
        let engine = makeEngine()
        type(engine, "ai")
        let logs = engine.commitForDeactivation(client: client)

        XCTAssertEqual(client.inserted, ["あい"])
        XCTAssertEqual(logs?.sessionRecord?.committed, "あい")
        XCTAssertFalse(engine.handler.state.isComposing)
        XCTAssertNil(engine.handler.effects.sessionRecord)
    }

    /// 打鍵中に自動で出た候補は選んでいないので、欄を移っても入力欄に見えている読みのまま確定する。
    func testCommitForDeactivationKeepsReadingWhenCandidateIsNotSelected() async {
        let engine = makeEngine()
        type(engine, "kanzi")
        _ = await engine.scheduler.waitUntilIdle(timeoutNanoseconds: 1_000_000_000)
        XCTAssertEqual(engine.handler.candidateSession.panelInteraction, .passive)
        XCTAssertNotEqual(engine.handler.candidateSession.selectedText, "かんじ")

        let shown = client.markedText
        let effects = engine.commitForDeactivation(client: client)

        XCTAssertEqual(shown, "かんじ")
        XCTAssertEqual(client.inserted, [shown])
        XCTAssertEqual(effects?.sessionRecord?.committed, "かんじ")
        XCTAssertNil(effects?.sessionRecord?.candidateDepth)
        XCTAssertEqual(historyCount(engine, reading: "かんじ", output: "かんじ"), 1)
    }

    func testCommitForDeactivationKeepsExplicitlySelectedCandidate() async {
        let engine = makeEngine()
        type(engine, "kanzi")
        _ = await engine.scheduler.waitUntilIdle(timeoutNanoseconds: 1_000_000_000)
        _ = press(engine, KeyCode.space)
        XCTAssertEqual(engine.handler.candidateSession.panelInteraction, .explicit)

        let shown = client.markedText
        let effects = engine.commitForDeactivation(client: client)

        XCTAssertNotEqual(shown, "かんじ")
        XCTAssertEqual(client.inserted, [shown])
        XCTAssertEqual(effects?.sessionRecord?.wasExplicit, true)
    }

    /// 確定 → 別の欄へ移動 → 戻って最初の Backspace は、確定の取り消しではないので学習回数を減らさない。
    func testBackspaceAfterReactivationDoesNotPenalizePreviousCommit() {
        let engine = makeEngine()
        type(engine, "ai")
        _ = press(engine, KeyCode.enter)
        XCTAssertEqual(historyCount(engine, reading: "あい", output: "あい"), 1)

        _ = engine.commitForDeactivation(client: client)
        engine.activate()
        let result = press(engine, KeyCode.backspace)

        XCTAssertFalse(result.effects.penalized)
        XCTAssertEqual(historyCount(engine, reading: "あい", output: "あい"), 1)
    }

    /// 組成中のままフォーカスが移り、`commitForDeactivation` が確定した語も同じ。
    func testBackspaceAfterReactivationDoesNotPenalizeDeactivationCommit() {
        let engine = makeEngine()
        type(engine, "ai")
        _ = engine.commitForDeactivation(client: client)
        XCTAssertEqual(historyCount(engine, reading: "あい", output: "あい"), 1)

        engine.activate()
        let result = press(engine, KeyCode.backspace)

        XCTAssertFalse(result.effects.penalized)
        XCTAssertEqual(historyCount(engine, reading: "あい", output: "あい"), 1)
    }

    func testBackspaceRightAfterCommitStillPenalizes() {
        let engine = makeEngine()
        type(engine, "ai")
        _ = press(engine, KeyCode.enter)
        let result = press(engine, KeyCode.backspace)

        XCTAssertTrue(result.effects.penalized)
        XCTAssertNil(historyCount(engine, reading: "あい", output: "あい"))
    }

    func testDeleteCandidateRemovesHistoryAndRow() {
        let engine = makeEngine()
        engine.handler.db.recordPrefixes(reading: "かんじ", output: "幹事")
        engine.handler.candidateSession.apply(.show(texts: ["幹事", "漢字"], fixedEnd: 0))

        engine.deleteCandidate(text: "幹事", at: 0)

        XCTAssertEqual(engine.handler.candidateSession.candidates, ["漢字"])
        XCTAssertFalse(engine.handler.db.fetchAllHistory().contains { $0.output == "幹事" })
    }
}

private final class LinesStub: BaseAzooKeyStub, @unchecked Sendable {
    let lines: [String]

    init(lines: [String]) {
        self.lines = lines
        super.init()
    }

    override func requestCandidates(
        hiragana: String,
        leftSideContext: String?,
        richCandidates: Bool
    ) -> [AzooKeyCandidate] {
        lines.map { AzooKeyCandidate.text($0) }
    }
}
