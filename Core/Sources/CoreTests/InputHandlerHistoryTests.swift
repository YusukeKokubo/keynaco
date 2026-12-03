import XCTest
import SQLite3
@testable import KeynacoCore
@testable import KeynacoTestSupport

// See: docs/domain/glossary.md#databasemanager
// See: docs/domain/glossary.md#lastcommittedoutput

final class InputHandlerHistoryTests: InputHandlerTestCase {

    // MARK: - 変換確定と履歴記録
    // See: docs/domain/glossary.md#databasemanager

    func testHistoryRecordedAfterEnterConfirmation() {
        type(chars: "a", base: "a")
        type(chars: "i", base: "i")
        applyCandidateAction(.dismiss)  // 候補を選ばずひらがなのまま確定する
        press(keyCode: 36)  // Enter → 確定
        let hist = handler.db.exactOutputs(reading: "あい")
        XCTAssertTrue(hist.contains("あい"), "HiraganaPreferred 外のひらがな確定は履歴に記録する")
    }

    /// 同じ output が「古い短い読み」と「新しい長い読み」の 2 行に分かれていても、
    /// 古い exact 行が cutoff 未満なだけで prefix 側の候補まで消さない。
    func testStaleExactRowDoesNotHideFreshPrefixRowOfSameOutput() {
        let db = handler.db
        let now = db.nowEpoch()
        db.dispatchWrite {
            db.executeOnQueue("INSERT INTO history (input, output, count, used_at) VALUES ('とう', '東京', 1, ?)") {
                sqlite3_bind_int64($0, 1, now - 90 * 86400)
            }
            db.executeOnQueue("INSERT INTO history (input, output, count, used_at) VALUES ('とうきょう', '東京', 3, ?)") {
                sqlite3_bind_int64($0, 1, now)
            }
        }
        _ = typeAndPress("tou")
        let row = handler.candidateSession.rows.first { $0.text == "東京" }
        XCTAssertEqual(row?.source, .historyPrefix)
    }

    /// 数字候補は dedup で履歴の行に上書きされていても学習しない（行の source では判定できない）。
    func testNumberCandidateShownAsHistoryRowIsNotRecorded() {
        for c in "1234" { type(chars: String(c), base: String(c)) }
        arrangePanel(selectedRow: 0, selectedText: "1,234", explicit: true,
                     rows: [CandidateRow(text: "1,234", source: .historyExact, trimsTrailingJoshi: false)])
        handler.commitComposition(client: client, candidate: handler.candidateSession.makeContext())
        XCTAssertEqual(client.inserted, ["1,234"])
        XCTAssertTrue(handler.db.exactOutputs(reading: "1234").isEmpty)
    }

    // MARK: - ひらがなパススルーの history 記録除外

    func testHiraganaPassthroughNotRecorded() {
        handler.db.recordPrefixes(reading: "は", output: "は")
        XCTAssertTrue(handler.db.exactOutputs(reading: "は").isEmpty, "助詞パススルーは記録しない")
    }

    func testNonParticleHiraganaPassthroughIsRecorded() {
        // HiraganaPreferredBuiltins に含まれないひらがな語は記録する（「さん」「して」等）
        handler.db.recordPrefixes(reading: "して", output: "して")
        XCTAssertFalse(handler.db.exactOutputs(reading: "して").isEmpty, "助詞以外のひらがなは記録する")
    }

    // MARK: - 格助詞トリム記録

    func testTrailingParticleTrimmedOnRecord() {
        // 格助詞「が」は trim される。reading も対応部分を除去（呼び出し側が trim=true）
        handler.db.recordPrefixes(reading: "とうきょうが", output: "東京が", trimTrailingParticle: true)
        let exact = handler.db.exactOutputs(reading: "とうきょう")
        XCTAssertTrue(exact.contains("東京"), "「とうきょう」→「東京」で記録されるはず")
        let withGa = handler.db.exactOutputs(reading: "とうきょうが")
        XCTAssertTrue(withGa.isEmpty, "「とうきょうが」は記録されない")
    }

