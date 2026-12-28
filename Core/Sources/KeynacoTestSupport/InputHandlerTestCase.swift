import XCTest
@testable import KeynacoCore

// MARK: - モッククライアント

final class MockTextClient: TextInputClient {
    private(set) var inserted: [String] = []
    private(set) var markedText: String = ""
    private(set) var setMarkedTextCallCount = 0
    var mockedSelectedRange: NSRange = .init(location: 0, length: 0)
    private(set) var lastReplacementRange: NSRange? = nil
    private(set) var lastMarkedSelectionRange: NSRange? = nil

    func insertText(_ text: String) { inserted.append(text); markedText = "" }
    func setMarkedText(_ text: String, selectionRange: NSRange) {
        setMarkedTextCallCount += 1
        markedText = text
        lastMarkedSelectionRange = selectionRange
    }
    func selectedRange() -> NSRange { mockedSelectedRange }
    func setMarkedText(_ text: String, selectionRange: NSRange, replacementRange: NSRange) {
        lastReplacementRange = replacementRange
        mockedSelectedRange = NSRange(location: text.count, length: 0)
        setMarkedText(text, selectionRange: selectionRange)
    }
    func cursorRect() -> NSRect { .zero }
}

/// 本文と marked text を持つクライアント。カーソルは本文の末尾に置く。
/// Chromium と同じく、1 回の keyDown で最後に呼ばれた `setMarkedText` の置き換え範囲だけを `endKeyDown` で使う。
final class DocumentTextClient: TextInputClient {
    private(set) var document: String
    private(set) var markedText = ""
    /// `false` なら、本文もカーソル位置も返さないアプリになる。
    var exposesDocument = true
    private var replacementRange: NSRange?

    init(_ document: String = "") { self.document = document }

    func insertText(_ text: String) { document += text; markedText = "" }
    func setMarkedText(_ text: String, selectionRange: NSRange) {
        markedText = text
        replacementRange = nil
    }
    func setMarkedText(_ text: String, selectionRange: NSRange, replacementRange: NSRange) {
        markedText = text
        self.replacementRange = replacementRange
    }
    func endKeyDown() {
        if let range = replacementRange { document.removeSubrange(Range(range, in: document)!) }
        replacementRange = nil
    }
    func selectedRange() -> NSRange {
        NSRange(location: exposesDocument ? (document + markedText).utf16.count : NSNotFound, length: 0)
    }
    func text(in range: NSRange) -> String? {
        exposesDocument ? Range(range, in: document).map { String(document[$0]) } : nil
    }
    func cursorRect() -> NSRect { .zero }
}

// MARK: - 共有基底クラス

class InputHandlerTestCase: XCTestCase {

    var handler: InputHandler!
    var client: MockTextClient!

    override func setUp() {
        super.setUp()
        let db = DatabaseManager(inMemory: true)
        db.seedHiraganaPreferredWords()
        handler = InputHandler(db: db)
        client = MockTextClient()
    }

    // MARK: - ユーティリティ

    @discardableResult
    func type(
        chars: String,
        base: String? = nil,
        modifiers: NSEvent.ModifierFlags = [],
        candidateVisible: Bool = false,
        selectedRow: Int? = nil,
        selectedText: String? = nil
    ) -> (consumed: Bool, candidateAction: CandidateAction) {
        if candidateVisible { arrangePanel(selectedRow: selectedRow, selectedText: selectedText, explicit: nil) }
        let result = handler.handle(keyCode: 0, characters: chars, baseCharacters: base ?? chars,
                                    modifiers: modifiers, client: client)
        if result.consumed { applyCandidateAction(result.candidateAction) } // 本番は未消費でも apply するが、ここでは不変なら省略可
        return result
    }

    @discardableResult
    func press(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        candidateVisible: Bool = false,
        selectedRow: Int? = nil,
        selectedText: String? = nil,
        isExplicitlySelected: Bool? = nil
    ) -> (consumed: Bool, candidateAction: CandidateAction) {
        if candidateVisible {
            arrangePanel(selectedRow: selectedRow, selectedText: selectedText, explicit: isExplicitlySelected)
        }
        let result = handler.handle(keyCode: keyCode, characters: nil, baseCharacters: nil,
                                    modifiers: modifiers, client: client)
        if result.consumed { applyCandidateAction(result.candidateAction) }
        return result
    }

