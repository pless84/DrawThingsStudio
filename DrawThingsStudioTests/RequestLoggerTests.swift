//
//  RequestLoggerTests.swift
//  DrawThingsStudioTests
//
//  "Clear log" must be ordered with log writes: an entry logged before the clear never shows up
//  after it, and entries logged after it are kept.
//

import XCTest
@testable import DrawThingsStudio

final class RequestLoggerTests: XCTestCase {
    private var dir: URL!
    private var logURL: URL!
    private let header = "DrawThingsStudio Request Log\n"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("reqlog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        logURL = dir.appendingPathComponent("request_log.txt")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func contents() throws -> String {
        try String(contentsOf: logURL, encoding: .utf8)
    }

    /// An entry still waiting to be written when "Clear log" is pressed must not reappear after the clear.
    func testEntryLoggedBeforeClearDoesNotSurviveIt() throws {
        let logger = RequestLogger(logFileURL: logURL)
        logger.writeQueue.suspend()                       // the entry is queued but not yet written
        logger.logHTTPRequest(endpoint: "/before-clear", body: ["prompt": "old"])
        logger.clearLog()
        logger.writeQueue.resume()
        logger.flush()

        XCTAssertEqual(try contents(), header, "the clear must come after the entry logged before it")
    }

    func testEntryLoggedAfterClearIsKept() throws {
        let logger = RequestLogger(logFileURL: logURL)
        logger.logHTTPRequest(endpoint: "/old", body: [:])
        logger.clearLog()
        logger.logHTTPRequest(endpoint: "/after-clear", body: ["prompt": "new"])
        logger.flush()

        let text = try contents()
        XCTAssertTrue(text.hasPrefix(header))
        XCTAssertFalse(text.contains("/old"))
        XCTAssertTrue(text.contains("/after-clear"))
    }
}
