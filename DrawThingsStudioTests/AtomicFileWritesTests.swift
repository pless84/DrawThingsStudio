//
//  AtomicFileWritesTests.swift
//  DrawThingsStudioTests
//
//  Every file the app writes in one go must be written atomically (temporary file, then renamed into
//  place) so a crash, a full disk or a concurrent reader never sees a half-written file. This scans
//  the app sources for `.write(to:)` calls without `.atomic` / `atomically: true`.
//

import XCTest

final class AtomicFileWritesTests: XCTestCase {
    /// `.write(to: …)` whose argument list has neither `.atomic` nor `atomically: true`.
    private static let plainWrite = try! NSRegularExpression(pattern: #"\.write\(to:(?![^\n]*(\.atomic|atomically: true))"#)

    func testAppSourcesWriteFilesAtomically() throws {
        let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let appDir = testsDir.deletingLastPathComponent().appendingPathComponent("DrawThingsStudio")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: appDir, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50, "app sources not found at \(appDir.path)")

        var offenders: [String] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (i, line) in lines.enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                if Self.plainWrite.firstMatch(in: line, range: range) != nil {
                    offenders.append("\(file.lastPathComponent):\(i + 1): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        XCTAssertEqual(offenders, [], "non-atomic file writes:\n" + offenders.joined(separator: "\n"))
    }
}
