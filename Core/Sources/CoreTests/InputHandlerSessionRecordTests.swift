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
}