    /// 候補パネルが出とる状態に `candidateSession` を整える。指定した項目だけ上書きし、
    /// 既に出とる候補列・選択行・明示選択はそのまま残す（足りん行だけ埋める）。
    func arrangePanel(
        selectedRow: Int?,
        selectedText: String?,
        explicit: Bool?,
        rows newRows: [CandidateRow] = []
    ) {
        var session = handler.candidateSession
        let row = selectedRow ?? (session.isVisible ? session.selectedRow : 0)
        var rows = session.isVisible ? session.candidates : []
        while rows.count <= max(row, newRows.count - 1) { rows.append("候補\(rows.count)") }
        if let selectedText { rows[row] = selectedText }
        if !(session.isVisible && session.candidates == rows) {
            let wasExplicit = session.isVisible && session.isExplicitlySelected
            session.apply(.show(texts: rows))
            session.isExplicitlySelected = wasExplicit
        }
        if !newRows.isEmpty {
            // 指定行の source を差し替える。それ以降は source なし（従来の「配列が短い」と同じ扱い）。
            let keepExplicit = session.isExplicitlySelected
            session.apply(.show(
                rows: session.rows.enumerated().map { idx, old in
                    CandidateRow(
                        text: old.text,
                        source: newRows.indices.contains(idx) ? newRows[idx].source : nil,
                        trimsTrailingJoshi: old.trimsTrailingJoshi
                    )
                },
                fixedEnd: session.fixedEnd,
                azooKeyApiOrder: session.azooKeyApiOrder
            ))
            session.isExplicitlySelected = keepExplicit
        }
        session.selectedRow = row
        if let explicit { session.isExplicitlySelected = explicit }
        handler.candidateSession = session
    }

    /// `ctx` の見た目（表示中・選択行・選択テキスト・明示選択）に `candidateSession` を合わせる。非表示なら触らない。
    func arrange(_ ctx: CandidateContext) {
        guard ctx.isVisible else { return }
        arrangePanel(
            selectedRow: ctx.selectedRow,
            selectedText: ctx.selectedText,
            explicit: ctx.isExplicitlySelected,
            rows: ctx.rows
        )
    }

    func typeRomaji(_ s: String) {
        for c in s { type(chars: String(c), base: String(c)) }
    }

    /// `handler.handle` の直後に `applyCandidateAction` する。`type` / `press` 以外から `handle` を呼ぶテスト用。
    @discardableResult
    func handleAndApply(
        keyCode: UInt16,
        characters: String? = nil,
        baseCharacters: String? = nil,
        modifiers: NSEvent.ModifierFlags = [],
        candidate: CandidateContext? = nil
    ) -> (consumed: Bool, candidateAction: CandidateAction) {
        if let candidate { arrange(candidate) }
        let result = handler.handle(
            keyCode: keyCode, characters: characters, baseCharacters: baseCharacters,
            modifiers: modifiers, client: client
        )
        if result.consumed { applyCandidateAction(result.candidateAction) }
        return result
    }

    /// `InputController.applyCandidateEffects` の session + marked 部分（ウィンドウなし）。
    @discardableResult
    func applyCandidateAction(_ action: CandidateAction) -> CandidateAction {
        handler.applyCandidateAction(action, client: client)
        return action
    }

    /// 既定の `setUp` 後に AzooKey スタブ等へ差し替える。
    func setUpWithConverter(_ converter: any AzooKeyConverting) {
        let db = DatabaseManager(inMemory: true)
        db.seedHiraganaPreferredWords()
        handler = InputHandler(db: db, azooKeyConverter: converter)
        client = MockTextClient()
    }

    /// ローマ字入力のあと1キー（既定 Space）を送る。
    @discardableResult
    func typeAndPress(_ romaji: String, keyCode: UInt16 = KeyCode.space) -> (Bool, CandidateAction) {
        typeRomaji(romaji)
        return press(keyCode: keyCode)
    }

    /// ローマ字入力後、候補表示中に `selectedText` を付けて Enter で確定。
    @discardableResult
    func confirmWithSelection(_ romaji: String, selectedText: String) -> (Bool, CandidateAction) {
        typeRomaji(romaji)
        return press(keyCode: KeyCode.enter, candidateVisible: true, selectedText: selectedText)
    }

    // MARK: - アサーションヘルパー