    func testNonParticleSuffixNotTrimmed() {
        // 活用語尾「る」「て」は格助詞でないので trim しない
        handler.db.recordPrefixes(reading: "でる", output: "出る")
        handler.db.recordPrefixes(reading: "おしえて", output: "教えて")
        XCTAssertFalse(handler.db.exactOutputs(reading: "でる").isEmpty, "「出る」はそのまま記録")
        XCTAssertFalse(handler.db.exactOutputs(reading: "おしえて").isEmpty, "「教えて」はそのまま記録")
    }

    func testTrimTrailingParticleHelper() {
        XCTAssertEqual(DatabaseManager.applyTrailingParticleTrim("東京が"), "東京")
        XCTAssertEqual(DatabaseManager.applyTrailingParticleTrim("何時に"), "何時")
        XCTAssertEqual(DatabaseManager.applyTrailingParticleTrim("東京より"), "東京")
        XCTAssertNil(DatabaseManager.applyTrailingParticleTrim("出る"))
        XCTAssertNil(DatabaseManager.applyTrailingParticleTrim("教えて"))
        XCTAssertNil(DatabaseManager.applyTrailingParticleTrim("東京"))
    }

    func testPrefixSearchHitsAfterParticleTrim() {
        handler.db.recordPrefixes(reading: "とうきょうが", output: "東京が", trimTrailingParticle: true)
        let results = handler.db.fetchHistoryScoredMerged(reading: "とうきょう")
        XCTAssertTrue(results.map(\.output).contains("東京"), "前方一致で「東京」がヒットするはず")
    }

    /// PLAN260710a: flag 無し（既定 false）では文字列が助詞末尾でも trim しない。
    func testAdverbLikeOutputNotTrimmedWithoutFlag() {
        handler.db.recordPrefixes(reading: "とくに", output: "特に")
        XCTAssertTrue(handler.db.exactOutputs(reading: "とくに").contains("特に"))
        XCTAssertTrue(handler.db.exactOutputs(reading: "とく").isEmpty,
                      "flag 無しでは「とく→特」に壊さない")
    }

    /// PLAN260710a: azooKey 候補の trim flag が commit まで運ばれ、履歴に反映される。
    func testCommitUsesAzooKeyTrimFlag() {
        // 特に（trim=false）
        setUpWithConverter(SnapStub(candidates: [
            AzooKeyCandidate.text("特に", shouldTrimTrailingJoshi: false),
        ]))
        typeRomaji("tokuni")
        applyCandidateAction(handler.buildCandidateList(trigger: .explicit))
        let ctxTokuni = handler.candidateSession.makeContext()
        XCTAssertFalse(ctxTokuni.selectedShouldTrimTrailingJoshi)
        handler.commitComposition(client: client, candidate: ctxTokuni)
        XCTAssertTrue(handler.db.exactOutputs(reading: "とくに").contains("特に"))
        XCTAssertTrue(handler.db.exactOutputs(reading: "とく").isEmpty)

        // 東京まで（trim=true）
        setUpWithConverter(SnapStub(candidates: [
            AzooKeyCandidate.text("東京まで", shouldTrimTrailingJoshi: true),
        ]))
        typeRomaji("toukyoumade")
        applyCandidateAction(handler.buildCandidateList(trigger: .explicit))
        let ctxMade = handler.candidateSession.makeContext()
        XCTAssertTrue(ctxMade.selectedShouldTrimTrailingJoshi)
        handler.commitComposition(client: client, candidate: ctxMade)
        XCTAssertTrue(handler.db.exactOutputs(reading: "とうきょう").contains("東京"))
        XCTAssertTrue(handler.db.exactOutputs(reading: "とうきょうまで").isEmpty)
    }

