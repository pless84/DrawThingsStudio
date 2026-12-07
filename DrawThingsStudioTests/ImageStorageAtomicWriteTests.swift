//
//  ImageStorageAtomicWriteTests.swift
//  DrawThingsStudioTests
//
//  Generated images must never be visible half-written: the comic export check may load a panel
//  image while Draw Things output is still being saved.
//

import XCTest
@testable import DrawThingsStudio

final class ImageStorageAtomicWriteTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("atomic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func fileNumber(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attrs[.systemFileNumber] as? Int)
    }

    func testWriteFileAtomicallyWritesContent() throws {
        let url = dir.appendingPathComponent("a.png")
        let data = Data((0..<4096).map { UInt8($0 % 251) })
        try ImageStorageManager.writeFileAtomically(data, to: url)
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    /// An atomic write builds the new file elsewhere and renames it into place, so the path switches
    /// from the old complete file to the new complete file in one step (a new file identity). A plain
    /// write truncates and rewrites the existing file, which a reader can catch half-written.
    func testWriteFileAtomicallyReplacesFileInOneStep() throws {
        let url = dir.appendingPathComponent("b.png")
        try Data("old".utf8).write(to: url)
        let before = try fileNumber(url)
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }

        let data = Data(repeating: 7, count: 64 * 1024)
        try ImageStorageManager.writeFileAtomically(data, to: url)

        XCTAssertNotEqual(try fileNumber(url), before, "the file must be swapped in, not rewritten in place")
        XCTAssertEqual(try reader.readToEnd(), Data("old".utf8), "a reader of the old file never sees partial new data")
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testWriteFileAtomicallyLeavesNoTemporaryFiles() throws {
        let url = dir.appendingPathComponent("c.png")
        try ImageStorageManager.writeFileAtomically(Data(repeating: 1, count: 1024), to: url)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names, ["c.png"])
    }
}
