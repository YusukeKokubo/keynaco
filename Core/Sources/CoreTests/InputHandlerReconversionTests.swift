import XCTest
@testable import KeynacoCore
@testable import KeynacoTestSupport

/// 確定した語の再変換（Control+Shift+R）。本番と同じ `InputEngine` を通す。
@MainActor
final class InputHandlerReconversionTests: XCTestCase {
    private var engine: InputEngine!
    private var client: DocumentTextClient!
    private var db: DatabaseManager!
    private var converter: HomophoneStub!

    override func setUp() async throws {
        db = DatabaseManager(inMemory: true)
        converter = HomophoneStub()
        engine = InputEngine(handler: InputHandler(db: db, azooKeyConverter: converter))
        engine.activate()
        engine.handler.ignoreNextModeSwitch = false
        client = DocumentTextClient()
    }

    // MARK: 開始

    func testReconvertsWordLeftOfCursorAndSelectsNextCandidate() {
        commitWord("kikai", expecting: "機械")
        XCTAssertTrue(reconvert().consumed)
        XCTAssertEqual(client.document, "")
        XCTAssertEqual(client.markedText, "機会")
        XCTAssertTrue(engine.handler.candidateSession.isExplicitlySelected)
    }

    func testReconvertsEarlierWordWhenCursorReturnsToIt() {
        commitWord("kikai", expecting: "機械")
        commitWord("kanji", expecting: "漢字")
        client = DocumentTextClient("前の機械")
        XCTAssertTrue(reconvert().consumed)
        XCTAssertEqual(client.document, "前の")
        XCTAssertEqual(client.markedText, "機会")
    }

    func testOriginalWordIsNotLeftInLeftContext() {
        commitWord("kanji", expecting: "漢字")
        commitWord("kikai", expecting: "機械")
        _ = reconvert()
        XCTAssertEqual(converter.lastLeftContext, "漢字")
        XCTAssertEqual(engine.handler.sessionTextBuffer, "漢字")
    }

    func testReconversionWorksAcrossFocusChange() {
        commitWord("kikai", expecting: "機械")
        engine.activate()
        XCTAssertTrue(reconvert().consumed)
    }

    func testOnlyLastTwentyWordsAreTargets() {
        commitWord("kikai", expecting: "機械")
        for _ in 0..<InputHandler.maxRecentCommits { commitWord("kanji", expecting: "漢字") }
        client = DocumentTextClient("機械")
        XCTAssertFalse(reconvert().consumed)
    }

    // MARK: 効かないとき

    func testPassesKeyThroughWhenNoRecentWordIsLeftOfCursor() {
        commitWord("kikai", expecting: "機械")
        client = DocumentTextClient("別の文")
        let result = reconvert()
        XCTAssertFalse(result.consumed)
        XCTAssertEqual(client.document, "別の文")
        XCTAssertEqual(client.markedText, "")
        XCTAssertEqual(outcomes(result), [.noTarget])
    }

    func testPassesKeyThroughWhenAppHidesDocument() {
        commitWord("kikai", expecting: "機械")
        client.exposesDocument = false
        let result = reconvert()
        XCTAssertFalse(result.consumed)
        XCTAssertEqual(client.document, "機械")
        XCTAssertEqual(outcomes(result), [.unsupported])
    }

    func testPassesKeyThroughInAsciiMode() {
        commitWord("kikai", expecting: "機械")
        engine.handler.isAsciiMode = true
        XCTAssertFalse(reconvert().consumed)
        XCTAssertEqual(client.document, "機械")
    }

    // MARK: 終わり方

    func testCommittingAnotherWordMovesLearningToIt() {
        commitWord("kikai", expecting: "機械")
        commitWord("kikai", expecting: "機械")
        XCTAssertEqual(count("機械"), 2)
        _ = reconvert()
        let result = press(KeyCode.enter)
        XCTAssertEqual(client.document, "機械機会")
        XCTAssertEqual(count("機械"), 1)
        XCTAssertEqual(count("機会"), 1)
        XCTAssertEqual(outcomes(result), [.replaced])
        XCTAssertNil(result.effects.sessionRecord)
    }

