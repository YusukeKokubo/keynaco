import Foundation

/// `CandidateScoreBuilder` の結果を`CandidateRow` 列に展開する。
enum CandidateScoredLayout {

    struct Input: Sendable {
        let scored: [ScoredCandidate]
    }

    struct Result: Sendable {
        let rows: [CandidateRow]
        /// 先頭から連続する hiragana preferred 行数（Zenzai 診断用）。
        let fixedEnd: Int

        var candidates: [String] { rows.map(\.text) }
    }

    /// スコア降順リストをそのまま flatten。
    /// テキスト一意性は `CandidateScoreBuilder.build` が保証する（PLAN260718 で二重 dedup を廃止）。
    static func assemble(_ input: Input) -> Result {
        let rows = input.scored.map {
            CandidateRow(text: $0.text, source: $0.source, trimsTrailingJoshi: $0.shouldTrimTrailingJoshi)
        }
        return Result(rows: rows, fixedEnd: CandidateRowMetadata.fixedEnd(rows: rows))
    }
}
