import Foundation
import KeynacoCore

/// Zenzai 設定と、それで作ったプロセスに 1 つの `AzooKeyConverter`。
///
/// converter は学習メモリのディレクトリを共有するため、プロセス内で複数作らない。
/// 全 `InputController`・設定画面のユーザー辞書登録・起動時の POS backfill が `current` を使う。
@MainActor
enum ZenzaiSettings {
    nonisolated static let enabledKey = "keynaco.zenzai.enabled"
    nonisolated static let profileKey = "keynaco.zenzai.profile"
    nonisolated static let inferenceLimitKey = "keynaco.zenzai.inferenceLimit"
    // topic/style/preference は zenz-v3.1-small では効果なし（POC260524 参照: plans/POC260524-zenzai-topic-inference.md）

    nonisolated struct Values: Equatable, Sendable {
        var enabled: Bool
        var profile: String
        var inferenceLimit: Int

        static func load() -> Values {
            let d = UserDefaults.standard
            return Values(
                enabled: d.object(forKey: enabledKey) as? Bool ?? false,
                profile: d.string(forKey: profileKey) ?? "",
                inferenceLimit: d.object(forKey: inferenceLimitKey) as? Int ?? 5
            )
        }
    }

    private static var currentValues = Values.load()
    private(set) static var current = makeConverter(currentValues, memoryURL: nil)

    /// UserDefaults の設定が `current` と違えば converter を作り直し、`keynacoZenzaiSettingsDidChange` を投稿する。
    static func reloadIfChanged() {
        let values = Values.load()
        guard values != currentValues else { return }
        currentValues = values
        current = makeConverter(values, memoryURL: nil)
        NotificationCenter.default.post(name: .keynacoZenzaiSettingsDidChange, object: nil)
    }

    /// デバッグ・計測用。本番の学習メモリを汚さないよう一時ディレクトリを使う。
    static func makeScratchConverter() -> AzooKeyConverter {
        makeConverter(
            Values.load(),
            memoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("keynaco-scratch-\(UUID().uuidString)", isDirectory: true)
        )
    }

    private static func makeConverter(_ v: Values, memoryURL: URL?) -> AzooKeyConverter {
        let converter = AzooKeyConverter(
            zenzaiEnabled: v.enabled,
            zenzaiProfile: v.profile,
            zenzaiInferenceLimit: v.inferenceLimit,
            memoryURL: memoryURL
        )
        converter.fetchLogger.appVersion = AppVersion.logLabel
        return converter
    }
}

extension Notification.Name {
    /// Zenzai 設定が変わり `ZenzaiSettings.current` が作り直された後に投稿。`InputController` が converter を差し替える。
    static let keynacoZenzaiSettingsDidChange = Notification.Name("keynaco.zenzai.settingsDidChange")
    /// ひらがな優先リストが変更されたときに投稿。`InputController` が `hiraganaPreferredSet` を再読み込みする。
    static let keynacoHiraganaPreferredDidChange = Notification.Name("keynaco.hiraganaPreferred.didChange")
}
