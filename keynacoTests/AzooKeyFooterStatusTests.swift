import XCTest
@testable import keynaco
import KeynacoCore

final class AzooKeyFetchingTests: XCTestCase {

    private func session(candidates: [String] = [], bracketMode: Bool = false) -> CandidateSession {
        var s = CandidateSession()
        if bracketMode { s.beginBracketMode() }
        s.apply(.show(
            rows: candidates.map { CandidateRow(text: $0, source: nil, trimsTrailingJoshi: false) },
            fixedEnd: 0
        ))
        return s
    }

    private func fetching(_ s: CandidateSession, reading: String? = nil, scheduler: Bool = false) -> Bool {
        CandidatePanelModel.isAzooKeyFetching(session: s, pendingReading: reading, schedulerPending: scheduler)
    }

    func testHiddenWhenNotVisible() {
        XCTAssertFalse(fetching(session(candidates: [])))
    }

    func testHiddenInBracketMode() {
        XCTAssertFalse(fetching(session(candidates: ["(", ")"], bracketMode: true), scheduler: true))
    }

    func testHiddenWhenIdle() {
        XCTAssertFalse(fetching(session(candidates: ["かんじ", "漢字"])))
    }

    func testFetchingBeforeSchedulerStarts() {
        XCTAssertTrue(fetching(session(candidates: ["かんじ", "カンジ"]), reading: "かんじ"))
    }

    func testFetchingWithProvisionalCandidates() {
        XCTAssertTrue(fetching(session(candidates: ["かん", "漢"]), reading: "かんじ"))
    }

    func testFetchingWhenSchedulerHasWork() {
        XCTAssertTrue(fetching(session(candidates: ["かんじ", "カンジ"]), scheduler: true))
    }
}
