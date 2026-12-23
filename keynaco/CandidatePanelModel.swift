import Cocoa
import KeynacoCore

/// `CandidateSession` から導出する候補パネル描画用 view model。mutable 状態は持たない。
struct CandidatePanelModel: Equatable {
    let session: CandidateSession
    /// AzooKey 候補の取得待ち（パネルのスピナー表示）。
    let isAzooKeyFetching: Bool

    init(session: CandidateSession, isAzooKeyFetching: Bool = false) {
        self.session = session
        self.isAzooKeyFetching = isAzooKeyFetching
    }

    /// 候補表示中（括弧モード除く）かつ AzooKey 取得待ちならスピナーを出す。
    /// `hasPendingWork` または `pendingAzooKeyReading` が非 nil なら取得待ち。
    static func isAzooKeyFetching(
        session: CandidateSession,
        pendingReading: String?,
        schedulerPending: Bool
    ) -> Bool {
        guard session.isVisible, !session.isBracketMode else { return false }
        return schedulerPending || pendingReading != nil
    }

    var candidates: [String] { session.candidates }
    /// ハイライトする行。`nil` ならどの行も選択表示にしない。
    var selectedRow: Int? { session.highlightedRow }
    var rows: [CandidateRow] { session.rows }
    var isPresented: Bool { session.isVisible && !session.candidates.isEmpty }

    /// 候補行に対応する Zenzai 内部順位（1 始まり）。Zenzai 非アクティブ時 / 該当行が AzooKey 候補でないときは nil。
    func zenzaiRank(for row: Int) -> Int? {
        guard rows.indices.contains(row) else { return nil }
        return session.azooKeyApiOrder.firstIndex(of: rows[row].text).map { $0 + 1 }
    }

    /// 全行の Zenzai 順位を 1 回で引く表（行ごとに apiOrder を線形探索しない）。
    var zenzaiRanks: [String: Int] {
        var ranks: [String: Int] = [:]
        for (i, text) in session.azooKeyApiOrder.enumerated() where ranks[text] == nil { ranks[text] = i + 1 }
        return ranks
    }

    func section(for row: Int) -> CandidateRowSection {
        CandidateRowMetadata.section(row: row, rows: rows)
    }

    func showsDeleteButton(at row: Int) -> Bool {
        CandidateRowMetadata.showsDeleteButton(row: row, rows: rows)
    }

    func isHistoryRow(_ row: Int) -> Bool {
        CandidateRowMetadata.isHistoryRow(row: row, rows: rows)
    }

    func showsSectionDivider(at row: Int) -> Bool {
        CandidateRowMetadata.showsSectionDivider(row: row, rows: rows)
    }

    /// 行右端のセクションラベル。セクション境界行のみ非空。
    func sectionLabel(for row: Int) -> String {
        guard showsSectionDivider(at: row) else { return "" }
        switch section(for: row + 1) {
        case .history: return "履歴"
        case .dictionary: return "辞書"
        default: return ""
        }
    }

    var selectedText: String? { session.selectedText }
}

/// 候補ウィンドウの更新種別。
enum CandidatePanelLayout: Equatable {
    case dismiss
    case refreshInPlace
    case selectionOnly
    case present(near: NSRect)
}
