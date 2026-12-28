import Cocoa
import KeynacoCore
import InputMethodKit

// MARK: - IMKTextInput → TextInputClient アダプタ

final class IMKTextInputAdapter: TextInputClient, @unchecked Sendable {
    private let client: IMKTextInput?
    #if DEBUG
    /// 直近の `setMarkedText` に渡したプレーンテキスト（IME サンドボックス用）。
    private(set) var lastMarkedText: String = ""
    #endif

    init(_ sender: Any?) {
        self.client = sender as? IMKTextInput
    }

    func insertText(_ text: String) {
        // insertText は常に @MainActor の InputController 経由で呼ばれる
        #if DEBUG
        MainActor.assumeIsolated {
            NotificationCenter.default.post(
                name: .imeSandboxInsertText,
                object: nil,
                userInfo: ["text": text]
            )
        }
        #endif
        client?.insertText(text, replacementRange: .notFound)
    }

    func setMarkedText(_ text: String, selectionRange: NSRange) {
        #if DEBUG
        lastMarkedText = text
        #endif
        client?.setMarkedText(text, selectionRange: selectionRange, replacementRange: .notFound)
    }

    func setMarkedText(_ text: NSAttributedString, selectionRange: NSRange) {
        #if DEBUG
        lastMarkedText = text.string
        #endif
        client?.setMarkedText(text, selectionRange: selectionRange, replacementRange: .notFound)
    }

    func selectedRange() -> NSRange {
        client?.selectedRange() ?? NSRange(location: NSNotFound, length: 0)
    }

    func setMarkedText(_ text: String, selectionRange: NSRange, replacementRange: NSRange) {
        #if DEBUG
        lastMarkedText = text
        #endif
        client?.setMarkedText(text, selectionRange: selectionRange, replacementRange: replacementRange)
    }

    func text(in range: NSRange) -> String? {
        client?.attributedSubstring(from: range)?.string
    }

    func cursorRect() -> NSRect {
        var rect = NSRect.zero
        client?.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
        return rect
    }
}

private extension NSRange {
    static let notFound = NSRange(location: NSNotFound, length: NSNotFound)
}
