import XCTest
@testable import KeynacoCore

/// 同じ読みの変換が lock 待ちで重なったとき、後から lock を取った側はキャッシュを使い、変換を 2 回走らせない。
final class AzooKeyConcurrentFetchTests: XCTestCase {

    func testConcurrentSameReadingRunsConversionOnce() {
        let readings = ["とうきょうとちょう", "かんじへんかん", "にほんごにゅうりょく", "きかいがくしゅう", "しぜんげんごしょり"]
        for reading in readings {
            let converter = AzooKeyConverter()
            let group = DispatchGroup()
            let start = DispatchSemaphore(value: 0)
            for _ in 0..<2 {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    start.wait()
                    _ = converter.requestCandidates(hiragana: reading, leftSideContext: nil, richCandidates: true)
                    group.leave()
                }
            }
            start.signal(); start.signal()
            group.wait()
            XCTAssertEqual(converter.latencyStats.snapshot().fetchCount, 1, reading)
        }
    }
}
