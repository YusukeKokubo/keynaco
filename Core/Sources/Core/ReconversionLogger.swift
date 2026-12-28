import Foundation

/// 再変換キー 1 回分の結末。
public enum ReconversionOutcome: String, Sendable {
    /// 別の語で確定した。
    case replaced
    /// 元の語のまま確定した。
    case unchanged
    /// Escape で元の語に戻した。
    case cancelled
    /// Backspace で読みを全部消した。
    case deleted
    /// カーソルの左に、最近確定した語が無かった。
    case noTarget = "no_target"
    /// アプリがカーソル位置か本文を返さなかった。
    case unsupported
}

/// `reconversion_log.jsonl` の 1 行。読みと表記は持たない。
public struct ReconversionRecord: Sendable, Equatable {
    public let ts: Int
    public let outcome: ReconversionOutcome
}

/// 再変換の結末ログへの書き込み。使う回数が少ないので 1 件ごとに書く。
public final class ReconversionLogger {
    private let buffer: BufferedJSONLLogger

    public init(fileURL: URL = ReconversionLogger.logURL) {
        buffer = BufferedJSONLLogger(threshold: 1, fileURL: fileURL, logLabel: "reconversion log")
    }

    public static var logURL: URL {
        ContinuationLogger.logURL.deletingLastPathComponent().appendingPathComponent("reconversion_log.jsonl")
    }

    public func append(record: ReconversionRecord, appVersion: String) {
        buffer.append([
            "ts": record.ts,
            "ts_iso": LogTimestamp.iso8601(fromUnixMs: record.ts),
            "outcome": record.outcome.rawValue,
            "version": appVersion,
        ])
    }

    public func flushForced() {
        buffer.flushForced()
    }

    public static func trimIfNeeded(fileURL: URL) {
        JSONLWriter.trimIfNeeded(fileURL: fileURL, policy: .reconversionLog)
    }
}
