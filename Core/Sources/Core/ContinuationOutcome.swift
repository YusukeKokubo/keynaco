import Foundation

/// 確定直後に出した続き 1 回分の結末。
public enum ContinuationOutcome: String, Sendable, CaseIterable {
    /// Tab・↓ で一番上の続きを選んで確定した。
    case accepted
    /// 2 番目以降の続きを選んで確定した。
    case acceptedOther = "accepted_other"
    /// 選んだあと、Escape・Backspace で消した。
    case dismissed
    /// 選ばずに、続きの読みに合う文字を打った。
    case typedMatch = "typed_match"
    /// 選ばずに、それ以外の文字や句読点を打った。
    case typedOther = "typed_other"
    /// 選ばずに Enter（Shift+Enter を含む）を押した。
    case ignoredEnter = "ignored_enter"
    /// 選ばずに、ほかのキー（Space・Backspace・Cmd 系・英数・↑←→ など）を押した。
    case passedThrough = "passed_through"
    /// 選ばないまま、フォーカス移動・入力ソース切替で消えた。
    case focusLost = "focus_lost"
}

/// `continuation_log.jsonl` の 1 行。打った文字・読み・続きの表記は持たない。
public struct ContinuationRecord: Sendable, Equatable {
    /// 1（項目なし）は、確定した瞬間に先頭を選択済みで出していた版。結末の意味が違うので混ぜて数えない。
    static let format = 2

    public let ts: Int
    public let outcome: ContinuationOutcome
    /// 出していた続きの数。
    public let shownCount: Int

    public func asDictionary() -> [String: Any] {
        ["format": Self.format, "ts": ts, "outcome": outcome.rawValue, "shown_count": shownCount]
    }
}

/// 出した続きのうち、結末をまだ記録していないもの。
struct PendingContinuationOutcome: Sendable {
    /// 出していた続きの読み。`typedMatch` の判定にだけ使い、記録しない。
    let shownReadings: [String]
    /// 文字を打って続きを消したあと、最初のかなが決まるのを待っている。
    var awaitsFirstKana = false
}
