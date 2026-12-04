import Foundation

extension InputHandler {

    /// `handle()` の後始末。候補 apply と marked text 同期を `consumed` 不問で実行し、IMK キャッシュをキー処理後のルールで更新する。
    ///
    /// `consumed` に関わらず常に `applyCandidateAction` を呼ぶことで、未消費キー後の marked text 同期漏れを防ぐ。
    /// `action == .none` のときは candidateSession は変わらず `syncMarkedText` のみ走る（冪等）。
    mutating func applyPostKeyDownCandidateAndIMK(
        consumed: Bool,
        action: CandidateAction,
        client: TextInputClient,
        composedHiraganaWasEmpty: Bool,
        didInsertText: Bool,
        newIMKSnapshot: IMKSurroundingSnapshot?
    ) {
        // 確定でクライアントの marked text は消えとる。括弧の連打（`??`）のように確定前と同じ文字列を出し直すとき、
        // dedup キャッシュが残っとると setMarkedText を飛ばして何も表示されん。
        if didInsertText { invalidateMarkedTextSyncCache() }
        applyCandidateAction(action, client: client)
        let needsIMKMaintenance = consumed
            || leftContextIMKCache.isInvalidated
            || didInsertText
            || (composedHiraganaWasEmpty && !state.composedHiragana.isEmpty)
        guard needsIMKMaintenance else { return }

        LeftContextSource.applyPostKeyDown(
            cache: &leftContextIMKCache,
            composedHiraganaEmpty: state.composedHiragana.isEmpty,
            composedHiraganaWasEmpty: composedHiraganaWasEmpty,
            newSnapshot: newIMKSnapshot
        )
    }
}
