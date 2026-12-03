import Foundation

/// 候補ウィンドウに対する操作指示
public enum CandidateAction: Sendable {
    case none
    case show(
        rows: [CandidateRow],
        fixedEnd: Int,
        /// AzooKey API が返した順序（LCID ソート前）。Zenzai 有効 + 左文脈ありのときのみ非空。
        azooKeyApiOrder: [String] = [],
        initialIsExplicitlySelected: Bool = false
    )
    case dismiss
    case selectNext
    case selectPrev
    case deleteSelected
}

/// `CandidateAction.show` の連想値。
struct CandidateShowPayload {
    let rows: [CandidateRow]
    let fixedEnd: Int
    let azooKeyApiOrder: [String]
    let initialIsExplicitlySelected: Bool

    var candidates: [String] { rows.map(\.text) }
}

extension CandidateAction {
    /// `.show` の連想値。それ以外は `nil`。
    var showPayload: CandidateShowPayload? {
        if case .show(let rows, let fixedEnd, let apiOrder, let initialExplicit) = self {
            return CandidateShowPayload(
                rows: rows, fixedEnd: fixedEnd, azooKeyApiOrder: apiOrder,
                initialIsExplicitlySelected: initialExplicit
            )
        }
        return nil
    }
}

public struct CandidateContext: Sendable {
    public private(set) var isVisible: Bool
    public private(set) var selectedRow: Int
    public private(set) var selectedText: String?
    /// ユーザーが ↑↓ で明示的に候補を動かしたか（初期表示のまま = false）。
    ///
    /// 役割: `true` のとき、文字キー入力で選択候補をまず確定してから新しい文字を処理する。
    /// `false` のときは文字入力しても候補を確定せず組成に追加する。
    /// Enter は `isExplicitlySelected` に関係なく `selectedText`（現在の視覚的選択）をそのまま確定する。
    public private(set) var isExplicitlySelected: Bool
    /// 候補行。行ごとの source が Shift+Delete とセクション描画の正本。
    public private(set) var rows: [CandidateRow] = []
    /// `CandidateSession.panelInteraction` をスナップショット時に写した値。
    public private(set) var panelInteraction: CandidatePanelInteraction

    public init(
        isVisible: Bool,
        selectedRow: Int,
        selectedText: String?,
        isExplicitlySelected: Bool = false,
        rows: [CandidateRow] = [],
        panelInteraction: CandidatePanelInteraction? = nil
    ) {
        self.isVisible = isVisible
        self.selectedRow = selectedRow
        self.selectedText = selectedText
        self.isExplicitlySelected = isExplicitlySelected
        self.rows = rows
        self.panelInteraction = panelInteraction ?? {
            guard isVisible else { return .hidden }
            return isExplicitlySelected ? .explicit : .passive
        }()
    }

    /// 選択行の助詞トリム可否。範囲外なら false。
    /// 選択行の出どころ（数字・日時・履歴…）。行が無い・source 未設定なら nil。
    public var selectedSource: ScoredCandidate.Source? {
        rows.indices.contains(selectedRow) ? rows[selectedRow].source : nil
    }

    public var selectedShouldTrimTrailingJoshi: Bool {
        guard rows.indices.contains(selectedRow) else { return false }
        return rows[selectedRow].trimsTrailingJoshi
    }

    public func isHistoryDeletable(at row: Int) -> Bool {
        CandidateRowMetadata.isHistoryRow(row: row, rows: rows)
    }

    public static let hidden = CandidateContext(
        isVisible: false, selectedRow: 0, selectedText: nil,
        isExplicitlySelected: false, rows: [],
        panelInteraction: .hidden
    )
}

/// `buildCandidateList` の呼び出し元。候補列の組み立てロジックは共通、UI 抑制だけ分岐する。
public enum CandidateListTrigger: Sendable {
    /// 打鍵中。候補ゼロ・機能語のみのときはパネルを出さない。
    case whileTyping
    /// Space（候補非表示時）・バックスペース更新など。候補があれば出す。
    case explicit
}

/// AzooKey 候補の供給経路。`buildCandidateList(trigger:azooKey:)` の単一入口で選択する。
public enum CandidateListAzooKeySupply: Sendable {
    /// 同期 fetch（Space・explicit、または defer 無効の whileTyping）。
    case fetchSync
    /// defer 有効時の whileTyping: キャッシュ peek のみ。未キャッシュなら `pendingAzooKeyReading` を返す。
    case peekOrDefer
    /// 非同期結果注入（`composedHiragana == reading` のときのみ有効）。
    case inject(reading: String, candidates: [AzooKeyCandidate])
}
