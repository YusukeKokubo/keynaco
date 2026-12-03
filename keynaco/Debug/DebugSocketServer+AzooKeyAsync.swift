#if DEBUG

import Foundation
import KeynacoCore

extension DebugSocketServer {

    /// 本番 `InputController` との差はホスト依存の 3 点だけ（左文脈は擬似ドキュメント、IMK surrounding なし、候補ウィンドウなし）。
    var sandboxEnvironment: InputEngine.Environment {
        let documentBefore = mockClient.documentBefore
        let override = debugLeftContextOverride
        return InputEngine.Environment(
            resolveLeftContext: { sessionBuffer, _ in
                LeftContextSource.resolveSandbox(
                    sessionBuffer: sessionBuffer,
                    documentBefore: documentBefore,
                    override: override
                )
            },
            surroundingSnapshot: { nil },
            renderCandidates: { _, _ in }
        )
    }

    /// debounce タスク完了に加え、`.inject` 適用まで待つ（`pendingTask=nil` と `onComplete` の隙間対策）。
    private func isAzooPrefetchSettled() -> Bool {
        if engine.scheduler.hasPendingWork { return false }
        guard engine.handler.deferAzooKeyWhileTyping else { return true }
        let hiragana = engine.handler.state.composedHiragana
        guard hiragana.count >= 2, !hiragana.allSatisfy(\.isASCII) else { return true }
        return engine.handler.pendingAzooKeyReading == nil
    }

    func handleWaitAzooKeyAsync(cmd: [String: Any]) async -> [String: Any] {
        let config = cmd["wait_azoo_key"]
        let timeoutMs: Int = {
            if let nested = config as? [String: Any], let t = nested["timeoutMs"] as? Int { return t }
            return cmd["timeoutMs"] as? Int ?? 3_000
        }()
        let timeoutNs = UInt64(max(0, timeoutMs)) * 1_000_000
        let step: UInt64 = 5_000_000
        var elapsed: UInt64 = 0
        var ok = false
        while elapsed < timeoutNs {
            if isAzooPrefetchSettled() {
                ok = true
                break
            }
            try? await Task.sleep(nanoseconds: step)
            elapsed += step
        }
        let state = makeResponse(inserted: [])
        return Self.finalize([
            "ok": ok,
            "pendingAzooKey": engine.scheduler.hasPendingWork,
            "pendingAzooKeyReading": engine.handler.pendingAzooKeyReading as Any,
            "state": state,
        ], cmd: cmd)
    }
}

#endif