    func testNonParticleEndingPreserved() {
        // 非格助詞末尾の output はそのまま記録
        handler.db.recordPrefixes(reading: "わたしたち", output: "私たち")
        let r = handler.db.exactOutputs(reading: "わたしたち")
        XCTAssertTrue(r.contains("私たち"), "格助詞以外の末尾はそのまま記録")
    }

    func testHiraganaToKanjiIsRecorded() {
        handler.db.recordPrefixes(reading: "は", output: "葉")
        XCTAssertFalse(handler.db.exactOutputs(reading: "は").isEmpty, "「は」→「葉」は変換なので記録する")
    }

    func testKatakanaOutputIsRecorded() {
        handler.db.recordPrefixes(reading: "ひらがな", output: "ヒラガナ")
        XCTAssertFalse(handler.db.exactOutputs(reading: "ひらがな").isEmpty, "カタカナ変換は記録する")
    }

    func testHistoryRecordedAfterCandidateSelectionAndEnter() {
        type(chars: "a", base: "a")
        press(keyCode: 36, candidateVisible: true, selectedRow: 1, selectedText: "阿")
        let hist = handler.db.exactOutputs(reading: "あ")
        XCTAssertTrue(hist.contains("阿"), "候補選択→Enter 確定後に変換結果が履歴として記録されるはず")
    }

    func testExactMatchHistoryShownBeyondTopThreeSlots() {
        handler.db.record(input: "かんじ", output: "漢字")
        handler.db.record(input: "かんじ", output: "漢字")
        handler.db.record(input: "かんじ", output: "完治")
        handler.db.record(input: "かんじ", output: "完治")
        handler.db.record(input: "かんじる", output: "幹事")
        handler.db.record(input: "かんじ", output: "感じ")

        typeRomaji("kanzi")
        let (_, action) = press(keyCode: 49)
        guard let payload = action.showPayload else {
            XCTFail(".show を返すはず: \(action)"); return
        }
        XCTAssertTrue(
            payload.candidates.contains("感じ"),
            "読み完全一致の履歴は top3 枠外でも候補に載るはず: \(payload.candidates)"
        )
        XCTAssertTrue(payload.candidates.contains("感じ"))
        if let idx = payload.candidates.firstIndex(of: "感じ") {
            XCTAssertTrue(CandidateScoreBuilder.isHistorySource(handler.candidateSession.rows[idx].source!))
        }
        if let otherIdx = payload.candidates.firstIndex(of: "幹事"),
           let kanjiIdx = payload.candidates.firstIndex(of: "感じ") {
            XCTAssertLessThan(kanjiIdx, otherIdx, "読み完全一致は前方一致のみの履歴より先に並ぶ")
        }
    }

    func testConversionHistoryBoostsNextConversion() {
        typeRomaji("toukyou")
        press(keyCode: 36, candidateVisible: true, selectedText: "東京")
        press(keyCode: 53)  // Escape で候補ウィンドウを閉じる
        typeRomaji("toukyou")
        let (_, action) = press(keyCode: 49)
        guard let payload = action.showPayload else {
            XCTFail(".show を返すはず"); return
        }
        XCTAssertTrue(payload.candidates.contains("東京"),
                      "前回確定した「東京」が次回変換で履歴候補として現れるはず")
    }

    // MARK: - 読み前方一致による履歴ヒット（recordPrefixes は最長読み1行に統合）
    // 前方一致検索は fetchHistoryScoredMerged の LIKE クエリが担う。

    func testPrefixRecord() {
        handler.db.recordPrefixes(reading: "とうきょう", output: "東京")

        XCTAssertEqual(handler.db.exactOutputs(reading: "とうきょう"), ["東京"], "フル読みで exact ヒット")
        XCTAssertTrue(handler.db.exactOutputs(reading: "とうきょ").isEmpty, "フル読み以外は exact ヒットしない")

        // LIKE 前方一致では候補が出る
        let merged = handler.db.fetchHistoryScoredMerged(reading: "とうきょ").map(\.output)
        XCTAssertTrue(merged.contains("東京"), "prefix LIKE で前方一致ヒット")
    }

