import XCTest
@testable import KeynacoCore

/// テストで作る converter が本番 IME と同じ学習メモリ（`~/Library/Application Support/keynaco`）を触らないこと。
final class AzooKeyConverterIsolationTests: XCTestCase {

    func testConverterUnderTestsDoesNotUseUserLearningMemory() {
        let production = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("keynaco")
            .standardizedFileURL.path
        let converter = AzooKeyConverter()
        XCTAssertNotEqual(converter.memoryURL.standardizedFileURL.path, production)
    }

    /// 書き込み途中の復旧は AzooKey の `.pause` + `.2` 手順の責務。converter の生成で学習ファイル（`.2` 含む）を消さない。
    func testCreatingConverterKeepsExistingLearningFiles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("keynaco-keep-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let files = ["memory.louds.2", ".commit_lock"].map { dir.appendingPathComponent($0) }
        for f in files { fm.createFile(atPath: f.path, contents: Data([1])) }

        _ = AzooKeyConverter(memoryURL: dir)

        XCTAssertTrue(fm.fileExists(atPath: files[0].path))
    }
}
