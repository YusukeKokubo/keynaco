import XCTest
@testable import keynaco
import KeynacoCore

final class AzooKeyFooterStatusTests: XCTestCase {

    private func session(candidates: [String] = [], bracketMode: Bool = false) -> CandidateSession {
        var s = CandidateSession()
        if bracketMode { s.beginBracketMode() }
        s.apply(.show(
            rows: candidates.map { CandidateRow(text: $0, source: nil, trimsTrailingJoshi: false) },
            fixedEnd: 0
        ))
        return s
    }

    func testHiddenWhenNotVisible() {
        let s = session(candidates: [])
        XCTAssertNil(AzooKeyFooterStatus.resolve(session: s, isAzooKeyPending: false))
    }

    func testHiddenInBracketMode() {
        let s = session(candidates: ["(", ")"], bracketMode: true)
        XCTAssertNil(AzooKeyFooterStatus.resolve(session: s, isAzooKeyPending: false))
    }

    func testHiddenWhenIdle() {
        let s = session(candidates: ["かんじ", "漢字"])
        XCTAssertNil(AzooKeyFooterStatus.resolve(session: s, isAzooKeyPending: false))
    }

    func testFetchingWhenPending() {
        let s = session(candidates: ["かんじ", "カンジ"])
        XCTAssertEqual(
            AzooKeyFooterStatus.resolve(session: s, isAzooKeyPending: true),
            .fetching
        )
    }

    func testIsAzooKeyPendingBeforeSchedulerStarts() {
        let s = session(candidates: ["かんじ", "カンジ"])
        XCTAssertTrue(
            AzooKeyFooterStatus.isAzooKeyPending(pendingReading: "かんじ", schedulerPending: false)
        )
        XCTAssertEqual(
            AzooKeyFooterStatus.resolve(
                session: s,
                isAzooKeyPending: AzooKeyFooterStatus.isAzooKeyPending(
                    pendingReading: "かんじ",
                    schedulerPending: false
                )
            ),
            .fetching
        )
    }

    func testIsAzooKeyPendingWithProvisionalCandidates() {
        let s = session(candidates: ["かん", "漢"])
        XCTAssertTrue(
            AzooKeyFooterStatus.isAzooKeyPending(pendingReading: "かんじ", schedulerPending: false)
        )
        XCTAssertEqual(
            AzooKeyFooterStatus.resolve(session: s, isAzooKeyPending: true),
            .fetching
        )
    }

    func testIsAzooKeyPendingFalseWhenIdle() {
        XCTAssertFalse(
            AzooKeyFooterStatus.isAzooKeyPending(pendingReading: nil, schedulerPending: false)
        )
    }

    func testIsAzooKeyPendingWhenSchedulerHasWork() {
        XCTAssertTrue(
            AzooKeyFooterStatus.isAzooKeyPending(pendingReading: nil, schedulerPending: true)
        )
    }

    func testRawValue() {
        XCTAssertEqual(AzooKeyFooterStatus.fetching.rawValue, "fetching")
    }
}
