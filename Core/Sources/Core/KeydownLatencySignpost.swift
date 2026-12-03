import Foundation
import os

/// keydown から候補ウィンドウ反映までの end-to-end 計測（Instruments Points of Interest）。
/// `InputEngine` ごとに 1 つ持つ（本番とサンドボックスが同じプロセスで開いた区間を潰し合わんように）。
@MainActor
final class KeydownLatencySignpost {
    private let log = OSLog(subsystem: "jp.leaner.keynaco", category: "Latency")

    private let peekUpdateName: StaticString = "peekUpdate"
    private let fetchCompleteName: StaticString = "fetchComplete"

    private var openPeek: (generation: Int, id: OSSignpostID)?
    private var openFetch: (generation: Int, id: OSSignpostID)?
    private var peekStartTimes: [Int: ContinuousClock.Instant] = [:]
    private var fetchStartTimes: [Int: ContinuousClock.Instant] = [:]

    /// `keyDownID` は keyDown 連番（`AzooKeyAsyncScheduler.keyDownSequence`）。
    /// 開いとる fetchComplete は閉じない — 子音キーで fetch が生き残るため（PLAN260929a）。
    func onKeyDown(keyDownID generation: Int) {
        closeOrphanedPeek()
        let id = OSSignpostID(log: log)
        openPeek = (generation, id)
        peekStartTimes[generation] = ContinuousClock.now
        os_signpost(
            .begin,
            log: log,
            name: peekUpdateName,
            signpostID: id
        )
    }

    func endPeekUpdate(generation: Int, stats: TypingLatencyStats) {
        guard let open = openPeek, open.generation == generation else { return }
        openPeek = nil
        os_signpost(
            .end,
            log: log,
            name: peekUpdateName,
            signpostID: open.id
        )
        if let start = peekStartTimes.removeValue(forKey: generation) {
            stats.recordPeekUpdate(ms: Self.elapsedMs(since: start))
        }
    }

    func beginFetchComplete(generation: Int) {
        discardOpenFetch()
        let id = OSSignpostID(log: log)
        openFetch = (generation, id)
        fetchStartTimes[generation] = ContinuousClock.now
        os_signpost(
            .begin,
            log: log,
            name: fetchCompleteName,
            signpostID: id
        )
    }

    func endFetchComplete(generation: Int, stats: TypingLatencyStats) {
        guard let open = openFetch, open.generation == generation else { return }
        openFetch = nil
        os_signpost(
            .end,
            log: log,
            name: fetchCompleteName,
            signpostID: open.id
        )
        if let start = fetchStartTimes.removeValue(forKey: generation) {
            stats.recordFetchComplete(ms: Self.elapsedMs(since: start))
        }
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let delta = ContinuousClock.now - start
        let seconds = Double(delta.components.seconds)
        let attoseconds = Double(delta.components.attoseconds) / 1_000_000_000_000_000_000
        return (seconds + attoseconds) * 1_000
    }

    private func closeOrphanedPeek() {
        if let open = openPeek {
            openPeek = nil
            peekStartTimes.removeValue(forKey: open.generation)
            os_signpost(
                .end,
                log: log,
                name: peekUpdateName,
                signpostID: open.id
            )
        }
    }

    /// 世代が進んで結果が捨てられる fetch の計測を記録せずに閉じる。
    func discardOpenFetch() {
        if let open = openFetch {
            openFetch = nil
            fetchStartTimes.removeValue(forKey: open.generation)
            os_signpost(
                .end,
                log: log,
                name: fetchCompleteName,
                signpostID: open.id
            )
        }
    }
}
