import Foundation
import SQLite3

extension DatabaseManager {
    /// 確定した瞬間に続きを出すのに要る確定回数。1 回だけの語まで出すと、続きが要らない場面の Enter を奪う。
    static let continuationImmediateMinCount = 2

    /// `output` の確定直後に続きうる語の残りを、スコア降順・表記の重複なしで返す。
    /// 助詞などの機能語と 1 モーラの確定は、たまたま同じ文字で始まる語（「で」→「できる」）を拾うので対象外。
    func fetchContinuations(reading: String, output: String) -> [Continuation] {
        guard KanaUtils.moraCount(in: reading) >= 2,
              !reading.allSatisfy(\.isASCII),
              HiraganaPreferredBuiltins.words[output] == nil else { return [] }
        let found = dbQueue.sync { () -> [Continuation] in
            let committed = self.fullReadingOnQueue(reading: reading, output: output)
            return self.historyContinuationsOnQueue(reading: committed, output: output)
                + self.userDictContinuationsOnQueue(reading: committed, output: output)
        }
        var seen: Set<String> = []
        return found.sorted { $0.score > $1.score }.filter { seen.insert($0.text).inserted }
    }

    /// 前方一致候補を途中の読みで確定したとき（`ありがと` → ありがとう）、履歴にある最長の読みへ直す。
    /// 途中の読みのままだと残りの読みの切れ目がずれる。
    private func fullReadingOnQueue(reading: String, output: String) -> String {
        queryStringsOnQueue("SELECT input FROM history WHERE output = ?") { self.bindText($0, 1, output) }
            .filter { Self.isReadingPrefix(reading, of: $0) && !Self.isTruncationCommit(reading: $0, output: output) }
            .max { $0.count < $1.count } ?? reading
    }

    private func historyContinuationsOnQueue(reading: String, output: String) -> [Continuation] {
        guard let stmt = cachedStmt(for: """
        SELECT input, output, count, (\(Self.recencyExpr)) AS s FROM history
        WHERE input > ? AND input < ? AND substr(output, 1, length(?)) = ?
        ORDER BY s DESC
        LIMIT 20
        """) else { return [] }
        bindRecency(stmt, at: 1, now: nowEpoch())
        bindContinuationRange(stmt, at: 3, reading: reading, output: output)
        defer { sqlite3_reset(stmt) }
        var results: [Continuation] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let i = sqlite3_column_text(stmt, 0), let o = sqlite3_column_text(stmt, 1) else { continue }
            let score = sqlite3_column_double(stmt, 3)
            guard score >= CandidateScoreBuilder.historyScoreCutoff else { break }
            if let continuation = Continuation(
                wholeReading: String(cString: i), wholeText: String(cString: o),
                committedReading: reading, committedText: output,
                score: score,
                showsImmediately: Int(sqlite3_column_int(stmt, 2)) >= Self.continuationImmediateMinCount
            ) { results.append(continuation) }
        }
        return results
    }

    private func userDictContinuationsOnQueue(reading: String, output: String) -> [Continuation] {
        guard let stmt = cachedStmt(for: """
        SELECT input, output FROM user_dict
        WHERE input > ? AND input < ? AND substr(output, 1, length(?)) = ?
        ORDER BY id ASC
        LIMIT 20
        """) else { return [] }
        bindContinuationRange(stmt, at: 1, reading: reading, output: output)
        defer { sqlite3_reset(stmt) }
        var results: [Continuation] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let i = sqlite3_column_text(stmt, 0), let o = sqlite3_column_text(stmt, 1) else { continue }
            if let continuation = Continuation(
                wholeReading: String(cString: i), wholeText: String(cString: o),
                committedReading: reading, committedText: output,
                score: CandidateScoreBuilder.userDictExactScore, showsImmediately: true
            ) { results.append(continuation) }
        }
        return results
    }

    /// `input` の前方一致を UNIQUE(input, output) の索引で引ける範囲にする（LIKE は索引に乗らない）。
    private func bindContinuationRange(_ stmt: OpaquePointer?, at index: Int32, reading: String, output: String) {
        bindText(stmt, index, reading)
        bindText(stmt, index + 1, reading + "\u{10FFFF}")
        bindText(stmt, index + 2, output)
        bindText(stmt, index + 3, output)
    }
}
