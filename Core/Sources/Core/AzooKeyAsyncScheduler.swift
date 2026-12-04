import Foundation

/// `.whileTyping` の AzooKey 取得を debounce 付きで背景実行する。`InputEngine` が所有する。
///
/// Phase 3: `richCandidates: true` で先読みし Space（`.explicit`）のキャッシュヒットを狙う。
/// debounce 間隔は `AzooKeyDebouncePolicy` で打鍵速度・`pendingRomaji` に応じて 40–120ms。
@MainActor
public final class AzooKeyAsyncScheduler {
    public private(set) var candidateGeneration = 0
    /// converter は全クライアントで共有し live generation を 1 つだけ持つので、世代番号は scheduler をまたいで一意にする。
    private static var lastIssuedGeneration = 0
    /// keyDown ごとに進む連番（peek 計測用）。子音キーで据え置かれる `candidateGeneration` とは別物。
    public private(set) var keyDownSequence = 0
    private var pendingTask: Task<Void, Never>?
    /// `true` なら `schedule` は debounce の Task を起こさず、`releaseHeldFetch()` が呼ばれるまで取得を預かる。
    /// 候補が届く瞬間を打鍵列の中に置いて総当たりするテスト用。届いてからの判定と適用は本番と同じ経路を通る。
    public var holdsFetchUntilReleased = false
    private var heldFetch: (@MainActor () async -> Void)?
    /// `pendingTask` が取りに行っとる読み・左文脈。`WhileTypingFetchRetention` の判定に使う。
    public private(set) var pendingReading: String?
    public private(set) var pendingLeftContext: String?
    private var lastKeyDownInstant: ContinuousClock.Instant?
    public private(set) var lastInterKeyIntervalMs: Double?

    public var hasPendingWork: Bool {
        if heldFetch != nil { return true }
        guard let pendingTask else { return false }
        return !pendingTask.isCancelled
    }

    /// handle 前に呼ぶ。打鍵間隔だけ記録し、予約中の fetch には触らない。
    public init() {}

    @discardableResult
    public func recordKeyDown() -> Int {
        let now = ContinuousClock.now
        if let previous = lastKeyDownInstant {
            let delta = now - previous
            let seconds = Double(delta.components.seconds)
            let attoseconds = Double(delta.components.attoseconds) / 1_000_000_000_000_000_000
            lastInterKeyIntervalMs = (seconds + attoseconds) * 1_000
        } else {
            lastInterKeyIntervalMs = nil
        }
        lastKeyDownInstant = now
        keyDownSequence += 1
        return keyDownSequence
    }

    /// handle 後に呼ぶ。読みが変わらんキー（子音キー等）なら予約中の fetch を生かし、
    /// それ以外は世代を進めてキャンセルする（PLAN260929a）。戻り値の `keptPending` が `true` なら再予約不要。
    public func settleKeyDown(
        composedHiraganaBefore: String,
        composedHiraganaAfter: String,
        leftContextAfter: String?,
        requestedReading: String?,
        consumed: Bool,
        converter: any AzooKeyConverting
    ) -> (generation: Int, keptPending: Bool) {
        let keep = WhileTypingFetchRetention.shouldKeepPending(.init(
            pendingReading: hasPendingWork ? pendingReading : nil,
            pendingLeftContext: pendingLeftContext,
            composedHiraganaBefore: composedHiraganaBefore,
            composedHiraganaAfter: composedHiraganaAfter,
            leftContextAfter: leftContextAfter,
            requestedReading: requestedReading,
            consumed: consumed
        ))
        if keep { return (candidateGeneration, true) }
        return (advanceGeneration(converter: converter), false)
    }

    private func advanceGeneration(converter: any AzooKeyConverting) -> Int {
        Self.lastIssuedGeneration += 1
        candidateGeneration = Self.lastIssuedGeneration
        converter.setLiveGeneration(candidateGeneration)
        cancelPendingWork()
        return candidateGeneration
    }