    func testPrefixRecordSkipsASCII() {
        handler.db.recordPrefixes(reading: "github", output: "GitHub")

        XCTAssertEqual(handler.db.exactOutputs(reading: "github"), ["GitHub"], "フル読みは記録される")
        XCTAssertTrue(handler.db.exactOutputs(reading: "githu").isEmpty, "プレフィックスはexactヒットしない")
    }

    func testPrefixRecordViaCommit() {
        // 通常確定パスで recordPrefixes が呼ばれ、LIKE 検索で候補が出ることを確認
        typeRomaji("toukyou")
        press(keyCode: 36, candidateVisible: true, selectedRow: 0, selectedText: "東京")

        // exact ではヒットしない
        XCTAssertTrue(handler.db.exactOutputs(reading: "とうきょ").isEmpty, "prefix の exact ヒットは記録しない")
        // scoredMerged の LIKE パスでヒットする
        let merged = handler.db.fetchHistoryScoredMerged(reading: "とうきょ").map(\.output)
        XCTAssertTrue(merged.contains("東京"), "確定後、LIKE 前方一致で履歴ヒットするはず")
    }

    /// **不変条件回帰テスト**: `fetchHistoryScoredMerged` は異なる読み長の同 output 行を
    /// `SUM` で合算する。`MAX` 等に書き換わると、長い読みで確定した実績が短い読みの prefix 検索に
    /// 寄与しなくなり履歴ランキングが壊れる。
    ///
    /// 2 行を `prefix` で合致させて SUM が 1 行ぶんを超えることを境界で守る。
    func testScoredMergedSumsAcrossDifferentReadingLengths() {
        let t0: Int64 = 1_700_000_000
        handler.db.clock = { t0 }

        // 同じ output「東」を別読みで 2 行記録（INSERT で別行になる）
        handler.db.record(input: "とう", output: "東")
        handler.db.record(input: "とうきょう", output: "東")

        // 両行とも `LIKE 'とう%'` でヒットする
        let merged = handler.db.fetchHistoryScoredMerged(reading: "とう")
        guard let touEntry = merged.first(where: { $0.output == "東" }) else {
            XCTFail("「東」が prefix 検索でヒットしなかった: \(merged)"); return
        }

        // recencyExpr: 1 行 = count * (1.0 + recencyShortBonus) = 1 * 3.0 = 3.0
        // SUM (2 行) ≈ 6.0、MAX (1 行) ≈ 3.0
        // 境界を 4.0 に置けば MAX 化への退行を確実に検出できる
        XCTAssertGreaterThan(
            touEntry.score, 4.0,
            "異なる読み長の同 output は SUM で合算されるはず（MAX に書き換わると壊れる）: score=\(touEntry.score)"
        )
    }

    // MARK: - ネガティブフィードバック（確定直後 Backspace でカウント減算）
    // See: docs/domain/glossary.md#databasemanager

    func testNegativeFeedbackDecreasesCount() {
        // 事前に count=1 のエントリを作成
        handler.db.recordPrefixes(reading: "あ", output: "阿")

        // 確定（recordPrefixes が呼ばれ count=2）
        type(chars: "a", base: "a")
        press(keyCode: 36, candidateVisible: true, selectedRow: 1, selectedText: "阿")

        // 確定直後 Backspace → penalizeAll で history count -1 → 1
        press(keyCode: 51)

        let entries = handler.db.fetchAllHistory()
        let entry = entries.first(where: { $0.input == "あ" && $0.output == "阿" })
        XCTAssertNotNil(entry, "ペナルティ後もエントリが残るはず")
        XCTAssertEqual(entry?.count, 1, "penalizeAll で history のカウントが 1 減るはず")
    }

