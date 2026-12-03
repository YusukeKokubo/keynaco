import XCTest
@testable import KeynacoCore
@testable import KeynacoTestSupport

final class RomajiConverterTests: XCTestCase {

    private func assertConvert(_ input: String, converted: String, pending: String,
                                file: StaticString = #file, line: UInt = #line) {
        let result = RomajiConverter.convert(input)
        XCTAssertEqual(result.converted, converted, "converted mismatch for \"\(input)\"", file: file, line: line)
        XCTAssertEqual(result.pending, pending, "pending mismatch for \"\(input)\"", file: file, line: line)
        assertTypedKeyByKey(input, converted: converted, pending: pending, file: file, line: line)
    }

    /// IME には 1 キーずつ届くので、同じ入力を InputHandler に 1 打鍵ずつ流しても同じ組成になることを確かめる。
    /// 文字列をまとめて変換するだけでは、打鍵ごとの経路（英単語扱い等）での退行を見逃す（`kq` → `kqka` の実例）。
    private func assertTypedKeyByKey(_ input: String, converted: String, pending: String,
                                     file: StaticString, line: UInt) {
        guard input.allSatisfy({ ("a"..."z").contains($0) || $0 == "-" }) else { return }
        var handler = InputHandler(db: DatabaseManager(inMemory: true))
        let client = MockTextClient()
        for c in input {
            _ = handler.handle(keyCode: 0, characters: String(c), baseCharacters: String(c),
                               modifiers: [], client: client)
        }
        XCTAssertEqual(handler.state.composedHiragana, converted,
                       "key-by-key composed mismatch for \"\(input)\"", file: file, line: line)
        XCTAssertEqual(handler.state.pendingRomaji, pending,
                       "key-by-key pending mismatch for \"\(input)\"", file: file, line: line)
    }

    // MARK: - 基本的な変換

    /// 表に無い打ち間違い（`kq`）は素の英字で出し、後ろの打鍵は普通に変換する。
    /// 先頭の 1 文字が prefix だからといって残り全部を pending に留めない。
    func testTypoDoesNotKeepFollowingInputPending() {
        assertConvert("kq", converted: "kq", pending: "")
        assertConvert("kqkakikuke", converted: "kqかきくけ", pending: "")
        assertConvert("kqk", converted: "kq", pending: "k")
    }

    func testVowels() {
        assertConvert("a", converted: "あ", pending: "")
        assertConvert("i", converted: "い", pending: "")
        assertConvert("u", converted: "う", pending: "")
        assertConvert("e", converted: "え", pending: "")
        assertConvert("o", converted: "お", pending: "")
    }

    func testBasicConsonantVowel() {
        assertConvert("ka", converted: "か", pending: "")
        assertConvert("shi", converted: "し", pending: "")
        assertConvert("tsu", converted: "つ", pending: "")
        assertConvert("fu", converted: "ふ", pending: "")
        assertConvert("chi", converted: "ち", pending: "")
    }

    func testMultipleCharacters() {
        assertConvert("kaigi", converted: "かいぎ", pending: "")
        assertConvert("sushi", converted: "すし", pending: "")
        assertConvert("toukyou", converted: "とうきょう", pending: "")
        assertConvert("tokyo", converted: "ときょ", pending: "")
        assertConvert("arigatou", converted: "ありがとう", pending: "")
    }

    // MARK: - pending（未確定）

    func testPendingConsonant() {
        assertConvert("k", converted: "", pending: "k")
        assertConvert("sh", converted: "", pending: "sh")
        assertConvert("ch", converted: "", pending: "ch")
        assertConvert("ts", converted: "", pending: "ts")
    }

    func testPartialInput() {
        assertConvert("kaig", converted: "かい", pending: "g")
        assertConvert("sush", converted: "す", pending: "sh")
    }

    // MARK: - っ（促音）

    func testDoubleConsonant() {
        assertConvert("kka", converted: "っか", pending: "")
        assertConvert("tta", converted: "った", pending: "")
        assertConvert("ssh", converted: "っ", pending: "sh")
        assertConvert("sakka", converted: "さっか", pending: "")
        assertConvert("motto", converted: "もっと", pending: "")
    }

    // MARK: - ん

    func testNBeforeConsonant() {
        assertConvert("nk", converted: "ん", pending: "k")
        assertConvert("nm", converted: "ん", pending: "m")
        assertConvert("kantan", converted: "かんた", pending: "n")
    }

    func testNBeforeVowel() {
        assertConvert("na", converted: "な", pending: "")
        assertConvert("ni", converted: "に", pending: "")
        assertConvert("kana", converted: "かな", pending: "")
    }

    func testNN() {
        assertConvert("nn", converted: "ん", pending: "")
        assertConvert("nnna", converted: "んな", pending: "")
        assertConvert("nnn", converted: "ん", pending: "n")
        assertConvert("nnny", converted: "ん", pending: "ny")
        assertConvert("nnnya", converted: "んにゃ", pending: "")
    }

    func testNAlone() {
        assertConvert("n", converted: "", pending: "n")
        assertConvert("kan", converted: "か", pending: "n")
    }

    // MARK: - 拗音

    func testYouon() {
        assertConvert("kya", converted: "きゃ", pending: "")
        assertConvert("sho", converted: "しょ", pending: "")
        assertConvert("chu", converted: "ちゅ", pending: "")
        assertConvert("nya", converted: "にゃ", pending: "")
        assertConvert("ryo", converted: "りょ", pending: "")
    }

    // MARK: - forceFinalize

    func testForceFinalizeN() {
        XCTAssertEqual(RomajiConverter.forceFinalize("n"), "ん")
        XCTAssertEqual(RomajiConverter.forceFinalize(""), "")
    }

    func testForceFinalizeOther() {
        XCTAssertEqual(RomajiConverter.forceFinalize("k"), "k")
        XCTAssertEqual(RomajiConverter.forceFinalize("sh"), "sh")
    }

    // MARK: - 外来音

    func testForeignSounds() {
        // ゔ行
        assertConvert("va", converted: "ゔぁ", pending: "")
        assertConvert("vi", converted: "ゔぃ", pending: "")
        assertConvert("vu", converted: "ゔ",   pending: "")
        assertConvert("ve", converted: "ゔぇ", pending: "")
        assertConvert("vo", converted: "ゔぉ", pending: "")
        // でぃ / でゅ
        assertConvert("dhi", converted: "でぃ", pending: "")
        assertConvert("dhu", converted: "でゅ", pending: "")
        // てゅ
        assertConvert("thu", converted: "てゅ", pending: "")
        // つぁ行
        assertConvert("tsa", converted: "つぁ", pending: "")
        assertConvert("tse", converted: "つぇ", pending: "")
        assertConvert("tso", converted: "つぉ", pending: "")
        // ウ行拡張
        assertConvert("wi",  converted: "うぃ", pending: "")
        assertConvert("we",  converted: "うぇ", pending: "")
        assertConvert("who", converted: "うぉ", pending: "")
    }

    // MARK: - エッジケース

    func testSpacePassesThrough() {
        // スペースはローマ字テーブルに存在しないため converted にそのまま出力される。
        // InputController はスペースを addRomaji に渡す前に捕捉しなければならない。
        // （渡すと composedHiragana にスペースが混入する）
        assertConvert(" ", converted: " ", pending: "")
    }

    func testLongSentence() {
        assertConvert("konnnichiwa", converted: "こんにちわ", pending: "")
    }

    func testHyphenToLongVowel() {
        assertConvert("ra-men", converted: "らーめ", pending: "n")
    }
}
