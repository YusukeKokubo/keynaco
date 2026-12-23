import Foundation

// MARK: - 左文脈パイプライン（俯瞰）
//
// Zenzai / AzooKey へ渡す `InputHandler.leftContext` の生成経路。
// 結合ルール（`combine`）と入力組み立て（`resolveProduction` / `resolveSandbox`）を本 enum に集約。
//
// ```
// [素材] sessionTextBuffer + LeftContextIMKCache
//     ↓ LeftContextSource.resolveProduction / resolveSandbox
// [出力] LeftContext (sessionBuffer / imkBefore / combined)
//     ↓ leftContext.azooKeyValue → AzooKeyConverter
// ```
//
// ## 素材
//
// | 素材 | 更新 | クリア |
// |------|------|--------|
// | `sessionTextBuffer` | 確定した語・記号ごとに `appendToSessionBuffer`（上限 50 字・読点等はスキップ） | `activateServer`、ASCII Enter、組成空 Enter |
// | IMK `before` | 本番のみ。`leftContextIMKCache` 経由 | キャッシュ無効化（下記） |
//
// `sessionTextBuffer` は文末 `。` 等で `committedHistory` が消えても**残る**（PLAN260525）。
//
// ## 本番（InputController）
//
// 各 `runKeyDown` **先頭**で `resolveProduction` が `leftContext` を再計算してから
// `handler.handle` する（キー処理中の変換は常に直前キー時点の文脈）。
//
// IMK `before` は `leftContextIMKCache.snapshot` に保持。取得タイミングは
// `applyPostKeyDown` のみ（Space 再取得はしない）:
// - `leftContextIMKCache.invalidated` → キャッシュ nil
// - `composedHiragana` が空 → キャッシュ nil
// - 直前が空かつ今が非空 → `SurroundingIMKContext.fetch` を 1 回、location 付きで保存
//
// 組み立て時（`resolveProduction`）:
// - `selectedRange().location == NSNotFound` → `imkBefore` 不使用
// - キャッシュ location 一致かつ `before` 非空 → `imkBefore` に採用
// - キャッシュあり location 不一致 or `before` 空 → `cache.snapshot = nil`
//
// その他キャッシュ nil: `activateServer`、`commitComposition`（`.empty` に戻す）。
// `invalidated` の set 一覧は `InputHandler` の `leftContextIMKCache` doc 参照。
//
// ## サンドボックス（DebugSocketServer）
//
// - `mockClient.documentBefore` ← `set_surrounding.before`（location 概念なし・常に有効）
// - `debugLeftContextOverride` ← `set_left_context`（非 nil なら resolver をバイパス）
// - キー処理後の候補/marked・IMK キャッシュ更新は本番と同じ `InputEngine.keyDown`（キャッシュは更新されるが sandbox の解決では読まない）
// - `makeResponse` / キー処理前の `syncLeftSideContext` で `handler.leftContext` を再計算
// - `set_surrounding` / `set_left_context` も `syncLeftSideContext` 後に `leftSideContext` を返す
//
// ## 新規コードの入口
//
// 入力組み立ては **必ず** `LeftContextSource` 経由。

/// 左文脈の入力組み立てと結合。パイプライン俯瞰はファイル先頭 MARK を参照。
public enum LeftContextSource {

    // MARK: - 結合ロジック（旧 LeftContextResolver）

    /// IMK `before` の上限（カーソル近傍の末尾側）
    static let maxBeforeLength = 300

    /// 左文脈を決める。IMK `before` はカーソル左の本文そのもので、このセッションで確定した文字も
    /// もう含んでいるので、取れたらそれだけを使う（`sessionBuffer` を足すと同じ文が 2 回並ぶ）。
    /// カーソル位置が分からない・アプリが `before` を返さないときだけ `sessionBuffer` で代用する。
    static func combine(
        sessionBuffer: String,
        imkBefore: String?,
        cursorLocationAvailable: Bool
    ) -> String {
        guard cursorLocationAvailable, let before = imkBefore, !before.isEmpty else { return sessionBuffer }
        return String(before.suffix(maxBeforeLength))
    }

    // MARK: - 解決

    /// 本番: キャッシュ済み surrounding とカーソル位置から `LeftContext` を組み立てる。
    /// location 不一致時は `cache.snapshot` を nil 化する。
    public static func resolveProduction(
        sessionBuffer: String,
        cache: inout LeftContextIMKCache,
        cursorLocation: Int
    ) -> LeftContext {
        guard cursorLocation != NSNotFound else {
            return LeftContext(
                sessionBuffer: sessionBuffer,
                imkBefore: nil,
                combined: combine(
                    sessionBuffer: sessionBuffer,
                    imkBefore: nil,
                    cursorLocationAvailable: false
                )
            )
        }

        var imkBefore: String?
        if case .valid(let snap) = cache {
            if snap.location == cursorLocation, !snap.before.isEmpty {
                imkBefore = snap.before
            } else {
                cache = .empty
            }
        }

        let combined = combine(
            sessionBuffer: sessionBuffer,
            imkBefore: imkBefore,
            cursorLocationAvailable: true
        )
        return LeftContext(sessionBuffer: sessionBuffer, imkBefore: imkBefore, combined: combined)
    }

    /// キー処理後の IMK キャッシュ更新。`needsSurroundingSideEffects` が true のときのみ呼ぶ。
    public static func applyPostKeyDown(
        cache: inout LeftContextIMKCache,
        composedHiraganaEmpty: Bool,
        composedHiraganaWasEmpty: Bool,
        newSnapshot: IMKSurroundingSnapshot?
    ) {
        if case .invalidated = cache {
            cache = .empty
        }
        if composedHiraganaEmpty {
            cache = .empty
        } else if composedHiraganaWasEmpty && !composedHiraganaEmpty {
            if let newSnapshot {
                cache = .valid(newSnapshot)
            }
        }
    }

    /// サンドボックス: `documentBefore` を IMK `before` 相当として結合。`override` 指定時は resolver を通さない。
    public static func resolveSandbox(
        sessionBuffer: String,
        documentBefore: String,
        override: String? = nil
    ) -> LeftContext {
        if let override {
            return LeftContext(sessionBuffer: sessionBuffer, imkBefore: nil, combined: override)
        }
        let imkBefore = documentBefore.isEmpty ? nil : documentBefore
        let combined = combine(
            sessionBuffer: sessionBuffer,
            imkBefore: imkBefore,
            cursorLocationAvailable: true
        )
        return LeftContext(sessionBuffer: sessionBuffer, imkBefore: imkBefore, combined: combined)
    }
}
