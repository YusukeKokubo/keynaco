import Cocoa
import KeynacoCore
import InputMethodKit

// MARK: - InputController

@objc(InputController)
@MainActor
class InputController: IMKInputController, @unchecked Sendable {

    lazy var engine: InputEngine = {
        var h = InputHandler(azooKeyConverter: ZenzaiSettings.current)
        h.deferAzooKeyWhileTyping = true
        return InputEngine(handler: h)
    }()
    /// Zenzai 設定変更時に `AzooKeyConverter` を差し替える（IMK の `init` は nonisolated のため `unsafe`）
    nonisolated(unsafe) private var zenzaiSettingsObserver: NSObjectProtocol?
    nonisolated(unsafe) private var hiraganaPreferredObserver: NSObjectProtocol?

    private var candidateWindow: CandidateWindow!
    /// 直近の `handle(event:client:)` の IMK クライアント（候補 UI 削除などキーイベント外の marked 同期用）。
    private weak var activeIMKClient: AnyObject?
    /// 直前セッション終了時に生成したレコード。次キーで penalize 判定後に書き込む。
    private var pendingInputRecord: InputSessionRecord? = nil
    private let inputQualityLogger = InputQualityLogger()
    private let divergenceLogger = CandidateDivergenceLogger()
    private let continuationLogger = ContinuationLogger()
    private let reconversionLogger = ReconversionLogger()

    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        super.init(server: server, delegate: delegate, client: inputClient)
        let ic = self
        MainActor.assumeIsolated {
            ic.candidateWindow = CandidateWindow(
                contentRect: .zero, styleMask: [.borderless],
                backing: .buffered, defer: true
            )
            // キー経路外。`.deleteSelected` ではなく removeCandidate + syncMarkedText（CandidateSession の doc 参照）。
            ic.candidateWindow.onDelete = { [weak ic] (text: String, row: Int) in
                MainActor.assumeIsolated {
                    guard let ic else { return }
                    ic.engine.deleteCandidate(text: text, at: row)
                    ic.candidateWindow.apply(
                        ic.makeCandidatePanelModel(),
                        layout: .refreshInPlace
                    )
                    ic.syncMarkedTextToActiveClient()
                }
            }
        }
        zenzaiSettingsObserver = NotificationCenter.default.addObserver(
            forName: .keynacoZenzaiSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadAzooKeyConverterFromSettings()
            }
        }
        hiraganaPreferredObserver = NotificationCenter.default.addObserver(
            forName: .keynacoHiraganaPreferredDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.engine.handler.hiraganaPreferredSet = DatabaseManager.shared.fetchHiraganaPreferredSet()
            }
        }
    }

    deinit {
        if let zenzaiSettingsObserver {
            NotificationCenter.default.removeObserver(zenzaiSettingsObserver)
        }
        if let hiraganaPreferredObserver {
            NotificationCenter.default.removeObserver(hiraganaPreferredObserver)
        }
    }

    @MainActor
    private func reloadAzooKeyConverterFromSettings() {
        engine.cancelAsyncWork()
        engine.handler.azooKeyConverter = ZenzaiSettings.current
    }

    // MARK: - ライフサイクル

    override func recognizedEvents(_ sender: Any!) -> Int {
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged]
        return Int(mask.rawValue)
    }

    override func menu() -> NSMenu! {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "設定...", action: #selector(openSettings), keyEquivalent: ","))
        return menu
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.showSettings()
    }

    override func showPreferences(_ sender: Any!) {
        MainActor.assumeIsolated { SettingsWindowController.shared.showSettings() }
    }

    override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!) {
        // keynaco は内部で英字/日本語モードを管理する。
        // super を呼ぶと IMK が未対応モードへの切替を試みてイベントルーティングが壊れる。
    }

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        let ic = self
        MainActor.assumeIsolated {
            ic.engine.activate()
            ic.candidateWindow.dismiss()
        }
    }

    override func deactivateServer(_ sender: Any!) {
        engine.cancelAsyncWork()
        commitComposition(sender)
        let version = AppVersion.logLabel
        engine.handler.azooKeyConverter.latencyStats.appendToLogForced(
            fileURL: DatabaseManager.latencyLogURL,
            appVersion: version
        )
        inputQualityLogger.flushForced()
        divergenceLogger.flushForced()
        continuationLogger.flushForced()
        reconversionLogger.flushForced()
        engine.handler.azooKeyConverter.fetchLogger.flushForced()
        super.deactivateServer(sender)
    }

    /// 候補セッション変更後、直近の IMK クライアントへ marked text を反映する。
    @MainActor
    private func syncMarkedTextToActiveClient() {
        guard let activeIMKClient else { return }
        engine.handler.syncMarkedText(client: IMKTextInputAdapter(activeIMKClient))
    }

    @MainActor
    func makeCandidatePanelModel() -> CandidatePanelModel {
        let session = engine.handler.candidateSession
        return CandidatePanelModel(
            session: session,
            isAzooKeyFetching: CandidatePanelModel.isAzooKeyFetching(
                session: session,
                pendingReading: engine.handler.pendingAzooKeyReading,
                schedulerPending: engine.scheduler.hasPendingWork
            )
        )
    }

    @MainActor
    private func renderCandidateWindow(
        action: CandidateAction,
        adapter: IMKTextInputAdapter,
        preferInPlaceRefresh: Bool
    ) {
        let panel = makeCandidatePanelModel()
        switch action {
        case .none:
            break
        case .deleteSelected:
            candidateWindow.apply(panel, layout: .refreshInPlace)
        case .dismiss:
            candidateWindow.apply(panel, layout: .dismiss)
        case .selectNext, .selectPrev:
            candidateWindow.apply(panel, layout: .selectionOnly)
        case .show:
            if preferInPlaceRefresh, candidateWindow.isPresented {
                candidateWindow.apply(panel, layout: .refreshInPlace)
            } else {
                candidateWindow.apply(panel, layout: .present(near: adapter.cursorRect()))
            }
        }
        // 候補ウィンドウは session の可視性に追随する。consumed=false 経路（矢印キー・Cmd+key 等）で
        // session が hidden になってもウィンドウだけ残るケースを潰す（ISSUE: 括弧モード+矢印キー）。
        if !engine.handler.candidateSession.isVisible && candidateWindow.isVisible {
            candidateWindow.dismiss()
        }
    }

    @MainActor
    func runKeyDown(
        keyCode: UInt16,
        characters: String?,
        baseCharacters: String?,
        modifiers: NSEvent.ModifierFlags,
        adapter: IMKTextInputAdapter,
        imkSenderForSurrounding: Any?
    ) -> Bool {
        let result = engine.keyDown(
            .init(keyCode: keyCode, characters: characters, baseCharacters: baseCharacters, modifiers: modifiers),
            client: adapter,
            environment: keyDownEnvironment(adapter: adapter, imkSenderForSurrounding: imkSenderForSurrounding)
        )
        absorb(result.effects)
        return result.consumed
    }

    private func keyDownEnvironment(adapter: IMKTextInputAdapter, imkSenderForSurrounding: Any?) -> InputEngine.Environment {
        InputEngine.Environment(
            resolveLeftContext: { sessionBuffer, cache in
                LeftContextSource.resolveProduction(
                    sessionBuffer: sessionBuffer,
                    cache: &cache,
                    cursorLocation: adapter.selectedRange().location
                )
            },
            surroundingSnapshot: {
                // Space での再取得は冗長のため行わない（カーソル移動は location 不一致で無効化）。
                guard let ctx = SurroundingIMKContext.fetch(from: imkSenderForSurrounding) else { return nil }
                let loc = adapter.selectedRange().location
                guard loc != NSNotFound else { return nil }
                return IMKSurroundingSnapshot(location: loc, before: ctx.before, after: ctx.after)
            },
            renderCandidates: { [weak self] action, preferInPlaceRefresh in
                self?.renderCandidateWindow(action: action, adapter: adapter, preferInPlaceRefresh: preferInPlaceRefresh)
            }
        )
    }

    // MARK: - イベントハンドリング

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event = event else { return false }

        // Caps Lock でモード切替（LED ON = 英字モード、LED OFF = 日本語モード）。
        // 英数/かなキーと同じ経路に流し、英字モードに入る前の確定（組成・括弧候補）を共有する。
        if event.type == .flagsChanged && event.keyCode == KeyCode.capsLock {
            let modeKey = event.modifierFlags.contains(.capsLock) ? KeyCode.eisu : KeyCode.kana
            // 物理キーの切替なので、activate 直後の IMK echo 抑制に食わせない。
            engine.handler.ignoreNextModeSwitch = false
            activeIMKClient = sender as AnyObject?
            let adapter = IMKTextInputAdapter(sender)
            let ic: InputController = self
            nonisolated(unsafe) let imkSender: Any? = sender
            MainActor.assumeIsolated {
                _ = ic.runKeyDown(
                    keyCode: modeKey, characters: nil, baseCharacters: nil, modifiers: [],
                    adapter: adapter, imkSenderForSurrounding: imkSender
                )
            }
            return false
        }

        guard event.type == .keyDown else { return false }

        // NSEvent を assumeIsolated の外で value-type に分解して region-based isolation エラーを回避する
        let keyCode = event.keyCode
        let characters = event.characters
        let baseCharacters = event.charactersIgnoringModifiers
        let modifiers = event.modifierFlags

        activeIMKClient = sender as AnyObject?
        let adapter = IMKTextInputAdapter(sender)
        let ic: InputController = self
        nonisolated(unsafe) let imkSenderForSurrounding: Any? = sender

        #if DEBUG
        return MainActor.assumeIsolated {
            ic.runKeyDownPublishingSnapshot(
                keyCode: keyCode,
                characters: characters,
                baseCharacters: baseCharacters,
                modifiers: modifiers,
                adapter: adapter,
                imkSenderForSurrounding: imkSenderForSurrounding
            )
        }
        #else
        return MainActor.assumeIsolated {
            ic.runKeyDown(
                keyCode: keyCode,
                characters: characters,
                baseCharacters: baseCharacters,
                modifiers: modifiers,
                adapter: adapter,
                imkSenderForSurrounding: imkSenderForSurrounding
            )
        }
        #endif
    }

    // MARK: - 確定

    override func commitComposition(_ sender: Any!) {
        let adapter = IMKTextInputAdapter(sender)
        let ic = self
        MainActor.assumeIsolated {
            guard let effects = ic.engine.commitForDeactivation(client: adapter) else { return }
            ic.absorb(effects)
            ic.flushPendingInputRecord()
            ic.candidateWindow.dismiss()
        }
    }

    // MARK: - プライベートヘルパー

    private func flushPendingInputRecord(penalized: Bool = false) {
        guard let pending = pendingInputRecord else { return }
        let record = penalized ? pending.addingAnomaly("penalized") : pending
        inputQualityLogger.append(record: record, appVersion: AppVersion.logLabel)
        pendingInputRecord = nil
        tryFlushLatencyLog()
    }

    /// 確定ごとに latency セッションをフラッシュ試行（閾値未達なら no-op）。
    private func tryFlushLatencyLog() {
        engine.handler.azooKeyConverter.latencyStats.appendToLog(
            fileURL: DatabaseManager.latencyLogURL,
            appVersion: AppVersion.logLabel
        )
    }

    /// 操作 1 回分の記録を書き出す。前のセッション記録は penalize を反映して先に出し、新しい記録は次の操作まで保留する
    /// （確定直後の Backspace で `penalized` を付けるため）。
    private func absorb(_ effects: InputEffects) {
        flushPendingInputRecord(penalized: effects.penalized)
        if let sessionRecord = effects.sessionRecord {
            pendingInputRecord = sessionRecord
        }
        if let divergenceRecord = effects.divergenceRecord {
            divergenceLogger.append(record: divergenceRecord, appVersion: AppVersion.logLabel)
        }
        for record in effects.continuationRecords {
            continuationLogger.append(record: record, appVersion: AppVersion.logLabel)
        }
        for record in effects.reconversionRecords {
            reconversionLogger.append(record: record, appVersion: AppVersion.logLabel)
        }
        for commit in effects.commits {
            schedulePOSClassification(output: commit.output, reading: commit.reading)
        }
    }

}
