import Foundation

/// 直前に確定した語から始まる 1 語（履歴・ユーザー辞書）の、確定していない残り。
/// 例: 「ありがとう」の確定後の「ございます」（元の語は「ありがとうございます」）。
///
/// 語と語の組は学習しない。既にある 1 行を前後に分けるだけなので専用テーブルは持たない
///（組を数える方式が続かなかった経緯は rejected.md F-2）。
public struct Continuation: Sendable, Equatable {
    /// 残りの読みと表記。
    public let reading: String
    public let text: String
    /// 元の語。続きを確定したときの学習と、直後 Backspace のペナルティはこちらに付ける。
    public let wholeReading: String
    public let wholeText: String
    public let score: Double
    /// 確定した瞬間に出してよいか（2 回以上確定した語、またはユーザー辞書）。`false` は続きを打ち始めてから出す。
    public let showsImmediately: Bool

    /// `committedReading` / `committedText` を取り除いた残りを作る。続きとして出す価値がなければ `nil`。
    init?(
        wholeReading: String, wholeText: String,
        committedReading: String, committedText: String,
        score: Double, showsImmediately: Bool
    ) {
        guard wholeReading.hasPrefix(committedReading), wholeText.hasPrefix(committedText) else { return nil }
        let reading = String(wholeReading.dropFirst(committedReading.count))
        let text = String(wholeText.dropFirst(committedText.count))
        guard !reading.isEmpty, !text.isEmpty else { return nil }
        // 機能語はリズムで打つので出さない（concept 指針 1）。
        guard HiraganaPreferredBuiltins.words[text] == nil else { return nil }
        // 残りがひらがななら読みと同じはず。違えば読みと表記の切れ目がずれている。
        if text.unicodeScalars.allSatisfy({ KanaUtils.isHiragana($0) }), text != reading { return nil }
        self.reading = reading
        self.text = text
        self.wholeReading = wholeReading
        self.wholeText = wholeText
        self.score = score
        self.showsImmediately = showsImmediately
    }
}