    func testNegativeFeedbackDeletesWhenCountReachesZero() {
        // 事前登録なし（count=0 から確定で count=1 になる）
        type(chars: "a", base: "a")
        press(keyCode: 36, candidateVisible: true, selectedRow: 1, selectedText: "阿")

        // 確定直後 Backspace → penalizeAll → count=0 → DELETE
        press(keyCode: 51)

        let hist = handler.db.exactOutputs(reading: "あ")
        XCTAssertFalse(hist.contains("阿"), "count <= 0 でエントリが削除されるはず")
    }

    func testNegativeFeedbackNotTriggeredAfterOtherKey() {
        // 確定 (count=1)
        type(chars: "a", base: "a")
        press(keyCode: 36, candidateVisible: true, selectedRow: 1, selectedText: "阿")

        // 別キー打鍵 → lastConfirmedContext をクリア
        press(keyCode: 36)  // Enter（composingText なし → pass-through、かつ lastConfirmedContext = nil）

        // Backspace → penalize されない
        press(keyCode: 51)

        let hist = handler.db.exactOutputs(reading: "あ")
        XCTAssertTrue(hist.contains("阿"), "別キー後の Backspace では penalize されないはず")
    }

    func testSecondBackspaceDoesNotPenalizeAgain() {
        handler.db.record(input: "あ", output: "阿")
        handler.lastConfirmedContext = LastConfirmedContext(
            input: "あ", output: "阿"
        )
        _ = press(keyCode: 51)
        XCTAssertTrue(handler.db.exactOutputs(reading: "あ").isEmpty)
        // 1 回目で lastConfirmedContext は消えている
        _ = press(keyCode: 51)
        // 二重にエラーにならなければよい（空のペナルティ呼び出しはしない）
    }

    // MARK: - 改行による committedHistory クリア

    func testEnterWithoutCompositionClearsCommittedHistory() {
        // 単語を確定して history を積む
        typeRomaji("kyou")
        press(keyCode: 36, candidateVisible: true, selectedText: "今日")
        press(keyCode: 53)  // Escape で候補ウィンドウを閉じる
        XCTAssertFalse(handler.committedHistory.isEmpty, "確定後は committedHistory に積まれているはず")

        // 組成なしで Enter（改行）→ クリアされる
        press(keyCode: 36)
        XCTAssertTrue(handler.committedHistory.isEmpty, "組成なし Enter で committedHistory がクリアされるはず")
    }

    func testEnterWithCompositionDoesNotClearCommittedHistory() {
        // 先に1語確定しておく
        typeRomaji("kyou")
        press(keyCode: 36, candidateVisible: true, selectedText: "今日")
        press(keyCode: 53)

        // 組成中に Enter → 組成を確定するだけで history はクリアしない
        typeRomaji("ha")
        press(keyCode: 36)
        XCTAssertFalse(handler.committedHistory.isEmpty, "組成あり Enter は文区切りではないので history を残すはず")
    }

    func testLastCommittedOutputNilAfterNewline() {
        // 「今日」を確定 → committedHistory.last が設定される
        typeRomaji("kyou")
        press(keyCode: 36, candidateVisible: true, selectedText: "今日")
        press(keyCode: 53)
        XCTAssertEqual(handler.committedHistory.last, "今日")

        // 組成なし Enter（改行）→ committedHistory がクリアされ committedHistory.last が nil になる
        let passthrough = press(keyCode: 36)
        XCTAssertFalse(passthrough.consumed, "空組成 Enter はホストへ渡す")
        XCTAssertTrue(handler.leftContextIMKCache.isInvalidated,
                      "InputController は未消費でも surrounding キャッシュを捨てる必要がある")
        XCTAssertNil(handler.committedHistory.last, "改行後は committedHistory.last が nil になるはず")
    }

    // MARK: - 句読点確定による committedHistory クリア

