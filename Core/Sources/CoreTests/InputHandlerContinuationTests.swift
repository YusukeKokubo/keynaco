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

    func testContinuationIsShownRightAfterCommitAndTabThenEnterAcceptsIt() {
        learn("ありがとうございます", "ありがとうございます", times: 2)
        commitArigatou()
        XCTAssertEqual(engine.handler.candidateSession.candidates, ["ございます"])
        XCTAssertNil(engine.handler.candidateSession.selectedText)
        XCTAssertEqual(client.markedText, "", "選ぶまでは入力欄に出さない")

        XCTAssertTrue(press(KeyCode.tab))
        XCTAssertEqual(client.markedText, "ございます")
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
        XCTAssertEqual(engine.handler.candidateSession.candidates, ["都庁"])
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
        XCTAssertEqual(engine.handler.candidateSession.candidates, ["ございます"])
    }

    /// 続きのある語・無い語を確定した直後に `keys` を順に押し、外から見える結果を返す。
    private func resultAfterCommit(
        hasContinuation: Bool, _ keys: [(UInt16, NSEvent.ModifierFlags)]
    ) -> [String] {
        engine = InputEngine(handler: InputHandler(
            db: DatabaseManager(inMemory: true), azooKeyConverter: BaseAzooKeyStub()))
        client = MockTextClient()
        if hasContinuation { learn("ありがとうございます", "ありがとうございます", times: 5) }
        commitArigatou()
        XCTAssertEqual(engine.handler.candidateSession.isVisible, hasContinuation)
        let consumed = keys.map { press($0.0, $0.1) }.last ?? false
        XCTAssertFalse(engine.handler.candidateSession.isVisible, "\(keys)")
        return [
            "consumed=\(consumed)", "count=\(count("ありがとう", "ありがとう"))",
            "ascii=\(engine.handler.isAsciiMode)", "history=\(engine.handler.committedHistory)",
            "buffer=\(engine.handler.sessionTextBuffer)", "marked=\(client.markedText)",
        ] + client.inserted
    }

    private static let keysThatIgnoreContinuation: [(UInt16, NSEvent.ModifierFlags)] = [
        (KeyCode.enter, []), (KeyCode.enter, .shift), (KeyCode.enter, .command), (KeyCode.space, []),
        (KeyCode.escape, []), (KeyCode.backspace, []), (KeyCode.backspace, .shift), (KeyCode.backspace, .command),
        (KeyCode.upArrow, []), (KeyCode.leftArrow, []), (KeyCode.rightArrow, []),
        (KeyCode.downArrow, .shift), (KeyCode.downArrow, .command), (KeyCode.downArrow, .option),
        (KeyCode.downArrow, .control), (KeyCode.tab, .shift), (KeyCode.tab, .control), (KeyCode.tab, .command),
        (KeyCode.eisu, []), (KeyCode.kana, []), (KeyCode.f6, []), (KeyCode.f7, []), (KeyCode.f10, []),
    ]

    /// 選ばなければ、確定直後のキーは続きが無いときと同じ結果になる。続きはそこで消える。
    func testUnselectedContinuationDoesNotChangeOtherKeys() {
        for key in Self.keysThatIgnoreContinuation {
            XCTAssertEqual(
                resultAfterCommit(hasContinuation: true, [key]),
                resultAfterCommit(hasContinuation: false, [key]), "\(key)"
            )
            _ = resultAfterCommit(hasContinuation: true, [key])
            type("go")
            XCTAssertNotEqual(engine.handler.candidateSession.selectedText, "ございます", "\(key)")
        }
    }

    /// 選んだ続きは、移動・取り消し・Enter 以外のキーで確定してから、そのキーを処理する。
    func testOtherKeysCommitSelectedContinuationFirst() {
        let keys: [(UInt16, NSEvent.ModifierFlags)] = [
            (KeyCode.enter, .shift), (KeyCode.enter, .command), (KeyCode.space, []),
            (KeyCode.leftArrow, []), (KeyCode.rightArrow, []), (KeyCode.eisu, []),
        ]
        for key in keys {
            let plain = resultAfterCommit(hasContinuation: false, [key])
            let selected = resultAfterCommit(hasContinuation: true, [(KeyCode.tab, []), key])
            XCTAssertEqual(client.inserted, ["ありがとう", "ございます"], "\(key)")
            XCTAssertEqual(client.markedText, "", "\(key)")
            XCTAssertEqual(selected[0], plain[0], "\(key)")
            XCTAssertEqual(count("ありがとうございます", "ありがとうございます"), 6, "\(key)")
            press(KeyCode.backspace)
            XCTAssertEqual(count("ありがとうございます", "ありがとうございます"), 6, "取り消しの Backspace ではない")
        }
    }

    func testCharactersCommitSelectedContinuationFirst() {
        for (typed, marked) in [("k", "k"), ("ka", "か"), (".", "。")] {
            _ = resultAfterCommit(hasContinuation: false, [])
            learn("ありがとうございます", "ありがとうございます", times: 5)
            commitArigatou()
            press(KeyCode.tab)
            type(typed)
            XCTAssertEqual(client.inserted.last, "ございます")
            XCTAssertEqual(client.markedText, marked)
        }
    }

    /// いつもの候補と同じく、↓ でも選べる。
    func testDownArrowSelectsFirstThenMoves() {
        learn("ありがとうございます", "ありがとうございます", times: 5)
        learn("ありがとうございました", "ありがとうございました", times: 2)
        commitArigatou()
        // 実機の矢印キーには numericPad と function が付く。
        XCTAssertTrue(press(KeyCode.downArrow, [.numericPad, .function]))
        XCTAssertEqual(client.markedText, "ございます")
        press(KeyCode.downArrow)
        XCTAssertEqual(client.markedText, "ございました")
        press(KeyCode.enter)
        XCTAssertEqual(client.inserted, ["ありがとう", "ございました"])
    }

    func testTabSelectsFirstThenMoves() {
        learn("ありがとうございます", "ありがとうございます", times: 5)
        learn("ありがとうございました", "ありがとうございました", times: 2)
        commitArigatou()
        press(KeyCode.tab)
        XCTAssertEqual(client.markedText, "ございます")
        press(KeyCode.downArrow)
        XCTAssertEqual(client.markedText, "ございました")
        press(KeyCode.upArrow)
        XCTAssertEqual(client.markedText, "ございます")
        press(KeyCode.tab)
        press(KeyCode.tab, .shift)
        XCTAssertEqual(client.markedText, "ございます")
    }

    func testTabMovesToNextContinuation() {
        learn("ありがとうございます", "ありがとうございます", times: 5)
        learn("ありがとうございました", "ありがとうございました", times: 2)
        commitArigatou()
        press(KeyCode.tab)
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
            press(KeyCode.tab)
            XCTAssertTrue(press(key))
            XCTAssertEqual(client.inserted, ["ありがとう"])
            XCTAssertEqual(client.markedText, "")
            type("go")
            XCTAssertNotEqual(engine.handler.candidateSession.selectedText, "ございます", "消したあとは続きにしない")
            press(KeyCode.escape)
        }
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

    func testFocusChangeCommitsOnlySelectedContinuation() {
        for selects in [false, true] {
            engine = InputEngine(handler: InputHandler(
                db: DatabaseManager(inMemory: true), azooKeyConverter: BaseAzooKeyStub()))
            client = MockTextClient()
            learn("ありがとうございます", "ありがとうございます", times: 2)
            commitArigatou()
            if selects { press(KeyCode.tab) }
            XCTAssertNotNil(engine.commitForDeactivation(client: client))
            XCTAssertEqual(client.inserted, selects ? ["ありがとう", "ございます"] : ["ありがとう"])
            XCTAssertEqual(client.markedText, "")
            XCTAssertFalse(engine.handler.candidateSession.isVisible)
            XCTAssertEqual(count("ありがとうございます", "ありがとうございます"), selects ? 3 : 2)
        }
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
            XCTAssertTrue(engine.handler.candidateSession.isContinuationMode)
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

    // MARK: - 結末のログ

    /// 続きを 2 つ出してからキーを順に送り、出た記録をすべて返す。
    private func outcomes(_ keys: (InputEngine.KeyStroke)...) -> [ContinuationRecord] {
        let db = DatabaseManager(inMemory: true)
        engine = InputEngine(handler: InputHandler(db: db, azooKeyConverter: BaseAzooKeyStub()))
        client = MockTextClient()
        learn("ありがとうございます", "ありがとうございます", times: 5)
        learn("ありがとうございました", "ありがとうございました", times: 2)
        commitArigatou()
        XCTAssertTrue(engine.handler.candidateSession.isContinuationMode)
        return keys.flatMap {
            engine.keyDown($0, client: client, environment: Self.environment).effects.continuationRecords
        }
    }

    private static func key(
        _ keyCode: UInt16, _ characters: String? = nil, _ modifiers: NSEvent.ModifierFlags = []
    ) -> InputEngine.KeyStroke {
        .init(keyCode: keyCode, characters: characters, baseCharacters: characters, modifiers: modifiers)
    }

    private static func char(_ c: String) -> InputEngine.KeyStroke { key(0, c) }

    func testEachContinuationIsRecordedOnceWithItsOutcome() {
        let enter = Self.key(KeyCode.enter, "\r")
        let tab = Self.key(KeyCode.tab, "\t")
        let cases: [(String, [ContinuationRecord], ContinuationOutcome)] = [
            ("Tab, Enter", outcomes(tab, enter, enter), .accepted),
            ("Tab, Tab, Enter", outcomes(tab, tab, enter), .acceptedOther),
            ("Enter", outcomes(enter, enter), .ignoredEnter),
            ("Tab, 1 文字", outcomes(tab, Self.char("k"), Self.char("a")), .accepted),
            ("Escape", outcomes(Self.key(KeyCode.escape, "\u{1B}")), .passedThrough),
            ("Tab, Escape", outcomes(tab, Self.key(KeyCode.escape, "\u{1B}"), Self.char("g"), Self.char("o")), .dismissed),
            ("Backspace", outcomes(Self.key(KeyCode.backspace, "\u{7F}"), Self.char("g"), Self.char("o")), .passedThrough),
            ("Tab, Backspace", outcomes(tab, Self.key(KeyCode.backspace, "\u{7F}"), Self.char("g"), Self.char("o")), .dismissed),
            ("go za Enter", outcomes(
                Self.char("g"), Self.char("o"), Self.char("z"), Self.char("a"), enter), .typedMatch),
            ("ka", outcomes(Self.char("k"), Self.char("a"), enter), .typedOther),
            ("句読点", outcomes(Self.key(47, "."), enter), .typedOther),
            ("g Backspace", outcomes(Self.char("g"), Self.key(KeyCode.backspace, "\u{7F}")), .typedOther),
            ("Shift+Enter", outcomes(Self.key(KeyCode.enter, "\r", .shift)), .ignoredEnter),
            ("Space", outcomes(Self.key(KeyCode.space, " ")), .passedThrough),
            ("Cmd+A", outcomes(Self.key(0, "a", .command)), .passedThrough),
            ("英数", outcomes(Self.key(KeyCode.eisu, "")), .passedThrough),
            ("→", outcomes(Self.key(KeyCode.rightArrow, "\u{F703}")), .passedThrough),
        ]
        for (label, records, expected) in cases {
            XCTAssertEqual(records.map(\.outcome), [expected], label)
            XCTAssertEqual(records.first?.shownCount, 2, label)
        }
    }

    func testTypedOutcomeWaitsForFirstKana() {
        XCTAssertTrue(outcomes(Self.char("g")).isEmpty)
        let effects = engine.commitForDeactivation(client: client)
        XCTAssertEqual(effects?.continuationRecords.map(\.outcome), [.typedOther])
    }

    func testFocusChangeIsRecordedOnce() {
        XCTAssertTrue(outcomes().isEmpty)
        XCTAssertEqual(
            engine.commitForDeactivation(client: client)?.continuationRecords.map(\.outcome), [.focusLost]
        )
        engine.activate()
        XCTAssertTrue(engine.handler.effects.continuationRecords.isEmpty)
    }

    func testNoRecordWhenContinuationIsNotShown() {
        learn("ありがとうございます", "ありがとうございます", times: 1)
        type("arigatou")
        var records = engine.keyDown(Self.key(KeyCode.f6), client: client, environment: Self.environment)
            .effects.continuationRecords
        for c in ["g", "o"] {
            records += engine.keyDown(Self.char(c), client: client, environment: Self.environment)
                .effects.continuationRecords
        }
        XCTAssertTrue(records.isEmpty)
    }

    /// 書き出す行に入る文字列は結末・版・時刻だけ。
    func testLogLineContainsNoTypedText() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("continuation-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let record = try XCTUnwrap(outcomes(Self.char("g"), Self.char("o")).first)
        let logger = ContinuationLogger(fileURL: url)
        logger.append(record: record, appVersion: "1.0+1")
        logger.flushForced()

        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 1)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any]
        )
        XCTAssertEqual(Set(object.keys), ["format", "ts", "ts_iso", "version", "outcome", "shown_count"])
        XCTAssertEqual(object["outcome"] as? String, "typed_match")
        XCTAssertEqual(object["shown_count"] as? Int, 2)
        XCTAssertTrue(lines[0].allSatisfy(\.isASCII))
    }
}
