import AppKit

// MARK: - handle() ディスパッチ

extension InputHandler {

    public mutating func handle(
        keyCode: UInt16,
        characters: String?,
        baseCharacters: String?,
        modifiers: NSEvent.ModifierFlags,
        client: TextInputClient
    ) -> (consumed: Bool, candidateAction: CandidateAction) {
        clearPendingAzooKeyReading()
        // 組成なしのキー（句読点・改行・カーソル移動など）を挟んだら、直前の確定の続きではなくなる。
        let wasComposing = state.isComposing
        defer {
            settleTypedContinuationOutcome()
            if !wasComposing, !state.isComposing, !candidateSession.isContinuationMode { continuations = [] }
        }
        let isBackspace = keyCode == KeyCode.backspace || characters == "\u{08}"
        clearLastConfirmedContextUnlessBackspace(isBackspace: isBackspace)

        if !state.isComposing {
            sessionTracker.reset()
        } else {
            sessionTracker.track(keyCode: keyCode)
        }

        // activateServer 直後の英数/かな echo 抑制は 1 キー分だけ有効。ルーティング前に take して
        // `handle()` 内の分岐ごとの clear を不要にする。
        let suppressModeSwitchEcho = ignoreNextModeSwitch
        ignoreNextModeSwitch = false

        if candidateSession.isContinuationMode,
           let handled = handleContinuationModeKey(
               keyCode: keyCode, characters: characters, isBackspace: isBackspace,
               modifiers: modifiers, client: client) {
            return handled
        }

        // キー処理前の候補パネル。分岐中に session が書き換わっても、判断はこの時点の見た目で行う。
        let candidate = candidateSession.makeContext()
        let route = KeyDispatch.route(KeyDispatchInput.make(
            keyCode: keyCode,
            isBackspace: isBackspace,
            isAsciiMode: isAsciiMode,
            isBracketMode: isBracketMode,
            candidateVisible: candidate.isVisible,
            isComposing: state.isComposing,
            ignoreNextModeSwitch: suppressModeSwitchEcho
        ))

        let wasExplicitlySelected = candidate.panelInteraction == .explicit

        switch route {
        case .bracketMode:
            return handleBracketModeKey(
                keyCode: keyCode, characters: characters, baseCharacters: baseCharacters,
                modifiers: modifiers, candidate: candidate, client: client)

        case .functionKey:
            let consumed = handleFunctionKey(keyCode: keyCode, client: client)
            return (consumed, consumed ? continuationActionAfterCommit() : .none)

        case .modeSwitch(let suppressEcho):
            return handleModeSwitchKey(keyCode: keyCode, suppressEcho: suppressEcho, candidate: candidate, client: client)

        case .asciiMode:
            return handleAsciiModeKey(
                keyCode: keyCode, characters: characters, modifiers: modifiers, client: client)

        case .candidateVisible:
            if let r = handleCandidateVisible(
                keyCode: keyCode, characters: characters,
                modifiers: modifiers, candidate: candidate, client: client) { return r }
            return handleNormalInput(
                keyCode: keyCode, characters: characters, baseCharacters: baseCharacters,
                modifiers: modifiers, wasExplicitlySelected: wasExplicitlySelected,
                candidate: candidate, client: client)

        case .composeOnly(let key):
            return handleComposeOnlyKey(key, client: client)

        case .normalInput:
            return handleNormalInput(
                keyCode: keyCode, characters: characters, baseCharacters: baseCharacters,
                modifiers: modifiers, wasExplicitlySelected: wasExplicitlySelected,
                candidate: candidate, client: client)
        }
    }

    private mutating func clearLastConfirmedContextUnlessBackspace(isBackspace: Bool) {
        if !isBackspace { lastConfirmedContext = nil }
    }

    private mutating func resetContextOnEnter() {
        committedHistory.removeAll()
        sessionTextBuffer = ""
        leftContextIMKCache = .invalidated
    }

    private mutating func handleModeSwitchKey(
        keyCode: UInt16,
        suppressEcho: Bool,
        candidate: CandidateContext,
        client: TextInputClient
    ) -> (consumed: Bool, candidateAction: CandidateAction) {
        if suppressEcho { return (true, .none) }
        guard keyCode == KeyCode.eisu else {
            isAsciiMode = false
            return (true, .none)
        }
        // 英字モードに入る前に、括弧候補または組成中の読みを確定する（残すと英字が marked text を上書きする）。
        var action: CandidateAction = .none
        if isBracketMode {
            client.insertText(candidate.selectedText ?? "")
            action = .dismiss
        } else if state.isComposing {
            // 明示的に選んだ変換は残し、打鍵中の passive 候補は読みのまま確定する（Enter と同じ）。
            commitComposition(client: client, candidate: candidate.panelInteraction == .explicit ? candidate : .hidden)
            action = .dismiss
        }
        isAsciiMode = true
        return (true, action)
    }

    private mutating func handleAsciiModeKey(
        keyCode: UInt16,
        characters: String?,
        modifiers: NSEvent.ModifierFlags,
        client: TextInputClient
    ) -> (consumed: Bool, candidateAction: CandidateAction) {
        if keyCode == KeyCode.escape { isAsciiMode = false; return (true, .none) }
        if keyCode == KeyCode.enter {
            resetContextOnEnter()
            return (false, .none)
        }
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return (false, .none) }
        guard let chars = characters, !chars.isEmpty,
              chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7F }) else { return (false, .none) }
        client.insertText(chars)
        return (true, .none)
    }

    private mutating func handleComposeOnlyKey(
        _ key: ComposeOnlyKey,
        client: TextInputClient
    ) -> (consumed: Bool, candidateAction: CandidateAction) {
        switch key {
        case .enter:
            guard state.isComposing else {
                resetContextOnEnter()
                return (false, .none)
            }
            commitComposition(client: client)
            return (true, continuationActionAfterCommit())
        case .escape:
            return doEscape(client: client)
        case .backspace:
            return doBackspace(client: client)
        }
    }
}