    func testPeriodDirectInputClearsCommittedHistory() {
        // 「今日」を確定して history を積む
        typeRomaji("kyou")
        press(keyCode: 36, candidateVisible: true, selectedText: "今日")
        press(keyCode: 53)
        XCTAssertFalse(handler.committedHistory.isEmpty)

        // 全角「。」を直接入力（handleNonAsciiChar 経由）→ sentenceTerminator でクリアされるはず
        type(chars: "。", base: "。")
        XCTAssertTrue(handler.committedHistory.isEmpty, "「。」直接入力で committedHistory がクリアされるはず")
    }

    func testPeriodViaBracketModeDoesNotImmediatelyClearCommittedHistory() {
        // 「今日」を確定して history を積む
        typeRomaji("kyou")
        press(keyCode: 36, candidateVisible: true, selectedText: "今日")
        press(keyCode: 53)
        XCTAssertFalse(handler.committedHistory.isEmpty)

        // "." → bracketOptions モード（markedText="。"）→ 確定前は history を残す
        type(chars: ".", base: ".")
        XCTAssertFalse(handler.committedHistory.isEmpty, "bracketOptions 表示中は history を残す")
    }

    func testCommaViaRomajiMappingDoesNotClearCommittedHistory() {
        // 「今日」を確定して history を積む
        typeRomaji("kyou")
        press(keyCode: 36, candidateVisible: true, selectedText: "今日")
        press(keyCode: 53)
        XCTAssertFalse(handler.committedHistory.isEmpty)

        // "," → "、"（読点は sentenceTerminator ではない）→ history は残る
        type(chars: ",", base: ",")
        XCTAssertFalse(handler.committedHistory.isEmpty, "「、」は文区切りではないので history を残すはず")
    }

    func testEnterInAsciiModeClearsCommittedHistory() {
        // 「今日」を確定して history を積む
        typeRomaji("kyou")
        press(keyCode: 36, candidateVisible: true, selectedText: "今日")
        press(keyCode: 53)
        XCTAssertFalse(handler.committedHistory.isEmpty)

        // 英数キー（keyCode 102）で ASCII モードへ
        press(keyCode: 102)
        XCTAssertTrue(handler.isAsciiMode)

        // ASCII モード中に Enter → committedHistory がクリアされるはず
        press(keyCode: 36)
        XCTAssertTrue(handler.committedHistory.isEmpty, "ASCII モード中の Enter で committedHistory がクリアされるはず")
    }

    // MARK: - committedHistory（旧 SkipBigramTests より移設）

    func testCommittedHistoryCapAt5() {
        for i in 0..<6 {
            handler.commitText(text: "word\(i)", client: client)
        }
        XCTAssertEqual(handler.committedHistory.last, "word5")
        XCTAssertFalse(handler.committedHistory.contains("word0"))
        XCTAssertEqual(handler.committedHistory.count, 5)
    }

    func testSentenceTerminatorClearsHistory() {
        handler.commitText(text: "日本語", client: client)
        handler.commitText(text: "。", client: client)
        XCTAssertTrue(handler.committedHistory.isEmpty)
    }

    func testSentenceTerminatorClearsCommittedOutputs() {
        handler.commitText(text: "昨日", client: client)
        handler.commitText(text: "東京", client: client)
        XCTAssertEqual(handler.committedHistory.last, "東京")
        XCTAssertEqual(handler.committedHistory.count, 2)

        handler.commitText(text: "。", client: client)
        XCTAssertTrue(handler.committedHistory.isEmpty)
        XCTAssertNil(handler.committedHistory.last)
    }

    func testSentenceTerminatorPreventsCrossSentenceContext() {
        handler.commitText(text: "東京", client: client)
        handler.commitText(text: "。", client: client)
        handler.commitText(text: "大阪", client: client)
        XCTAssertEqual(handler.committedHistory.last, "大阪")
        XCTAssertEqual(handler.committedHistory, ["大阪"])
    }

