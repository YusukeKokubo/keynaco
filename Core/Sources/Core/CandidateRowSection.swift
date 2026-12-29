import Foundation

/// 候補パネルの 1 行。テキスト・由来・助詞トリム可否を常に一緒に持ち回る。
public struct CandidateRow: Sendable, Equatable {
    public let text: String
    /// scoring 上の由来。`nil` は由来なしの行（括弧候補・テスト fixture）で、
    /// セクションは辞書扱い、Shift+Delete 不可、divergence 記録は `dict` として扱う。
    public let source: ScoredCandidate.Source?
    /// PLAN260710a: 確定時に末尾の助詞をトリムするか。
    public let trimsTrailingJoshi: Bool

    public init(text: String, source: ScoredCandidate.Source?, trimsTrailingJoshi: Bool) {
        self.text = text
        self.source = source
        self.trimsTrailingJoshi = trimsTrailingJoshi
    }
}

/// 候補リスト内の行が属するセクション（描画・Debug JSON 共通）。
public enum CandidateRowSection: String, Equatable, Sendable {
    case fixed
    case history
    case dictionary
}

/// 候補行のセクション判定と UI メタデータ。`ScoredCandidate.Source` が正本。
public enum CandidateRowMetadata {

    public static func section(for source: ScoredCandidate.Source) -> CandidateRowSection {
        if CandidateScoreBuilder.isHiraganaPreferredSource(source) { return .fixed }
        if CandidateScoreBuilder.isHistorySource(source) { return .history }
        return .dictionary
    }

    /// `source == nil`（括弧候補・テスト fixture など scoring 由来なし）は辞書扱い・削除不可・境界なし。
    public static func section(row: Int, rows: [CandidateRow]) -> CandidateRowSection {
        guard rows.indices.contains(row), let source = rows[row].source else { return .dictionary }
        return section(for: source)
    }

    public static func isHistoryDeletable(source: ScoredCandidate.Source) -> Bool {
        CandidateScoreBuilder.isHistorySource(source)
    }

    public static func isHistoryRow(row: Int, rows: [CandidateRow]) -> Bool {
        guard rows.indices.contains(row), let source = rows[row].source else { return false }
        return isHistoryDeletable(source: source)
    }

    /// 履歴の行が続くまとまりの先頭か。スコア順に並ぶため、まとまりは複数できることがある。
    public static func startsHistoryRun(row: Int, rows: [CandidateRow]) -> Bool {
        isHistoryRow(row: row, rows: rows) && !isHistoryRow(row: row - 1, rows: rows)
    }

    public static func showsDeleteButton(row: Int, rows: [CandidateRow]) -> Bool {
        isHistoryRow(row: row, rows: rows)
    }

    public static func showsSectionDivider(row: Int, rows: [CandidateRow]) -> Bool {
        guard rows.indices.contains(row), row + 1 < rows.count,
              let source = rows[row].source, let next = rows[row + 1].source else { return false }
        return section(for: source) != section(for: next)
    }

    /// 先頭から連続する hiragana preferred 行数（Zenzai 診断用）。
    public static func fixedEnd(rows: [CandidateRow]) -> Int {
        var fixedEnd = 0
        while fixedEnd < rows.count,
              let source = rows[fixedEnd].source,
              CandidateScoreBuilder.isHiraganaPreferredSource(source) {
            fixedEnd += 1
        }
        return fixedEnd
    }

    /// デバッグ診断用 source ラベル（`historyExact` 等）。
    public static func diagnosticSourceLabel(for source: ScoredCandidate.Source) -> String {
        switch source {
        case .historyExact: return "historyExact"
        case .historyPrefix: return "historyPrefix"
        case .userDict(let exact): return exact ? "userDictExact" : "userDictPrefix"
        case .azooKey(let rank): return "azooKey(\(rank))"
        case .hiraganaPreferred: return "hiraganaPreferred"
        case .hiraganaBuiltin: return "hiraganaBuiltin"
        case .number: return "number"
        case .dateTime: return "dateTime"
        case .continuation(let exact): return exact ? "continuationExact" : "continuationPrefix"
        }
    }

    /// `"historyPrefix:情報共有(93.00)"` 形式のスコア付き source 要約。
    public static func scoredCandidateDiagnosticLabel(_ candidate: ScoredCandidate) -> String {
        let source = diagnosticSourceLabel(for: candidate.source)
        return "\(source):\(candidate.text)(\(String(format: "%.2f", candidate.score)))"
    }

    /// `CandidateDivergenceRecord.confirmedSource` 用（`dict` / `fixed` / `history`）。
    public static func divergenceConfirmedSource(for source: ScoredCandidate.Source) -> String {
        switch section(for: source) {
        case .fixed: return "fixed"
        case .history: return "history"
        case .dictionary: return "dict"
        }
    }
}
