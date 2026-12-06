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
        logger.openLogTimeout = 3                         // longer than the stall here, short enough not to linger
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
        logger.openLogTimeout = 3                         // longer than the stall here, short enough not to linger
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

    /// If pending writes never finish (hung disk), "Open log" still opens the log after a timeout,
    /// and only once: when the writes finally land, the log is not opened a second time.
    func testOpenLogOpensAfterTimeoutWhenDiskHangs() throws {
        let logger = RequestLogger(logFileURL: logURL)
        logger.openLogTimeout = 0.2
        var opens = 0
        let opened = expectation(description: "log opened despite the hung disk")
        logger.openFile = { _ in
            opens += 1
            if opens == 1 { opened.fulfill() }
        }

        logger.writeQueue.suspend()                       // hung disk: queued writes never run
        var resumed = false
        defer { if !resumed { logger.writeQueue.resume() } }   // a suspended queue must not be released
        logger.logHTTPRequest(endpoint: "/stuck", body: [:])
        logger.openLog()
        wait(for: [opened], timeout: 3)
        XCTAssertEqual(opens, 1)

        logger.writeQueue.resume()                        // the disk finally recovers
        resumed = true
        let drained = expectation(description: "drained")
        logger.writeQueue.async { DispatchQueue.main.async { drained.fulfill() } }
        wait(for: [drained], timeout: 5)
        XCTAssertEqual(opens, 1, "the late, queued open must not open the log a second time")

        logger.openLog()                                  // the next click works normally
        let reopened = expectation(description: "drained again")
        logger.writeQueue.async { DispatchQueue.main.async { reopened.fulfill() } }
        wait(for: [reopened], timeout: 5)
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
