import Foundation

/// 確定直後に出した続き 1 回分の結末。
public enum ContinuationOutcome: String, Sendable, CaseIterable {
    /// 一番上の続きをそのまま Enter で確定した。
    case accepted
    /// Tab・↑↓ で選び直した続きを Enter で確定した。
    case acceptedOther = "accepted_other"
    /// Escape・Backspace で消した。
    case dismissed
    /// 続きの読みに合う文字を打った。
    case typedMatch = "typed_match"
    /// それ以外の文字や句読点を打った。
    case typedOther = "typed_other"
    /// 続きを消してキーをアプリやモード切替へ渡した（Shift+Enter・Space・Cmd 系・英数・←→ など）。
    case passedThrough = "passed_through"
    /// フォーカス移動・入力ソース切替で消えた。
    case focusLost = "focus_lost"
}

/// `continuation_log.jsonl` の 1 行。打った文字・読み・続きの表記は持たない。
public struct ContinuationRecord: Sendable, Equatable {
    public let ts: Int
    public let outcome: ContinuationOutcome
    /// 出していた続きの数。
    public let shownCount: Int

    public func asDictionary() -> [String: Any] {
        ["ts": ts, "outcome": outcome.rawValue, "shown_count": shownCount]
    }
}

/// 出した続きのうち、結末をまだ記録していないもの。
struct PendingContinuationOutcome: Sendable {
    /// 出していた続きの読み。`typedMatch` の判定にだけ使い、記録しない。
    let shownReadings: [String]
    /// 文字を打って続きを消したあと、最初のかなが決まるのを待っている。
    var awaitsFirstKana = false
}
