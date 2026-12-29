import XCTest
@testable import KeynacoCore

final class CandidateRowSectionTests: XCTestCase {

    private func rows(_ sources: [ScoredCandidate.Source?]) -> [CandidateRow] {
        sources.map { CandidateRow(text: "", source: $0, trimsTrailingJoshi: false) }
    }

    /// source なしの行（括弧候補・fixture）は辞書扱い・削除不可・境界なし。
    func testNilSourceRowsFallBack() {
        let r = rows([nil, .historyExact])
        XCTAssertEqual(CandidateRowMetadata.section(row: 0, rows: r), .dictionary)
        XCTAssertFalse(CandidateRowMetadata.showsDeleteButton(row: 0, rows: r))
        XCTAssertFalse(CandidateRowMetadata.showsSectionDivider(row: 0, rows: r))
        XCTAssertEqual(CandidateRowMetadata.fixedEnd(rows: r), 0)
    }

    func testSectionFromSourceMetadata() {
        XCTAssertEqual(CandidateRowMetadata.section(for: .hiraganaBuiltin), .fixed)
        XCTAssertEqual(CandidateRowMetadata.section(for: .historyPrefix), .history)
        XCTAssertEqual(CandidateRowMetadata.section(for: .azooKey(rank: 0)), .dictionary)
    }

    func testFixedEndContiguousPrefix() {
        let sources: [ScoredCandidate.Source] = [
            .hiraganaBuiltin,
            .historyPrefix,
            .azooKey(rank: 0),
        ]
        XCTAssertEqual(CandidateRowMetadata.fixedEnd(rows: rows(sources)), 1)
    }

    func testHistoryDeleteUsesSourceNotContiguousIndex() {
        let sources: [ScoredCandidate.Source] = [
            .historyExact,
            .userDict(isExact: true),
            .historyPrefix,
        ]
        XCTAssertTrue(CandidateRowMetadata.showsDeleteButton(row: 0, rows: rows(sources)))
        XCTAssertFalse(CandidateRowMetadata.showsDeleteButton(row: 1, rows: rows(sources)))
        XCTAssertTrue(CandidateRowMetadata.showsDeleteButton(row: 2, rows: rows(sources)))
    }

    func testHistoryRunStartsOnlyAtFirstHistoryRow() {
        let r = rows([
            .hiraganaBuiltin,
            .historyExact,
            .historyPrefix,
            .azooKey(rank: 0),
            .historyPrefix,
            nil,
        ])
        XCTAssertEqual(
            r.indices.map { CandidateRowMetadata.startsHistoryRun(row: $0, rows: r) },
            [false, true, false, false, true, false]
        )
    }

    func testSectionDividerOnSourceTransition() {
        let sources: [ScoredCandidate.Source] = [
            .historyPrefix,
            .azooKey(rank: 0),
        ]
        XCTAssertTrue(CandidateRowMetadata.showsSectionDivider(row: 0, rows: rows(sources)))
        XCTAssertFalse(CandidateRowMetadata.showsSectionDivider(row: 1, rows: rows(sources)))
    }
}
