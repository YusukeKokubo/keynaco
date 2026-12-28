import XCTest
@testable import KeynacoCore
@testable import KeynacoTestSupport

/// 「Enter で確定するのは、今見えとるもの」を小さいキー集合の全打鍵列で確かめる。
/// 例を手で選ぶと `ri-` + `n` + Enter（7426d5f）や括弧の連打のような組み合わせを見落とすので、長さ 4 まで総当たりする。
/// 本番と同じく打鍵中の候補は非同期で届く。`arrive` は預かった取得をその時点で届ける出来事で、届く順序も総当たりに入る。
@MainActor
final class EnterCommitsShownTextTests: XCTestCase {
    private enum Key: String, CaseIterable, CustomStringConvertible {
        case a, k, n, comma = ",", space = "␣", down = "↓", up = "↑", backspace = "⌫", escape = "⎋", reconvert = "⟲", arrive = "★"

        var description: String { rawValue }

        var stroke: InputEngine.KeyStroke? {
            switch self {
            case .arrive: nil
            case .a, .k, .n: .init(keyCode: 0, characters: rawValue, baseCharacters: rawValue, modifiers: [])
            case .comma: .init(keyCode: 43, characters: ",", baseCharacters: ",", modifiers: [])
            case .space: .init(keyCode: KeyCode.space, characters: " ", baseCharacters: " ", modifiers: [])
            case .down: .init(keyCode: KeyCode.downArrow, characters: nil, baseCharacters: nil, modifiers: [])
            case .up: .init(keyCode: KeyCode.upArrow, characters: nil, baseCharacters: nil, modifiers: [])
            case .backspace: .init(keyCode: KeyCode.backspace, characters: "\u{08}", baseCharacters: "\u{08}", modifiers: [])
            case .reconvert: .init(keyCode: 15, characters: "\u{12}", baseCharacters: "R", modifiers: [.control, .shift])
            case .escape: .init(keyCode: KeyCode.escape, characters: nil, baseCharacters: nil, modifiers: [])
            }
        }
    }

    private static let enter = InputEngine.KeyStroke(keyCode: KeyCode.enter, characters: "\r", baseCharacters: "\r", modifiers: [])
    private static let environment = InputEngine.Environment(
        resolveLeftContext: { _, _ in .empty },
        surroundingSnapshot: { nil },
        renderCandidates: { _, _ in }
    )

    func testEnterCommitsWhatIsShownForEveryShortKeySequence() async {
        var violations: [String] = []
        for keys in Self.sequences(upTo: 4) {
            violations += await Self.pressEnter(after: keys).violations
        }
        XCTAssertTrue(violations.isEmpty, "\(violations.count) 件:\n" + violations.prefix(10).joined(separator: "\n"))
    }

    /// 明示選択中に未吸収ローマ字があると、marked は「候補+ローマ字」なのに Enter は候補だけ確定してローマ字が消える。
    /// `aak` と速く打つと「ああ」の候補が `k` のあとに届き（子音キーは取得を生かす）、そこで ↓ を押すと起きる。
    /// df7dc2e の「Enter は見えとる候補行で確定」の延長として今はこの挙動。変えるならこのテストと上の総当たりの除外を直す。
    func testEnterInExplicitSelectionDropsPendingRomaji() async {
        let result = await Self.pressEnter(after: [.a, .a, .k, .arrive, .down])
        XCTAssertEqual(result.marked, "字ああk")
        XCTAssertEqual(result.committed, "字ああ")
    }

    private static func sequences(upTo length: Int) -> [[Key]] {
        var all: [[Key]] = [[]]
        var frontier: [[Key]] = [[]]
        for _ in 0..<length {
            frontier = frontier.flatMap { prefix in Key.allCases.map { prefix + [$0] } }
            all += frontier
        }
        return all
    }

    private static func pressEnter(after keys: [Key]) async -> (marked: String, committed: String, violations: [String]) {
        let db = DatabaseManager(inMemory: true)
        db.seedHiraganaPreferredWords()
        let engine = InputEngine(handler: InputHandler(db: db, azooKeyConverter: ReadingEchoStub()))
        engine.activate()
        engine.handler.ignoreNextModeSwitch = false
        engine.scheduler.holdsFetchUntilReleased = true
        engine.handler.rememberForReconversion(CommittedWord(output: "元", reading: "ああ"))
        let client = DocumentTextClient("元")
        for key in keys {
            if let stroke = key.stroke {
                _ = engine.keyDown(stroke, client: client, environment: environment)
                client.endKeyDown()
            } else {
                await engine.scheduler.releaseHeldFetch()
            }
        }

        let session = engine.handler.candidateSession
        let state = engine.handler.state
        let marked = client.markedText
        let documentBefore = client.document
        _ = engine.keyDown(enter, client: client, environment: environment)
        let committed = String(client.document.dropFirst(documentBefore.count))

        let label = "\(keys.map(\.description).joined()) marked=\(marked) committed=\(committed)"
        var violations: [String] = []
        let markedForState = MarkedTextSync.resolve(
            isBracketMode: session.isBracketMode,
            candidateVisible: session.isVisible,
            isExplicitlySelected: session.isExplicitlySelected,
            composedHiragana: state.composedHiragana,
            pendingRomaji: state.pendingRomaji,
            composingText: state.composingText,
            selectedCandidate: session.selectedText
        )
        if marked != markedForState { violations.append("入力欄の marked が今の状態からずれとる: \(label) expected=\(markedForState)") }
        if session.isVisible, let highlighted = session.selectedText {
            if committed != highlighted { violations.append("ハイライト行と違うものを確定: \(label) highlighted=\(highlighted)") }
            let markedShowsCandidate = session.isBracketMode || (session.isExplicitlySelected && state.pendingRomaji.isEmpty)
            if markedShowsCandidate, marked != committed { violations.append("見えとる marked と確定が違う: \(label)") }
        } else {
            let expected = state.composedHiragana + RomajiConverter.forceFinalize(state.pendingRomaji)
            if committed != expected { violations.append("候補なしの確定が組成と違う: \(label) expected=\(expected)") }
        }
        return (marked, committed, violations)
    }
}

/// 本番の converter と同じく、取得した読みをキャッシュし、より短い読みのキャッシュを暫定表示に流用させる。
final class ReadingEchoStub: BaseAzooKeyStub, @unchecked Sendable {
    private var fetched: [String: [AzooKeyCandidate]] = [:]

    override func requestCandidates(hiragana: String, leftSideContext: String?, richCandidates: Bool) -> [AzooKeyCandidate] {
        let candidates = ["漢\(hiragana)", "字\(hiragana)"].map { AzooKeyCandidate.text($0) }
        fetched[hiragana] = candidates
        return candidates
    }

    override func peekCachedCandidates(hiragana: String, leftSideContext: String?, richCandidates: Bool) -> AzooKeyCachePeek? {
        if let exact = fetched[hiragana] { return AzooKeyCachePeek(candidates: exact, match: .exact) }
        guard let longest = fetched.filter({ hiragana.hasPrefix($0.key) }).max(by: { $0.key.count < $1.key.count }) else { return nil }
        return AzooKeyCachePeek(candidates: longest.value, match: .prefix(sourceReading: longest.key))
    }
}
