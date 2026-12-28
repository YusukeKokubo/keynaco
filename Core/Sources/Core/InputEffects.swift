import Foundation

/// 1 回の操作（keyDown・入力ソース切替時の確定）で `InputHandler` が出した、ホストが書き出す記録。
/// `InputEngine` が操作のたびに取り出して空にするので、前の操作の分が混ざらない。
public struct InputEffects: Sendable {
    /// 確定・Escape で終わった変換セッションの記録（input_log）。
    public var sessionRecord: InputSessionRecord?
    /// 確定が Zenzai の 1 位と違ったときの記録（divergence_log）。
    public var divergenceRecord: CandidateDivergenceRecord?
    /// 確定直後に出した続きの結末（continuation_log）。出した 1 回につき 1 件。
    public var continuationRecords: [ContinuationRecord] = []
    /// 再変換キー 1 回ごとの結末（reconversion_log）。
    public var reconversionRecords: [ReconversionRecord] = []
    /// 確定直後の Backspace で `penalizeAll` を走らせた。ホストは前のセッション記録に反映する。
    public var penalized = false
    /// 確定した語と、そのときの読み（送出順）。POS 分類の入力。組成なしの記号は入らない。
    public var commits: [CommittedWord] = []

    public init() {}
}

public struct CommittedWord: Sendable, Equatable {
    public let output: String
    /// 確定時の `finalizedText`。続きの確定では元の語の読み。
    public let reading: String
}