    /// action が .show なら候補リストを返す。そうでなければテストを失敗させて nil を返す。
    @discardableResult
    func candidates(
        in action: CandidateAction, _ msg: String = "",
        file: StaticString = #file, line: UInt = #line
    ) -> [String]? {
        guard let payload = action.showPayload else {
            XCTFail("Expected .show but got \(action). \(msg)", file: file, line: line)
            return nil
        }
        return payload.candidates
    }

    func assertDismiss(
        _ action: CandidateAction, _ msg: String = "",
        file: StaticString = #file, line: UInt = #line
    ) {
        if case .dismiss = action { return }
        XCTFail("Expected .dismiss but got \(action). \(msg)", file: file, line: line)
    }

    func assertMarkedText(
        _ expected: String, _ msg: String = "",
        file: StaticString = #file, line: UInt = #line
    ) {
        XCTAssertEqual(client.markedText, expected, msg, file: file, line: line)
    }

    /// 直近の `insertText` 1件を検証する。
    func assertInserted(
        _ expected: String, _ msg: String = "",
        file: StaticString = #file, line: UInt = #line
    ) {
        XCTAssertEqual(client.inserted.last, expected, msg, file: file, line: line)
    }

    func assertCandidatesContain(
        _ action: CandidateAction, _ expected: String...,
        file: StaticString = #file, line: UInt = #line
    ) {
        guard let list = candidates(in: action, file: file, line: line) else { return }
        for e in expected {
            XCTAssertTrue(list.contains(e), "候補に \(e) を含むはず。\(list)", file: file, line: line)
        }
    }

    /// `buildCandidateList` と `withoutAzooKey` → `rebuildCandidateList` の結果が一致すること。
    func assertInjectPathMatchesSync(
        stub: any AzooKeyConverting,
        trigger: CandidateListTrigger = .explicit,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let sync = handler.buildCandidateList(trigger: trigger)
        let inject = injectPathAction(stub: stub, trigger: trigger, file: file, line: line)
        assertCandidateActionEqual(sync, inject, file: file, line: line)
    }

    func assertCandidateActionEqual(
        _ lhs: CandidateAction,
        _ rhs: CandidateAction,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch (lhs, rhs) {
        case (.dismiss, .dismiss), (.none, .none):
            return
        case let (.show(l), .show(r)):
            XCTAssertEqual(l.rows.map(\.text), r.rows.map(\.text), "candidates", file: file, line: line)
            XCTAssertEqual(l.fixedEnd, r.fixedEnd, "fixedEnd", file: file, line: line)
            XCTAssertEqual(l.azooKeyApiOrder, r.azooKeyApiOrder, "azooKeyApiOrder", file: file, line: line)
            XCTAssertEqual(
                l.initialIsExplicitlySelected,
                r.initialIsExplicitlySelected,
                "initialIsExplicitlySelected",
                file: file,
                line: line
            )
            XCTAssertEqual(l.rows.map(\.source), r.rows.map(\.source), "sources", file: file, line: line)
        default:
            XCTFail("Expected matching actions but got \(lhs) vs \(rhs)", file: file, line: line)
        }
    }

    private func injectPathAction(
        stub: any AzooKeyConverting,
        trigger: CandidateListTrigger,
        file: StaticString,
        line: UInt
    ) -> CandidateAction {
        let (_, pending) = handler.buildCandidateListWithoutAzooKey(trigger: trigger)
        guard let reading = pending else {
            return handler.buildCandidateListWithoutAzooKey(trigger: trigger).action
        }
        let azooKey = stub.requestCandidates(
            hiragana: reading,
            leftSideContext: handler.leftContext.azooKeyValue,
            richCandidates: trigger == .explicit
        )
        return handler.rebuildCandidateList(
            reading: reading,
            azooKeyCandidates: azooKey,
            trigger: trigger
        )
    }
}

extension CandidateAction {
    /// テスト fixture 用。source なし・助詞トリムなしの行で `.show` を組み立てる。
    public static func show(
        texts: [String],
        fixedEnd: Int = 0,
        azooKeyApiOrder: [String] = [],
        initialIsExplicitlySelected: Bool = false
    ) -> CandidateAction {
        .show(
            rows: texts.map { CandidateRow(text: $0, source: nil, trimsTrailingJoshi: false) },
            fixedEnd: fixedEnd,
            azooKeyApiOrder: azooKeyApiOrder,
            initialIsExplicitlySelected: initialIsExplicitlySelected
        )
    }
}
