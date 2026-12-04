import XCTest
@testable import KeynacoCore

final class LeftContextResolverTests: XCTestCase {

    private func combine(
        sessionBuffer: String = "",
        imkBefore: String? = nil,
        cursorLocationAvailable: Bool = true
    ) -> String {
        LeftContextSource.combine(
            sessionBuffer: sessionBuffer,
            imkBefore: imkBefore,
            cursorLocationAvailable: cursorLocationAvailable
        )
    }

    func testBeforeOnlyWhenSessionEmpty() {
        XCTAssertEqual(combine(imkBefore: "前文"), "前文")
    }

    func testSessionOnlyWhenBeforeNil() {
        XCTAssertEqual(combine(sessionBuffer: "セッション"), "セッション")
    }

    func testSessionOnlyWhenBeforeEmpty() {
        XCTAssertEqual(combine(sessionBuffer: "セッション", imkBefore: ""), "セッション")
    }

    /// IMK の before はカーソル左の本文で、このセッションで確定した文字も含む。足すと同じ文が 2 回並ぶ
    /// （本番ログで「は使う機会がないのでは使う機会がないので」のように半数以上の fetch で起きていた）。
    func testBeforeAlreadyContainingSessionTextIsNotDoubled() {
        XCTAssertEqual(
            combine(sessionBuffer: "は使う機会がないので", imkBefore: "Caps Lockは使う機会がないので"),
            "Caps Lockは使う機会がないので"
        )
    }

    func testBeforeWinsOverSessionBuffer() {
        XCTAssertEqual(combine(sessionBuffer: "報告書", imkBefore: "今日は報告書"), "今日は報告書")
    }

    func testBeforeTruncatedToMaxBeforeLength() {
        let longBefore = String(repeating: "あ", count: 350)
        let result = combine(sessionBuffer: "セッション", imkBefore: longBefore)
        XCTAssertEqual(result, String(longBefore.suffix(LeftContextSource.maxBeforeLength)))
    }

    func testCursorUnavailableReturnsSessionOnly() {
        XCTAssertEqual(
            combine(sessionBuffer: "buf", imkBefore: "前文", cursorLocationAvailable: false),
            "buf"
        )
    }

    func testEmptyInputs() {
        XCTAssertEqual(combine(), "")
        XCTAssertEqual(combine(imkBefore: ""), "")
        XCTAssertEqual(combine(sessionBuffer: "", imkBefore: "x"), "x")
    }
}
