import Foundation

/// 履歴・ユーザー辞書・AzooKey を単一スコア空間に載せる（PLAN260624 Phase 1）。
enum CandidateScoreBuilder {

    /// DB `recencyExpr` と同じ載せ/載せない境界。
    static let historyScoreCutoff = 0.5
    /// ユーザー辞書 exact（POC 値。Phase 1 暫定）。
    static let userDictExactScore = 50.0
    /// 途中の読みで出すユーザー辞書の語の上限。
    static let userDictPrefixLimit = 3
    /// ユーザー設定 hiraganaPreferred（POC 値。Phase 2 暫定）。
    static let hiraganaUserBonus = 100.0
    /// 組み込み助詞等 HiraganaPreferredBuiltins（POC 値。Phase 2 暫定）。
    static let hiraganaBuiltinBonus = 80.0
    /// 数値・日時特殊変換（POC 値。PLAN260624）。
    static let specialCandidateScore = 5.0
    /// ASCII 数字を含む読みの数値・日時候補（Zenzai カタカナ rank 0=10.0 より上。PLAN260704b B1）。
    static let digitReadingSpecialScore = 12.0

    enum HiraganaBonusKind: Sendable, Equatable {
        case userSetting
        case builtin
    }

    struct BuildInput: Sendable {
        let reading: String
        let hiraganaBonus: HiraganaBonusKind?
        /// 履歴 1 件は exact / prefix どちらか or 両方の score を持つ（PLAN260624d）。
        let historyEntries: [HistoryEntry]
        let userDictExact: [String]
        /// 読みの途中で出す登録語。並びはスコアで決めない（`insertUserDictPrefix`）。
        let userDictPrefix: [String]
        let azooKeyCandidates: [AzooKeyCandidate]
        /// Zenzai 込み API 順。空なら rank ボーナスなし。
        let azooKeyApiOrder: [String]
        let numberCandidates: [String]
        let dateTimeCandidates: [String]
        /// `.explicit`（Space 押下）では入力より長い読みの候補（`historyPrefix` /
        /// `userDict(isExact: false)`）を exact-reading 候補の下位に置く。
        /// 「Space = 今の入力での変換を期待」という user の意思表示に合わせる。
        /// `.whileTyping`（autoShow）は単語補完 UX のため現状維持。
        let trigger: CandidateListTrigger
        /// 直前に確定した語の続きのうち、`reading` に合うもの。
        var continuations: [Continuation] = []
    }

    static func azooKeyScore(rank: Int) -> Double {
        10.0 / (1.0 + Double(rank))
    }

    private static func specialCandidateScore(for reading: String) -> Double {
        if reading.contains(where: { $0.isASCII && $0.isNumber }) {
            return digitReadingSpecialScore
        }
        if InputHandler.isNumericStyleDateTimeReading(reading) {
            return digitReadingSpecialScore
        }
        if !InputHandler.generateNumberCandidates(for: reading).isEmpty {
            return digitReadingSpecialScore
        }
        return specialCandidateScore
    }

    /// 載せた履歴は AzooKey rank 0 より前に並べる（flatten 後も辞書より優先）。
    private static func historyDisplayScore(_ dbScore: Double) -> Double {
        max(dbScore, azooKeyScore(rank: 0) + 0.001)
    }

