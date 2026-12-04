import XCTest
@testable import KeynacoCore
@testable import KeynacoTestSupport

/// 「Enter で確定するのは、今見えとるもの」を小さいキー集合の全打鍵列で確かめる。
/// 例を手で選ぶと `ri-` + `n` + Enter（7426d5f）や括弧の連打のような組み合わせを見落とすので、長さ 4 まで総当たりする。
@MainActor
final class EnterCommitsShownTextTests: XCTestCase {
    private enum Key: String, CaseIterable, CustomStringConvertible {
        case a, k, n, comma = ",", space = "␣", down = "↓", up = "↑", backspace = "⌫", escape = "⎋"

        var description: String { rawValue }

        var stroke: InputEngine.KeyStroke {
            switch self {
            case .a, .k, .n: .init(keyCode: 0, characters: rawValue, baseCharacters: rawValue, modifiers: [])
            case .comma: .init(keyCode: 43, characters: ",", baseCharacters: ",", modifiers: [])
            case .space: .init(keyCode: KeyCode.space, characters: " ", baseCharacters: " ", modifiers: [])
            case .down: .init(keyCode: KeyCode.downArrow, characters: nil, baseCharacters: nil, modifiers: [])
            case .up: .init(keyCode: KeyCode.upArrow, characters: nil, baseCharacters: nil, modifiers: [])
            case .backspace: .init(keyCode: KeyCode.backspace, characters: "\u{08}", baseCharacters: "\u{08}", modifiers: [])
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

    func testEnterCommitsWhatIsShownForEveryShortKeySequence() {
        var violations: [String] = []
        var pendingTailDropped: [String] = []
        for keys in Self.sequences(upTo: 4) {
            let observation = Self.observeEnter(after: keys)
            violations += observation.violations
            if let dropped = observation.pendingTailDropped { pendingTailDropped.append(dropped) }
        }
        XCTAssertTrue(violations.isEmpty, "\(violations.count) 件:\n" + violations.prefix(10).joined(separator: "\n"))
        XCTExpectFailure("明示選択中に未吸収ローマ字があると、marked は「候補+ローマ字」なのに Enter は候補だけ確定してローマ字が消える") {
            XCTAssertTrue(pendingTailDropped.isEmpty, pendingTailDropped.prefix(3).joined(separator: "\n"))
        }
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

    private static func observeEnter(after keys: [Key]) -> (violations: [String], pendingTailDropped: String?) {
        let db = DatabaseManager(inMemory: true)
        db.seedHiraganaPreferredWords()
        let engine = InputEngine(handler: InputHandler(db: db, azooKeyConverter: ReadingEchoStub()))
        let client = MockTextClient()
        for key in keys { _ = engine.keyDown(key.stroke, client: client, environment: environment) }

        let session = engine.handler.candidateSession
        let state = engine.handler.state
        let marked = client.markedText
        let insertedBefore = client.inserted.count
        _ = engine.keyDown(enter, client: client, environment: environment)
        let committed = client.inserted.dropFirst(insertedBefore).joined()

        let label = "\(keys.map(\.description).joined()) marked=\(marked) committed=\(committed)"
        var violations: [String] = []
        guard session.isVisible, let highlighted = session.selectedText else {
            if marked != state.composingText { violations.append("marked が組成と違う: \(label)") }
            let expected = state.composedHiragana + RomajiConverter.forceFinalize(state.pendingRomaji)
            if committed != expected { violations.append("候補なしの確定が組成と違う: \(label) expected=\(expected)") }
            return (violations, nil)
        }
        if committed != highlighted { violations.append("ハイライト行と違うものを確定: \(label) highlighted=\(highlighted)") }
        guard session.isExplicitlySelected || session.isBracketMode else { return (violations, nil) }
        if !state.pendingRomaji.isEmpty, !session.isBracketMode { return (violations, label) }
        if marked != committed { violations.append("見えとる marked と確定が違う: \(label)") }
        return (violations, nil)
    }
}

private final class ReadingEchoStub: BaseAzooKeyStub, @unchecked Sendable {
    override func requestCandidates(hiragana: String, leftSideContext: String?, richCandidates: Bool) -> [AzooKeyCandidate] {
        ["漢\(hiragana)", "字\(hiragana)"].map { AzooKeyCandidate.text($0) }
    }
}
