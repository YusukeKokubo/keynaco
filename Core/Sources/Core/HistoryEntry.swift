import Foundation

/// 候補リストに載せる履歴 1 件。
///
/// 同じ output は exact（`input = 読み`）が cutoff を超えていればそちら、そうでなければ prefix
/// （`input LIKE '読み%'` の SUM）の 1 件だけになる（`collectLocalCandidateSources`）。
public struct HistoryEntry: Sendable, Equatable {
    public enum ScoreKind: Sendable, Equatable {
        case exact(Double)
        case prefix(Double)
    }

    public let output: String
    public let score: ScoreKind

    public init(output: String, score: ScoreKind) {
        self.output = output
        self.score = score
    }

    public var exactScore: Double? {
        if case .exact(let s) = score { return s }
        return nil
    }

    public var prefixScore: Double? {
        if case .prefix(let s) = score { return s }
        return nil
    }
}
