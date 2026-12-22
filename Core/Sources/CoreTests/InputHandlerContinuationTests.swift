import XCTest
@testable import KeynacoCore
@testable import KeynacoTestSupport

/// 確定直後の続き（「ありがとう」→「ございます」）。keyDown の経路は本番と同じ `InputEngine`。
@MainActor
final class InputHandlerContinuationTests: XCTestCase {
    private var engine: InputEngine!
    private var client: MockTextClient!
    private var db: DatabaseManager { engine.handler.db }

    override func setUp() async throws {
        let db = DatabaseManager(inMemory: true)
        db.seedHiraganaPreferredWords()
        engine = InputEngine(handler: InputHandler(db: db, azooKeyConverter: BaseAzooKeyStub()))
        client = MockTextClient()
    }

    private static let environment = InputEngine.Environment(
        resolveLeftContext: { _, _ in .empty },
        surroundingSnapshot: { nil },
        renderCandidates: { _, _ in }
    )

    private func type(_ romaji: String) {
        for c in romaji {
            _ = engine.keyDown(
                .init(keyCode: 0, characters: String(c), baseCharacters: String(c), modifiers: []),
                client: client, environment: Self.environment
            )
        }
    }

    @discardableResult
    private func press(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> Bool {
        engine.keyDown(
            .init(keyCode: keyCode, characters: nil, baseCharacters: nil, modifiers: modifiers),
            client: client, environment: Self.environment
        ).consumed
    }

    private func learn(_ reading: String, _ output: String, times: Int) {
        for _ in 0..<times { db.recordPrefixes(reading: reading, output: output) }
    }

    /// 「ありがとう」を読みのまま確定する（F6。打鍵中の候補の並びに左右されない）。
    private func commitArigatou() {
        type("arigatou")
        press(KeyCode.f6)
        XCTAssertEqual(client.inserted.last, "ありがとう")
    }

    private func count(_ reading: String, _ output: String) -> Int {
        db.fetchAllHistory().first { $0.input == reading && $0.output == output }?.count ?? 0
    }

    // MARK: - 確定した瞬間

    func testContinuationIsShownAsMarkedTextRightAfterCommitAndEnterAcceptsIt() {
        learn("ありがとうございます", "ありがとうございます", times: 2)
        commitArigatou()
        XCTAssertEqual(client.markedText, "ございます")
        XCTAssertEqual(engine.handler.candidateSession.candidates, ["ございます"])

        XCTAssertTrue(press(KeyCode.enter))
        XCTAssertEqual(client.inserted, ["ありがとう", "ございます"])
        XCTAssertEqual(client.markedText, "")
        XCTAssertFalse(engine.handler.candidateSession.isVisible)
        XCTAssertEqual(count("ありがとうございます", "ありがとうございます"), 3, "学習は元の語に付ける")
        XCTAssertEqual(count("ございます", "ございます"), 0)

        XCTAssertFalse(press(KeyCode.enter), "続きは 1 語だけ。次の Enter はアプリへ渡す")
    }

    func testEnterCommitPathAlsoShowsContinuation() {
        learn("とうきょう", "東京", times: 5)
        learn("とうきょうとちょう", "東京都庁", times: 2)
        type("toukyou")
        press(KeyCode.space)
        XCTAssertEqual(engine.handler.candidateSession.selectedText, "東京")
        press(KeyCode.enter)
        XCTAssertEqual(client.inserted, ["東京"])
        XCTAssertEqual(client.markedText, "都庁")
    }

    func testWordCommittedOnceWaitsForTyping() {
        learn("ありがとうございます", "ありがとうございます", times: 1)
        commitArigatou()
        XCTAssertEqual(client.markedText, "")
        XCTAssertFalse(engine.handler.candidateSession.isVisible)
        type("go")
        XCTAssertEqual(engine.handler.candidateSession.selectedText, "ございます")
    }

    func testUserDictWordIsShownImmediately() {
        db.addUserDict(input: "ありがとうございます", output: "ありがとうございます")
        commitArigatou()
        XCTAssertEqual(client.markedText, "ございます")
    }

    func testTabMovesToNextContinuation() {
        learn("ありがとうございます", "ありがとうございます", times: 5)
        learn("ありがとうございました", "ありがとうございました", times: 2)
        commitArigatou()
        press(KeyCode.tab)
        XCTAssertEqual(client.markedText, "ございました")
        press(KeyCode.enter)
        XCTAssertEqual(client.inserted.last, "ございました")
    }

    func testEscapeAndBackspaceRemoveOnlyTheContinuation() {
        learn("ありがとうございます", "ありがとうございます", times: 2)
        for key in [KeyCode.escape, KeyCode.backspace] {
            client = MockTextClient()
            commitArigatou()
            XCTAssertTrue(press(key))
            XCTAssertEqual(client.inserted, ["ありがとう"])
            XCTAssertEqual(client.markedText, "")
            type("go")
            XCTAssertNotEqual(engine.handler.candidateSession.selectedText, "ございます", "消したあとは続きにしない")
            press(KeyCode.escape)
        }
    }

    func testShiftEnterAndCommandKeysPassThroughWithoutCommitting() {
        learn("ありがとうございます", "ありがとうございます", times: 2)
        for modifiers: NSEvent.ModifierFlags in [.shift, .command] {
            client = MockTextClient()
            commitArigatou()
            XCTAssertFalse(press(KeyCode.enter, modifiers))
            XCTAssertEqual(client.inserted, ["ありがとう"])
            XCTAssertEqual(client.markedText, "")
        }
    }

    /// Space は変換ではなく空白なので、続きだけ消してアプリへ渡す。
    func testSpacePassesThroughAndRemovesContinuation() {
        learn("ありがとうございます", "ありがとうございます", times: 2)
        commitArigatou()
        XCTAssertEqual(client.markedText, "ございます")
        XCTAssertFalse(press(KeyCode.space))
        XCTAssertEqual(client.inserted, ["ありがとう"])
        XCTAssertEqual(client.markedText, "")
        XCTAssertFalse(engine.handler.candidateSession.isVisible)
        type("go")
        XCTAssertNotEqual(engine.handler.candidateSession.selectedText, "ございます")
    }

    func testPunctuationReplacesContinuation() {
        learn("ありがとうございます", "ありがとうございます", times: 2)
        commitArigatou()
        type(".")
        XCTAssertEqual(client.markedText, "。")
        XCTAssertTrue(engine.handler.candidateSession.isBracketMode)
        press(KeyCode.enter)
        XCTAssertEqual(client.inserted, ["ありがとう", "。"])
        type("go")
        XCTAssertNotEqual(engine.handler.candidateSession.selectedText, "ございます")
    }

    func testFocusChangeDropsContinuationWithoutCommitting() {
        learn("ありがとうございます", "ありがとうございます", times: 2)
        commitArigatou()
        XCTAssertNotNil(engine.commitForDeactivation(client: client))
        XCTAssertEqual(client.inserted, ["ありがとう"])
        XCTAssertEqual(client.markedText, "")
        XCTAssertFalse(engine.handler.candidateSession.isVisible)
    }

    // MARK: - 続きを打つ

    func testTypingKeepsContinuationOnTopFromFirstKana() {
        learn("ありがとうございます", "ありがとうございます", times: 2)
        learn("ご", "五", times: 50)
        commitArigatou()
        type("g")
        XCTAssertEqual(client.markedText, "g")
        type("o")
        XCTAssertEqual(client.markedText, "ご")
        XCTAssertEqual(engine.handler.candidateSession.candidates.first, "ございます")
        XCTAssertTrue(engine.handler.candidateSession.candidates.contains("五"))
        type("za")
        XCTAssertEqual(engine.handler.candidateSession.selectedText, "ございます")

        press(KeyCode.enter)
        XCTAssertEqual(client.inserted, ["ありがとう", "ございます"])
        XCTAssertEqual(count("ござ", "ございます"), 0, "途中の読みでは学習しない")
        XCTAssertEqual(count("ありがとうございます", "ありがとうございます"), 3)
    }

    func testSpacePrefersConversionOfTypedReading() {
        learn("ありがとうございます", "ありがとうございます", times: 2)
        learn("ご", "五", times: 1)
        commitArigatou()
        type("go")
        press(KeyCode.space)
        XCTAssertEqual(engine.handler.candidateSession.selectedText, "五")
        XCTAssertTrue(engine.handler.candidateSession.candidates.contains("ございます"))
    }

    /// 「東京」のあとの助詞「と」+ Enter を「都庁」にしない。
    func testParticleReadingStaysAboveContinuation() {
        learn("とうきょうとちょう", "東京都庁", times: 1)
        learn("とうきょう", "東京", times: 5)
        type("toukyou")
        press(KeyCode.space)
        press(KeyCode.enter)
        type("to")
        XCTAssertEqual(Array(engine.handler.candidateSession.candidates.prefix(2)), ["と", "都庁"])
        press(KeyCode.enter)
        XCTAssertEqual(client.inserted, ["東京", "と"])
    }

    // MARK: - 出さない場面

    /// 助詞や短い読みの確定は、同じ文字で始まるだけの語を続きにしない。
    func testParticlesAndSingleMoraDoNotProduceContinuations() {
        learn("できる", "できる", times: 5)
        learn("からだ", "からだ", times: 5)
        learn("きのう", "きのう", times: 5)
        XCTAssertTrue(db.fetchContinuations(reading: "で", output: "で").isEmpty)
        XCTAssertTrue(db.fetchContinuations(reading: "から", output: "から").isEmpty)
        XCTAssertTrue(db.fetchContinuations(reading: "き", output: "き").isEmpty)
    }

    func testFunctionalWordRemainderIsNotAContinuation() {
        learn("おもいます", "思います", times: 5)
        XCTAssertTrue(db.fetchContinuations(reading: "おもい", output: "思い").isEmpty)
    }

    /// 読みだけ、または表記だけが前方一致する語は続きにしない。
    func testReadingAndTextMustBothMatch() {
        learn("とうきょうとちょう", "東京都庁", times: 2)
        XCTAssertTrue(db.fetchContinuations(reading: "とうきょう", output: "東経").isEmpty)
        XCTAssertTrue(db.fetchContinuations(reading: "ひがし", output: "東").isEmpty)
    }

    /// 前方一致候補を途中の読みで選んでも、残りの読みは正しい位置で切る。
    func testCommitWithPartialReadingUsesFullReadingFromHistory() {
        learn("ありがとう", "ありがとう", times: 1)
        learn("ありがとうございます", "ありがとうございます", times: 2)
        let found = db.fetchContinuations(reading: "ありがと", output: "ありがとう")
        XCTAssertEqual(found.map(\.reading), ["ございます"])
    }

    // MARK: - 総当たり

    /// 続きが出た状態からどう打っても、入力欄の marked は状態と一致し、Enter はハイライト行を確定する。
    func testMarkedTextMatchesStateForEveryShortKeySequence() {
        let keys: [(String, UInt16)] = [
            ("g", 0), ("o", 0), (",", 43), ("␣", KeyCode.space), ("↓", KeyCode.downArrow), ("↑", KeyCode.upArrow),
            ("⌫", KeyCode.backspace), ("⎋", KeyCode.escape), ("⏎", KeyCode.enter),
        ]
        var sequences: [[(String, UInt16)]] = [[]]
        for _ in 0..<3 { sequences += sequences.flatMap { s in keys.map { s + [$0] } } }
        for sequence in sequences {
            let db = DatabaseManager(inMemory: true)
            engine = InputEngine(handler: InputHandler(db: db, azooKeyConverter: BaseAzooKeyStub()))
            client = MockTextClient()
            learn("ありがとうございます", "ありがとうございます", times: 5)
            learn("ありがとうございました", "ありがとうございました", times: 2)
            commitArigatou()
            for (label, code) in sequence {
                if code == 0 || code == 43 { type(label) } else { press(code) }
            }
            let session = engine.handler.candidateSession
            let state = engine.handler.state
            let label = sequence.map(\.0).joined()
            XCTAssertEqual(client.markedText, MarkedTextSync.resolve(
                isBracketMode: session.isBracketMode, candidateVisible: session.isVisible,
                isExplicitlySelected: session.isExplicitlySelected,
                composedHiragana: state.composedHiragana, pendingRomaji: state.pendingRomaji,
                composingText: state.composingText, selectedCandidate: session.selectedText
            ), label)
            let before = client.inserted.count
            press(KeyCode.enter)
            if let highlighted = session.selectedText {
                XCTAssertEqual(client.inserted.dropFirst(before).joined(), highlighted, label)
            }
        }
    }

    /// 上の総当たりに Tab・英数と「打鍵中の候補が非同期で届く」順序を加える（`★` は預かった取得を届ける）。
    func testMarkedTextMatchesStateWhenCandidatesArriveLate() async {
        let keys: [(String, UInt16)] = [
            ("g", 0), ("o", 0), (",", 43), ("␣", KeyCode.space), ("⇥", KeyCode.tab), ("↓", KeyCode.downArrow),
            ("⌫", KeyCode.backspace), ("⎋", KeyCode.escape), ("⏎", KeyCode.enter), ("英", KeyCode.eisu), ("★", 0),
        ]
        var sequences: [[(String, UInt16)]] = [[]]
        var frontier = sequences
        for _ in 0..<3 {
            frontier = frontier.flatMap { s in keys.map { s + [$0] } }
            sequences += frontier
        }
        for sequence in sequences {
            let db = DatabaseManager(inMemory: true)
            engine = InputEngine(handler: InputHandler(db: db, azooKeyConverter: ReadingEchoStub()))
            engine.handler.deferAzooKeyWhileTyping = true
            engine.scheduler.holdsFetchUntilReleased = true
            client = MockTextClient()
            learn("ありがとうございます", "ありがとうございます", times: 5)
            learn("ありがとうございました", "ありがとうございました", times: 2)
            commitArigatou()
            XCTAssertEqual(client.markedText, "ございます")
            for (label, code) in sequence {
                if label == "★" {
                    await engine.scheduler.releaseHeldFetch()
                } else if code == 0 || code == 43 {
                    type(label)
                } else {
                    press(code)
                }
            }
            let session = engine.handler.candidateSession
            let state = engine.handler.state
            let label = sequence.map(\.0).joined()
            XCTAssertEqual(client.markedText, MarkedTextSync.resolve(
                isBracketMode: session.isBracketMode, candidateVisible: session.isVisible,
                isExplicitlySelected: session.isExplicitlySelected,
                composedHiragana: state.composedHiragana, pendingRomaji: state.pendingRomaji,
                composingText: state.composingText, selectedCandidate: session.selectedText
            ), label)
            let before = client.inserted.count
            press(KeyCode.enter)
            let committed = client.inserted.dropFirst(before).joined()
            if session.isVisible, let highlighted = session.selectedText {
                XCTAssertEqual(committed, highlighted, label)
            } else {
                XCTAssertEqual(
                    committed, state.composedHiragana + RomajiConverter.forceFinalize(state.pendingRomaji), label
                )
            }
        }
    }

    /// 遅れて届いた候補の並べ直しで、続きが先頭から落ちない。
    func testContinuationStaysOnTopAfterCandidatesArrive() async {
        engine = InputEngine(handler: InputHandler(db: DatabaseManager(inMemory: true), azooKeyConverter: ReadingEchoStub()))
        engine.handler.deferAzooKeyWhileTyping = true
        engine.scheduler.holdsFetchUntilReleased = true
        learn("ありがとうございます", "ありがとうございます", times: 2)
        commitArigatou()
        type("goza")
        await engine.scheduler.releaseHeldFetch()
        XCTAssertEqual(engine.handler.candidateSession.candidates.first, "ございます")
        XCTAssertTrue(engine.handler.candidateSession.candidates.contains("漢ござ"))
        press(KeyCode.enter)
        XCTAssertEqual(client.inserted, ["ありがとう", "ございます"])
    }
}
