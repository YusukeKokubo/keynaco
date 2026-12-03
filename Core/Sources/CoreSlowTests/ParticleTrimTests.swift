import XCTest
@testable import KeynacoCore

/// 実辞書での助詞トリム判定（セグメント 2 以上かつ末尾 lcid が助詞）。
/// 副詞一体・辞書見出し 1 セグメントの語は trim せず、内容語+助詞だけ trim する。
final class ParticleTrimTests: XCTestCase {

    func testTrimsOnlyContentWordPlusParticle() {
        let cases: [(reading: String, text: String, wantTrim: Bool)] = [
            ("とくに", "特に", false),
            ("おもに", "主に", false),
            ("いっしょに", "一緒に", false),
            ("いまは", "今は", false),
            ("とうきょうまで", "東京まで", true),
        ]
        let converter = AzooKeyConverter()
        for c in cases {
            let candidates = converter.requestCandidates(hiragana: c.reading, leftSideContext: nil, richCandidates: true)
            guard let hit = candidates.first(where: { $0.text == c.text }) else {
                XCTFail("\(c.reading): 候補に「\(c.text)」が無い: \(candidates.prefix(12).map(\.text))")
                continue
            }
            XCTAssertEqual(hit.shouldTrimTrailingJoshi, c.wantTrim, "\(c.reading)→\(c.text)")
        }
    }
}
