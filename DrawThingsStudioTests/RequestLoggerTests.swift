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

    /// "Open log" must return at once even if pending writes are slow (e.g. a stalled disk), and still
    /// open the file only after those writes have landed.
    func testOpenLogDoesNotBlockAndOpensAfterPendingWrites() throws {
        let logger = RequestLogger(logFileURL: logURL)
        var contentsWhenOpened: String?
        let opened = expectation(description: "log opened")
        logger.openFile = { [logURL] url in
            XCTAssertEqual(url, logURL)
            contentsWhenOpened = try? String(contentsOf: url, encoding: .utf8)
            opened.fulfill()
        }

        logger.writeQueue.suspend()                       // simulate a stalled disk
        logger.logHTTPRequest(endpoint: "/pending", body: [:])
        logger.clearLog()
        let queue = logger.writeQueue
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) { queue.resume() }   // disk recovers

        let start = Date()
        logger.openLog()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "Open log must not wait for the disk")
        XCTAssertNil(contentsWhenOpened, "the file is opened only after pending writes")

        wait(for: [opened], timeout: 5)
        XCTAssertEqual(contentsWhenOpened, header, "opened after the pending entry and the clear landed")
    }

    /// Clicking "Open log" several times while an open is still pending opens the log once; a click
    /// after that open has happened opens it again.
    func testRepeatedOpenLogClicksWhilePendingOpenOnce() throws {
        let logger = RequestLogger(logFileURL: logURL)
        var opens = 0
        logger.openFile = { _ in opens += 1 }

        /// Waits until everything queued so far (writes, then their main-thread opens) has run.
        func drain() {
            let done = expectation(description: "drained")
            logger.writeQueue.async { DispatchQueue.main.async { done.fulfill() } }
            wait(for: [done], timeout: 5)
        }

        logger.writeQueue.suspend()                       // slow disk: the first open is still pending
        logger.openLog()
        logger.openLog()
        logger.openLog()
        logger.writeQueue.resume()
        drain()
        XCTAssertEqual(opens, 1, "clicks while an open is pending collapse into one")

        logger.openLog()                                  // a later click opens again
        drain()
        XCTAssertEqual(opens, 2)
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
