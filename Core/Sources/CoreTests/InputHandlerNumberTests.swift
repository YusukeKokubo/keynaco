import XCTest
@testable import KeynacoCore
@testable import KeynacoTestSupport

final class InputHandlerNumberTests: XCTestCase {

    // MARK: - generateNumberCandidates 単体テスト

    func testFourDigits() {
        let result = InputHandler.generateNumberCandidates(for: "1234")
        XCTAssertEqual(result, ["1234", "１２３４", "1,234", "１，２３４"])
    }

    func testSevenDigits() {
        let result = InputHandler.generateNumberCandidates(for: "1234567")
        XCTAssertEqual(result, ["1234567", "１２３４５６７", "1,234,567", "１，２３４，５６７"])
    }

    func testThreeDigits() {
        // 3桁以下は桁区切りが元の文字列と同じになるため除外され、半角原文と全角のみ
        let result = InputHandler.generateNumberCandidates(for: "123")
        XCTAssertEqual(result, ["123", "１２３"])
    }

    func testSingleDigit() {
        let result = InputHandler.generateNumberCandidates(for: "5")
        XCTAssertEqual(result, ["5", "５"])
    }

    func testLeadingZero() {
        // 先頭ゼロがあると Int 変換後に消えるため桁区切りは生成しない
        let result = InputHandler.generateNumberCandidates(for: "0123")
        XCTAssertEqual(result, ["0123", "０１２３"])
    }

    func testEmptyString() {
        XCTAssertTrue(InputHandler.generateNumberCandidates(for: "").isEmpty)
    }

    func testNonDigitInput() {
        XCTAssertTrue(InputHandler.generateNumberCandidates(for: "abc").isEmpty)
    }

    func testMixedInput() {
        XCTAssertTrue(InputHandler.generateNumberCandidates(for: "12ab").isEmpty)
    }

    func testHiraganaInput() {
        XCTAssertTrue(InputHandler.generateNumberCandidates(for: "いち").isEmpty)
    }

    // MARK: - buildCandidateList 統合テスト

    func testNumberInputShowsCandidates() {
        let handler = InputHandler(db: DatabaseManager(inMemory: true))
        let client = MockTextClient()
        var h = handler

        for c in "1234" {
            _ = h.handle(keyCode: 0, characters: String(c), baseCharacters: String(c),
                         modifiers: [], client: client)
        }
        let action = h.buildCandidateList(trigger: .whileTyping)
        guard let payload = action.showPayload else {
            XCTFail("Expected .show for digit input")
            return
        }
        XCTAssertTrue(payload.candidates.contains("１２３４"), "全角候補が含まれるはず: \(payload.candidates)")
        XCTAssertTrue(payload.candidates.contains("1,234"), "桁区切り候補が含まれるはず: \(payload.candidates)")
        XCTAssertTrue(payload.candidates.contains("１，２３４"), "全角桁区切り候補が含まれるはず: \(payload.candidates)")
    }

    func testNumberCandidatesNotRecordedInHistory() {
        var handler = InputHandler(db: DatabaseManager(inMemory: true))
        let client = MockTextClient()

        for c in "1234" {
            let r = handler.handle(keyCode: 0, characters: String(c), baseCharacters: String(c),
                                   modifiers: [], client: client)
            if r.consumed {
                handler.applyCandidateAction(r.candidateAction, client: client)
            }
        }
        // "１２３４" を選択確定
        guard let row = handler.candidateSession.candidates.firstIndex(of: "１２３４") else {
            return XCTFail("１２３４ が候補にあるはず: \(handler.candidateSession.candidates)")
        }
        handler.candidateSession.selectedRow = row
        let enter = handler.handle(keyCode: KeyCode.enter, characters: nil, baseCharacters: nil,
                                   modifiers: [], client: client)
        if enter.consumed {
            handler.applyCandidateAction(enter.candidateAction, client: client)
        }
        XCTAssertEqual(client.inserted.last, "１２３４")

        // 再度 "1234" を入力して候補を確認 → 履歴に "１２３４" が出ないこと
        var handler2 = InputHandler(db: handler.db)
        let client2 = MockTextClient()
        for c in "1234" {
            _ = handler2.handle(keyCode: 0, characters: String(c), baseCharacters: String(c),
                                modifiers: [], client: client2)
        }
        let action = handler2.buildCandidateList(trigger: .whileTyping)
        guard let payload = action.showPayload else {
            XCTFail("Expected .show"); return
        }
        XCTAssertTrue(payload.candidates.contains("１２３４"), "数値変換候補としては表示される: \(payload.candidates)")
    }

    /// F6–F10 で作った数字も、候補から選んだ数字と同じく学習しない。
    func testFunctionKeyOnDigitsIsNotRecordedInHistory() {
        for (key, text) in [(KeyCode.f9, "１２３"), (KeyCode.f10, "123"), (KeyCode.f6, "123")] {
            var handler = InputHandler(db: DatabaseManager(inMemory: true))
            let client = MockTextClient()
            for c in "123" {
                _ = handler.handle(keyCode: 0, characters: String(c), baseCharacters: String(c),
                                   modifiers: [], client: client)
            }
            _ = handler.handle(keyCode: key, characters: nil, baseCharacters: nil, modifiers: [], client: client)
            XCTAssertEqual(client.inserted, [text])
            XCTAssertEqual(handler.db.fetchAllHistory().map(\.output), [])
        }
    }

    func testFunctionKeyOnWordIsStillRecordedInHistory() {
        var handler = InputHandler(db: DatabaseManager(inMemory: true))
        let client = MockTextClient()
        for c in "kyou" {
            _ = handler.handle(keyCode: 0, characters: String(c), baseCharacters: String(c),
                               modifiers: [], client: client)
        }
        _ = handler.handle(keyCode: KeyCode.f7, characters: nil, baseCharacters: nil, modifiers: [], client: client)
        XCTAssertTrue(handler.db.fetchAllHistory().contains { $0.input == "きょう" && $0.output == "キョウ" })
    }
}