    func testEscapeRestoresWordWithoutLearning() {
        commitWord("kikai", expecting: "機械")
        _ = reconvert()
        let result = press(KeyCode.escape)
        XCTAssertEqual(client.document, "機械")
        XCTAssertEqual(client.markedText, "")
        XCTAssertFalse(engine.handler.candidateSession.isVisible)
        XCTAssertEqual(count("機械"), 1)
        XCTAssertEqual(outcomes(result), [.cancelled])
        XCTAssertTrue(reconvert().consumed, "戻した語はもう一度再変換できる")
    }

    func testCommittingOriginalWordDoesNotLearn() {
        commitWord("kikai", expecting: "機械")
        _ = reconvert()
        _ = press(KeyCode.upArrow)
        XCTAssertEqual(client.markedText, "機械")
        let result = press(KeyCode.enter)
        XCTAssertEqual(client.document, "機械")
        XCTAssertEqual(count("機械"), 1)
        XCTAssertEqual(outcomes(result), [.unchanged])
    }

    func testDeletingWholeReadingEndsReconversion() {
        commitWord("kikai", expecting: "機械")
        _ = reconvert()
        var last: [ReconversionOutcome] = []
        for _ in 0..<3 { last = outcomes(press(KeyCode.backspace)) }
        XCTAssertEqual(last, [.deleted])
        XCTAssertEqual(client.document, "")
        XCTAssertEqual(count("機械"), 1)
        commitWord("kikai", expecting: "機械")
        XCTAssertEqual(count("機械"), 2, "次の確定は再変換ではない")
    }

    func testFocusLossCommitsShownCandidate() throws {
        commitWord("kikai", expecting: "機械")
        _ = reconvert()
        let effects = try XCTUnwrap(engine.commitForDeactivation(client: client))
        XCTAssertEqual(client.document, "機会")
        XCTAssertEqual(effects.reconversionRecords.map(\.outcome), [.replaced])
    }

    func testRepeatedKeyDuringReconversionIsSwallowed() {
        commitWord("kikai", expecting: "機械")
        _ = reconvert()
        XCTAssertTrue(reconvert().consumed)
        XCTAssertEqual(client.markedText, "機会")
    }

    func testLogLineContainsNoTypedText() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reconversion-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let logger = ReconversionLogger(fileURL: url)
        logger.append(record: ReconversionRecord(ts: 1, outcome: .replaced), appVersion: "1.0+1")
        logger.flushForced()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["ts", "ts_iso", "version", "outcome"])
    }

    // MARK: ヘルパー

    private func keyDown(_ code: UInt16, _ chars: String?, base: String? = nil, _ modifiers: NSEvent.ModifierFlags = []) -> InputEngine.KeyDownResult {
        defer { client.endKeyDown() }
        return engine.keyDown(
            .init(keyCode: code, characters: chars, baseCharacters: base ?? chars, modifiers: modifiers),
            client: client,
            environment: .init(
                resolveLeftContext: { buffer, _ in LeftContext(sessionBuffer: buffer, imkBefore: nil, combined: buffer) },
                surroundingSnapshot: { nil },
                renderCandidates: { _, _ in }
            )
        )
    }

    private func press(_ code: UInt16) -> InputEngine.KeyDownResult { keyDown(code, nil) }
    private func reconvert() -> InputEngine.KeyDownResult { keyDown(15, "\u{12}", base: "R", [.control, .shift]) }
    private func outcomes(_ result: InputEngine.KeyDownResult) -> [ReconversionOutcome] {
        result.effects.reconversionRecords.map(\.outcome)
    }

    private func commitWord(_ romaji: String, expecting word: String, line: UInt = #line) {
        for c in romaji { _ = keyDown(0, String(c)) }
        _ = press(KeyCode.space)
        while engine.handler.candidateSession.selectedText != word { _ = press(KeyCode.downArrow) }
        _ = press(KeyCode.enter)
        XCTAssertTrue(client.document.hasSuffix(word), line: line)
    }

    private func count(_ output: String) -> Int {
        db.fetchAllHistory().filter { $0.output == output }.map(\.count).reduce(0, +)
    }
}

private final class HomophoneStub: BaseAzooKeyStub, @unchecked Sendable {
    private(set) var lastLeftContext: String?

    override func requestCandidates(hiragana: String, leftSideContext: String?, richCandidates: Bool) -> [AzooKeyCandidate] {
        lastLeftContext = leftSideContext
        let words = ["きかい": ["機械", "機会"], "かんじ": ["漢字", "感じ"]]
        return (words[hiragana] ?? [hiragana]).map { AzooKeyCandidate.text($0) }
    }
}