    // MARK: - sessionTextBuffer

    func testSessionTextBufferNotResetBySentenceTerminator() {
        handler.commitText(text: "報告", client: client)
        handler.commitText(text: "。", client: client)
        XCTAssertTrue(handler.committedHistory.isEmpty)
        XCTAssertEqual(handler.sessionTextBuffer, "報告。")
    }

    func testSessionTextBufferTruncatesAt50() {
        let long = String(repeating: "あ", count: 40)
        handler.commitText(text: long, client: client)
        handler.commitText(text: String(repeating: "い", count: 20), client: client)
        XCTAssertEqual(handler.sessionTextBuffer.count, 50)
        XCTAssertTrue(handler.sessionTextBuffer.hasSuffix("い"))
    }

    func testSessionTextBufferSkipsReadingPunctuations() {
        handler.commitText(text: "東京", client: client)
        handler.commitText(text: "、", client: client)
        XCTAssertEqual(handler.sessionTextBuffer, "東京")
    }

    func testSessionTextBufferClearedOnAsciiEnter() {
        handler.commitText(text: "word", client: client)
        handler.isAsciiMode = true
        press(keyCode: 36)
        XCTAssertEqual(handler.sessionTextBuffer, "")
    }

    func testSessionTextBufferClearedOnBareEnter() {
        handler.commitText(text: "報告", client: client)
        press(keyCode: 36)
        XCTAssertEqual(handler.sessionTextBuffer, "")
    }

    // MARK: - explicit 初期行（打鍵中はスコア順先頭）

    func testWhileTyping_prefixHistoryUsesScoreOrder() {
        setUpWithConverter(SnapStub(["ダケンス", "打鍵末"]))
        handler.db.recordPrefixes(reading: "だけんすうげん", output: "打鍵数削減")
        handler.db.updatePOSClassification(output: "打鍵数削減", pos: "noun", lcid: 1285)

        typeRomaji("dakensu")
        guard let payload = handler.buildCandidateList(trigger: .whileTyping).showPayload else {
            XCTFail("候補を出すはず"); return
        }
        XCTAssertEqual(
            payload.candidates[0],
            "打鍵数削減",
            "スコア順先頭の前方一致履歴に初期フォーカスするはず: \(payload.candidates)"
        )
    }

    func testExplicit_demotesPrefixHistoryBelowExactReading() {
        setUpWithConverter(SnapStub(["ダケンス", "打鍵末"]))
        handler.db.recordPrefixes(reading: "だけんすうげん", output: "打鍵数削減")
        handler.db.updatePOSClassification(output: "打鍵数削減", pos: "noun", lcid: 1285)

        typeRomaji("dakensu")
        guard let payload = handler.buildCandidateList(trigger: .explicit).showPayload else {
            XCTFail("候補を出すはず"); return
        }
        // feedback-space-explicit-exact: `.explicit`（Space）では入力より長い読みの
        // 候補（`historyPrefix:打鍵数削減` 読み「だけんすうげん」）は exact-reading
        // 候補（azooKey の ダケンス・打鍵末。読み「だけんす」そのもの）より下位に
        // 置く。「Space = 今の入力での変換を期待」という user の意思表示に合わせる。
        XCTAssertEqual(
            payload.candidates[0],
            "ダケンス",
            ".explicit では exact-reading top（azooKey rank 0）が row 0: \(payload.candidates)"
        )
        guard let idxDaken = payload.candidates.firstIndex(of: "打鍵数削減"),
              let idxKatakana = payload.candidates.firstIndex(of: "ダケンス") else {
            XCTFail("両方とも候補に含まれるはず: \(payload.candidates)")
            return
        }
        XCTAssertGreaterThan(
            idxDaken, idxKatakana,
            "打鍵数削減（historyPrefix）は ダケンス（azooKey, exact-reading）より下: \(payload.candidates)"
        )
    }
}