    /// 全ソースを flatten → dedup（最高スコア）→ スコア降順。
    static func build(_ input: BuildInput) -> [ScoredCandidate] {
        var byText: [String: ScoredCandidate] = [:]
        var insertionOrder: [String] = []

        func upsert(_ candidate: ScoredCandidate) {
            if let existing = byText[candidate.text] {
                if candidate.score > existing.score
                    || (candidate.score == existing.score
                        && sourceSortKey(candidate.source) < sourceSortKey(existing.source)) {
                    byText[candidate.text] = candidate
                }
            } else {
                byText[candidate.text] = candidate
                insertionOrder.append(candidate.text)
            }
        }

        for entry in input.historyEntries {
            if let score = entry.exactScore, score >= historyScoreCutoff {
                upsert(ScoredCandidate(
                    text: entry.output,
                    score: historyDisplayScore(score),
                    source: .historyExact
                ))
            }
            if let score = entry.prefixScore, score >= historyScoreCutoff {
                upsert(ScoredCandidate(
                    text: entry.output,
                    score: historyDisplayScore(score),
                    source: .historyPrefix
                ))
            }
        }

        for output in input.userDictExact {
            upsert(ScoredCandidate(
                text: output,
                score: Self.userDictExactScore,
                source: .userDict(isExact: true)
            ))
        }

        if let bonusKind = input.hiraganaBonus {
            let bonusScore = bonusKind == .userSetting
                ? Self.hiraganaUserBonus
                : Self.hiraganaBuiltinBonus
            let bonusSource: ScoredCandidate.Source = bonusKind == .userSetting
                ? .hiraganaPreferred
                : .hiraganaBuiltin
            let text = input.reading
            if let existing = byText[text], isHistorySource(existing.source) {
                if bonusScore >= existing.score {
                    byText[text] = ScoredCandidate(text: text, score: bonusScore, source: bonusSource)
                }
            } else {
                upsert(ScoredCandidate(text: text, score: bonusScore, source: bonusSource))
            }
        }

        let historyTexts = Set(byText.keys)
        let azooKeyCandidates = promoteKatakanaOverRawHiragana(
            input.azooKeyCandidates, reading: input.reading, excluding: historyTexts
        )
        for (rank, candidate) in azooKeyCandidates.enumerated() {
            guard !historyTexts.contains(candidate.text) else { continue }
            upsert(ScoredCandidate(
                text: candidate.text,
                score: azooKeyScore(rank: rank),
                source: .azooKey(rank: rank),
                shouldTrimTrailingJoshi: candidate.shouldTrimTrailingJoshi
            ))
        }

        for text in input.numberCandidates {
            upsert(ScoredCandidate(
                text: text,
                score: specialCandidateScore(for: input.reading),
                source: .number
            ))
        }
        for text in input.dateTimeCandidates {
            upsert(ScoredCandidate(
                text: text,
                score: specialCandidateScore(for: input.reading),
                source: .dateTime
            ))
        }

        for continuation in input.continuations {
            let isExact = continuation.reading == input.reading
            // Space では「今の読みでの変換」を優先するので、同じ表記の行があればそちらを残す。
            if input.trigger == .explicit, !isExact, byText[continuation.text] != nil { continue }
            if byText[continuation.text] == nil { insertionOrder.append(continuation.text) }
            byText[continuation.text] = ScoredCandidate(
                text: continuation.text, score: continuation.score, source: .continuation(isExact: isExact)
            )
        }

        let azooKeyRankByText: [String: Int]? = input.azooKeyApiOrder.isEmpty
            ? nil
            : Dictionary(
                input.azooKeyApiOrder.enumerated().map { ($0.element, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
        let demotePrefixExtended = input.trigger == .explicit
        // 助詞とひらがな優先の読みでは、続きより読みそのものを上に置く（「東京」+「と」+Enter を「都庁」にしない）。
        let readingAboveContinuations = !input.continuations.isEmpty && input.hiraganaBonus != nil
            ? input.reading : nil
        let sorted = insertionOrder.compactMap { byText[$0] }.sorted { lhs, rhs in
            compare(
                lhs, rhs,
                azooKeyRankByText: azooKeyRankByText,
                demotePrefixExtended: demotePrefixExtended,
                readingAboveContinuations: readingAboveContinuations
            )
        }
        return insertUserDictPrefix(input.userDictPrefix, into: sorted, trigger: input.trigger)
    }

    /// 他のソースに無い登録語を足す。打鍵中は Enter で確定する 1 行目を変えないよう 2 行目以降（続きがあればその下）、
    /// Space では末尾に置く。履歴にある語は履歴の順位に従うので、ここでは足さない。
    private static func insertUserDictPrefix(
        _ outputs: [String],
        into sorted: [ScoredCandidate],
        trigger: CandidateListTrigger
    ) -> [ScoredCandidate] {
        var seen = Set(sorted.map(\.text))
        let added = outputs.filter { seen.insert($0).inserted }.prefix(userDictPrefixLimit).map {
            ScoredCandidate(text: $0, score: 0, source: .userDict(isExact: false))
        }
        guard trigger == .whileTyping else { return sorted + added }
        // 1 行目になる候補が無ければ出さない（AzooKey の到着前に登録語だけが 1 行目に来るのを防ぐ）。
        guard !sorted.isEmpty else { return [] }
        let lastContinuation = sorted.lastIndex {
            if case .continuation = $0.source { return true }
            return false
        }
        var result = sorted
        result.insert(contentsOf: added, at: (lastContinuation ?? 0) + 1)
        return result
    }

    /// 外来語シグナルのある読みで、AzooKey がひらがな生表記（テキスト = 読み）を
    /// 全カタカナ表記より上位に返したとき、その 2 つの位置だけを入れ替える（PLAN260929）。
    /// 辞書にない外来語（`わーくふぉるだ`）で AzooKey/Zenzai がひらがなを rank 0 に置くが、
    /// 実際の確定は 9 割以上がカタカナだったため。候補の追加・削除はしない（rejected.md P-4）。
    /// 履歴・ユーザー辞書・ひらがな優先に載った表記は `excluding` で除外され、入れ替え対象にならない。
    static func promoteKatakanaOverRawHiragana(
        _ candidates: [AzooKeyCandidate],
        reading: String,
        excluding: Set<String>
    ) -> [AzooKeyCandidate] {
        guard KanaUtils.hasLoanwordSignal(reading) else { return candidates }
        let katakana = KanaUtils.hiraganaToKatakana(reading)
        guard katakana != reading,
              !excluding.contains(reading), !excluding.contains(katakana),
              let hiraganaIndex = candidates.firstIndex(where: { $0.text == reading }),
              let katakanaIndex = candidates.firstIndex(where: { $0.text == katakana }),
              hiraganaIndex < katakanaIndex
        else { return candidates }
        var result = candidates
        result.swapAt(hiraganaIndex, katakanaIndex)
        return result
    }

    static func isHistorySource(_ source: ScoredCandidate.Source) -> Bool {
        switch source {
        case .historyExact, .historyPrefix: return true
        default: return false
        }
    }

    static func isHiraganaPreferredSource(_ source: ScoredCandidate.Source) -> Bool {
        switch source {
        case .hiraganaPreferred, .hiraganaBuiltin: return true
        default: return false
        }
    }

    /// 入力より長い読みの候補（`historyPrefix` / `userDict(isExact: false)`）。
    /// `.explicit` トリガーで exact-reading 候補より絶対下位に置くために使う。
    static func isPrefixExtendedSource(_ source: ScoredCandidate.Source) -> Bool {
        switch source {
        case .historyPrefix: return true
        case .userDict(let isExact), .continuation(let isExact): return !isExact
        default: return false
        }
    }

    private static func sourceSortKey(_ source: ScoredCandidate.Source) -> Int {
        switch source {
        case .historyExact: return 0
        case .historyPrefix: return 1
        case .userDict: return 2
        case .azooKey: return 3
        case .hiraganaPreferred: return 4
        case .hiraganaBuiltin: return 5
        case .number: return 6
        case .dateTime: return 7
        case .continuation: return 8
        }
    }

    /// スコアより先に比べる並び。続きは他のどの候補よりも上（`readingAbove` の行だけがその上）。
    private static func continuationOrder(_ candidate: ScoredCandidate, readingAbove: String?) -> Int {
        if candidate.text == readingAbove { return 0 }
        if case .continuation = candidate.source { return 1 }
        return 2
    }

    private static func compare(
        _ lhs: ScoredCandidate,
        _ rhs: ScoredCandidate,
        azooKeyRankByText: [String: Int]?,
        demotePrefixExtended: Bool,
        readingAboveContinuations: String?
    ) -> Bool {
        if demotePrefixExtended {
            let lExt = isPrefixExtendedSource(lhs.source)
            let rExt = isPrefixExtendedSource(rhs.source)
            if lExt != rExt { return !lExt }
        }
        let lo = continuationOrder(lhs, readingAbove: readingAboveContinuations)
        let ro = continuationOrder(rhs, readingAbove: readingAboveContinuations)
        if lo != ro { return lo < ro }
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        let lp = sourceSortKey(lhs.source)
        let rp = sourceSortKey(rhs.source)
        if lp != rp { return lp < rp }
        if case .azooKey(let lr) = lhs.source, case .azooKey(let rr) = rhs.source, lr != rr {
            return lr < rr
        }
        if case .historyExact = lhs.source, case .historyExact = rhs.source,
           let rankByText = azooKeyRankByText {
            switch (rankByText[lhs.text], rankByText[rhs.text]) {
            case let (la?, ra?): return la < ra
            case (.some, nil): return true
            case (nil, .some): return false
            default: break
            }
        }
        return false
    }
}