    public func cancelPendingWork() {
        pendingTask?.cancel()
        clearPendingTask()
    }

    /// 予約ごとの連番。キャンセル済みの古いタスクが後から新しい予約を消さんためのガード。
    private var scheduleToken = 0

    private func clearPendingTask(token: Int) {
        guard token == scheduleToken else { return }
        clearPendingTask()
    }

    private func clearPendingTask() {
        pendingTask = nil
        heldFetch = nil
        pendingReading = nil
        pendingLeftContext = nil
    }

    /// Space 等の明示変換直前に呼ぶ。debounce 中の prefetch を止め、rich キャッシュを同期で温める。
    /// 走行中の detached 呼び出しがあれば `AzooKeyConverter` の Lock で直列待ちする。
    public func warmRichCacheForExplicit(
        reading: String,
        leftSideContext: String?,
        converter: any AzooKeyConverting
    ) {
        cancelPendingWork()
        guard !reading.isEmpty, !reading.allSatisfy(\.isASCII) else { return }
        let engineReading = InputHandler.azooKeyReading(for: reading)
        _ = converter.requestCandidates(
            hiragana: engineReading,
            leftSideContext: leftSideContext,
            richCandidates: true
        )
    }

    public func schedule(
        generation: Int,
        reading: String,
        leftSideContext: String?,
        converter: any AzooKeyConverting,
        debounceNanoseconds: UInt64 = AzooKeyDebouncePolicy.defaultNanoseconds,
        onComplete: @escaping @MainActor ([AzooKeyCandidate]) -> Void
    ) {
        scheduleToken += 1
        let token = scheduleToken
        pendingReading = reading
        pendingLeftContext = leftSideContext
        let fetch: @MainActor () async -> Void = { [self] in
            guard candidateGeneration == generation else {
                clearPendingTask(token: token)
                return
            }

            let capturedReading = InputHandler.azooKeyReading(for: reading)
            let capturedContext = leftSideContext
            let outcome = await converter.requestCandidatesWhileTyping(
                generation: generation,
                hiragana: capturedReading,
                leftSideContext: capturedContext
            )

            guard !Task.isCancelled else {
                if outcome.didRunFetch {
                    converter.latencyStats.recordWastedFetch()
                    converter.fetchLogger.markLastFetchWasted(matchingReading: capturedReading)
                }
                clearPendingTask(token: token)
                return
            }
            guard candidateGeneration == generation else {
                if outcome.didRunFetch {
                    converter.latencyStats.recordWastedFetch()
                    converter.fetchLogger.markLastFetchWasted(matchingReading: capturedReading)
                }
                clearPendingTask(token: token)
                return
            }
            switch outcome {
            case .abortedBeforeFetch:
                clearPendingTask(token: token)
                return
            case .wastedAfterFetch:
                converter.latencyStats.recordWastedFetch()
                converter.fetchLogger.markLastFetchWasted(matchingReading: capturedReading)
                clearPendingTask(token: token)
                return
            case .success(let candidates):
                clearPendingTask(token: token)
                onComplete(candidates)
            }
        }
        if holdsFetchUntilReleased {
            heldFetch = fetch
            return
        }
        pendingTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: debounceNanoseconds)
            guard !Task.isCancelled else {
                clearPendingTask(token: token)
                return
            }
            await fetch()
        }
    }

    /// `holdsFetchUntilReleased` で預かった取得を今走らせる。打鍵で世代が進んで捨てられとれば何もしない。
    public func releaseHeldFetch() async {
        guard let fetch = heldFetch else { return }
        await fetch()
    }

    /// pending が解消するまで待つ。タイムアウト時は `false`。
    public func waitUntilIdle(timeoutNanoseconds: UInt64 = 2_000_000_000) async -> Bool {
        let step: UInt64 = 10_000_000
        var elapsed: UInt64 = 0
        while hasPendingWork, elapsed < timeoutNanoseconds {
            try? await Task.sleep(nanoseconds: step)
            elapsed += step
        }
        return !hasPendingWork
    }
}
