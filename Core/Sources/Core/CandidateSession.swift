import Foundation

/// 候補パネルの操作フェーズ（`isVisible` × `isExplicitlySelected` の 3 状態）。
public enum CandidatePanelInteraction: Equatable, Sendable {
    case hidden
    /// 表示中だがユーザーは ↑↓/Space でまだ動かしていない（打鍵サジェスト・`.whileTyping` 表示）。
    case passive
    /// ユーザーが ↑↓/Space で候補を明示選択中。文字キーは先に選択候補を確定する。
    case explicit
}

/// 候補 UI の単一の正本。`InputHandler` が `CandidateAction` を返し、`InputController` が
/// `apply` 後に `CandidateWindow.apply(_:layout:)` で描画する。
///
/// 表示中かどうかは行があるかどうかそのもの（`isVisible`）。明示選択・括弧モードは表示中にだけ意味を持ち、
/// 行が空になると（`reset()`）一緒に落ちる。
///
/// | 操作 | `isExplicitlySelected` |
/// |------|------------------------|
/// | `apply(.show)`（候補非空） | `initialIsExplicitlySelected`（`.explicit` トリガのみ `true`） |
/// | `apply(.selectNext)` / `.selectPrev` | `true` |
/// | `apply(.dismiss)` / `reset()` / 最後の行の削除 | `false` |
public struct CandidateSession: Sendable, Equatable {

    /// 候補行。テキスト・source・助詞トリム可否は行単位でまとめて持つ。
    public private(set) var rows: [CandidateRow] = []
    public var candidates: [String] { rows.map(\.text) }
    /// 論理表示中（`NSWindow.isVisible` とは別。候補パネルを出すべき状態）。
    public var isVisible: Bool { !rows.isEmpty }
    public var selectedRow = 0
    /// ユーザーが ↑↓/Space で選んだか。非表示なら常に `false`。
    public internal(set) var isExplicitlySelected: Bool {
        get { isVisible && explicitSelection }
        set { explicitSelection = newValue }
    }
    private var explicitSelection = false
    public var fixedEnd = 0
    /// AzooKey API が返した順序（LCID ソート前）。Zenzai 有効 + 左文脈ありの `.show` でのみ非空。
    /// 候補ウィンドウで「Zenzai のソート順位」を小さく表示するための情報。
    public var azooKeyApiOrder: [String] = []
    /// 括弧候補（`(` → `（` `）` …）を出しとる。行が括弧候補そのもの。
    public private(set) var isBracketMode = false
    /// 確定直後の続き（「ありがとう」→「ございます」）を出しとる。組成は空で、行が続きそのもの。
    /// 頼まれずに出すので、Tab・↓ で選ぶまではどの行も選択中にしない（`highlightedRow` が `nil`）。
    public private(set) var isContinuationMode = false

    /// `isVisible` と `isExplicitlySelected` から導出する操作フェーズ。
    public var panelInteraction: CandidatePanelInteraction {
        guard isVisible else { return .hidden }
        return isExplicitlySelected ? .explicit : .passive
    }

    /// ハイライトする行。続きモードで選ぶ前は `nil`。
    public var highlightedRow: Int? {
        guard rows.indices.contains(selectedRow), !isContinuationMode || isExplicitlySelected else { return nil }
        return selectedRow
    }

    public var selectedText: String? {
        highlightedRow.map { rows[$0].text }
    }

    /// `CandidateContext` を現在のフィールドから組み立てる。呼ぶたびに再計算される。
    public func makeContext() -> CandidateContext {
        CandidateContext(
            isVisible: isVisible,
            selectedRow: selectedRow,
            selectedText: selectedText,
            isExplicitlySelected: isExplicitlySelected,
            rows: rows,
            panelInteraction: panelInteraction
        )
    }

    public init() {}

    /// 括弧候補モードへ入る。`apply(.show)` とセットで呼ぶ（`handleBracketChar` 経路）。抜けるのは `reset()`。
    public mutating func beginBracketMode() {
        isBracketMode = true
    }

    /// 続きモードへ入る。`apply(.show)` とセットで呼ぶ（`continuationActionAfterCommit`）。抜けるのは `reset()`。
    public mutating func beginContinuationMode() {
        isContinuationMode = true
    }

    public mutating func reset() {
        self = CandidateSession()
    }

    /// 候補ウィンドウの削除ボタン用。行除去のみ。DB 削除と marked 同期は `InputController.onDelete` が行う。
    /// キーボードの Shift+Delete は `.deleteSelected` → `InputHandler.applyCandidateAction`（別経路）。
    public mutating func removeCandidate(at row: Int) {
        removeRows(at: row)
    }

    private mutating func removeRows(at row: Int) {
        guard rows.indices.contains(row) else { return }
        rows.remove(at: row)
        if rows.isEmpty {
            reset()
        } else {
            selectedRow = min(selectedRow, rows.count - 1)
        }
    }

    /// `InputHandler` / デバッグソケットが返した `CandidateAction` を反映する。
    public mutating func apply(_ action: CandidateAction) {
        switch action {
        case .none:
            break
        case .show(let newRows, let fe, let apiOrder, let initialExplicit, let initialRow):
            rows = newRows
            selectedRow = initialRow
            fixedEnd = fe
            azooKeyApiOrder = apiOrder
            explicitSelection = initialExplicit
        case .dismiss:
            reset()
        case .selectNext:
            guard isVisible, !rows.isEmpty else { break }
            // 何も選んでいなければ、先頭の行を選ぶ。
            if let row = highlightedRow { selectedRow = (row + 1) % rows.count }
            isExplicitlySelected = true
        case .selectPrev:
            guard isVisible, !rows.isEmpty else { break }
            selectedRow = (selectedRow - 1 + rows.count) % rows.count
            isExplicitlySelected = true
        case .deleteSelected: // Shift+Delete。DB 削除は `applyCandidateAction` が apply 前に行う。
            guard isVisible else { break }
            removeRows(at: selectedRow)
        }
    }
}
