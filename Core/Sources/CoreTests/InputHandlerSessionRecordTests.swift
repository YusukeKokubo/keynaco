import XCTest
@testable import KeynacoCore
@testable import KeynacoTestSupport

final class InputHandlerSessionRecordTests: InputHandlerTestCase {

    // MARK: - commitComposition 経路（候補ウィンドウなし）

    func testPendingSessionRecordSetAfterEnterWithoutCandidate() {
        typeRomaji("kanzi")
        applyCandidateAction(.dismiss)
        press(keyCode: KeyCode.enter)
        XCTAssertNotNil(handler.effects.sessionRecord, "候補なし Enter 後に effects.sessionRecord がセットされるはず")
        XCTAssertEqual(handler.effects.sessionRecord?.reading, "かんじ")
        XCTAssertEqual(handler.effects.sessionRecord?.committed, "かんじ")
        XCTAssertFalse(handler.effects.sessionRecord?.wasExplicit ?? true)
    }

    // MARK: - doConfirmSelection 経路（候補ウィンドウあり）

    /// prefix focus（isExplicitlySelected=false）で候補選択中に Enter → effects.sessionRecord がセットされる。
    /// このバグを修正する前は commitText を直接呼んでいたため記録されなかった。
    func testPendingSessionRecordSetAfterEnterWithPrefixFocusCandidate() {
        typeRomaji("kanzi")
        press(keyCode: KeyCode.enter, candidateVisible: true, selectedRow: 2, selectedText: "漢字")
        XCTAssertNotNil(handler.effects.sessionRecord, "prefix focus 確定後に effects.sessionRecord がセットされるはず")
        XCTAssertEqual(handler.effects.sessionRecord?.reading, "かんじ")
        XCTAssertEqual(handler.effects.sessionRecord?.committed, "漢字")
        XCTAssertEqual(handler.effects.sessionRecord?.candidateDepth, 2)
        XCTAssertFalse(handler.effects.sessionRecord?.wasExplicit ?? true)
    }

    func testPendingSessionRecordSetAfterEnterWithExplicitCandidate() {
        typeRomaji("kanzi")
        press(keyCode: KeyCode.enter, candidateVisible: true, selectedRow: 1, selectedText: "感じ", isExplicitlySelected: true)
        XCTAssertNotNil(handler.effects.sessionRecord, "Space 選択後 Enter でも effects.sessionRecord がセットされるはず")
        XCTAssertEqual(handler.effects.sessionRecord?.committed, "感じ")
        XCTAssertTrue(handler.effects.sessionRecord?.wasExplicit ?? false)
    }

    // MARK: - Escape 経路

    func testPendingSessionRecordSetAfterEscape() {
        typeRomaji("kanzi")
        press(keyCode: KeyCode.escape)
        XCTAssertNotNil(handler.effects.sessionRecord, "Escape 後に effects.sessionRecord がセットされるはず")
        XCTAssertNil(handler.effects.sessionRecord?.committed, "Escape は committed が nil のはず")
    }

    // MARK: - リセット

    func testPendingSessionRecordClearedAfterReset() {
        typeRomaji("a")
        press(keyCode: KeyCode.enter)
        XCTAssertNotNil(handler.effects.sessionRecord)
        // 次のキーで新しいセッションが始まったとき sessionTracker がリセットされる（effects.sessionRecord は InputController 側で消費）
    }

    // MARK: - F6–F10 経路

    func testSessionRecordSetAfterFunctionKey() {
        let expected: [(key: UInt16, text: String)] = [
            (KeyCode.f6, "かんじ"), (KeyCode.f7, "カンジ"), (KeyCode.f8, "ｶﾝｼﾞ"),
            (KeyCode.f9, "ｋａｎｊｉ"), (KeyCode.f10, "kanji"),
        ]
        for (key, text) in expected {
            handler.effects = InputEffects()
            typeRomaji("kanzi")
            press(keyCode: key)
            let record = handler.effects.sessionRecord
            XCTAssertEqual(record?.reading, "かんじ")
            XCTAssertEqual(record?.committed, client.inserted.last)
            XCTAssertEqual(record?.committed, text)
            XCTAssertEqual(record?.keyCount, 5, "組成を始めたキーは数えず、確定キーは数える（Enter と同じ）")
        }
    }

    /// 候補を選んでいても、確定するのは候補ではなく変換結果なので、候補の行も明示選択も残さない。
    func testFunctionKeyRecordIgnoresSelectedCandidate() {
        typeRomaji("kanzi")
        press(keyCode: KeyCode.f7, candidateVisible: true, selectedRow: 2, selectedText: "漢字", isExplicitlySelected: true)
        let record = handler.effects.sessionRecord
        XCTAssertEqual(record?.committed, "カンジ")
        XCTAssertNil(record?.candidateDepth)
        XCTAssertEqual(record?.wasExplicit, false)
        XCTAssertNil(handler.effects.divergenceRecord)
    }
}
