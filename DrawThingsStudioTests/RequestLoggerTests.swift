//
//  RequestLoggerTests.swift
//  DrawThingsStudioTests
//
//  "Clear log" must be ordered with log writes: an entry logged before the clear never shows up
//  after it, and entries logged after it are kept. "Open log" never blocks, opens the file once
//  pending writes have landed (or after `openLogTimeout` if the disk hangs), and opens it once per click.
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

    /// Waits until everything queued on the write queue so far, and the main-thread work it queued
    /// (such as "Open log"'s open), has run.
    private func drain(_ logger: RequestLogger) {
        let done = expectation(description: "drained")
        logger.writeQueue.async { DispatchQueue.main.async { done.fulfill() } }
        wait(for: [done], timeout: 10)
    }

    /// "Open log" must return at once even if pending writes are slow (e.g. a stalled disk), and open
    /// the file once those writes have landed, so it shows them. The timeout fallback is disabled
    /// here, so only the queued open can open the file, however slowly the system runs the writes.
    func testOpenLogDoesNotBlockAndOpensAfterPendingWrites() throws {
        let logger = RequestLogger(logFileURL: logURL,
                                   scheduleOpenTimeout: { _, _ in })   // no fallback: only the queued open counts
        var contentsWhenOpened: String?
        let opened = expectation(description: "log opened")
        logger.openFile = { [logURL] url in
            XCTAssertEqual(url, logURL)
            contentsWhenOpened = try? String(contentsOf: url, encoding: .utf8)
            opened.fulfill()
        }
        defer { logger.openFile = { _ in } }              // if the test failed early, a late open stays silent

        logger.writeQueue.suspend()                       // simulate a stalled disk
        logger.logHTTPRequest(endpoint: "/pending", body: [:])
        logger.clearLog()
        logger.logHTTPRequest(endpoint: "/after-clear", body: [:])

        let clicked = Date()
        logger.openLog()
        XCTAssertLessThan(Date().timeIntervalSince(clicked), 0.5, "Open log must not wait for the disk")
        let mainRan = expectation(description: "main queue ran")
        DispatchQueue.main.async { mainRan.fulfill() }
        wait(for: [mainRan], timeout: 5)
        XCTAssertNil(contentsWhenOpened, "not opened while the writes are still pending")

        logger.writeQueue.resume()                        // the disk recovers
        wait(for: [opened], timeout: 10)
        let text = try XCTUnwrap(contentsWhenOpened)
        XCTAssertTrue(text.hasPrefix(header))
        XCTAssertFalse(text.contains("/pending"), "the clear had landed when the file was opened")
        XCTAssertTrue(text.contains("/after-clear"), "the entry logged after the clear had landed too")
    }

    /// When the pending writes land first, the log opens then, and the timeout fallback firing later
    /// must not open it a second time. The test fires the fallback itself, after the open.
    func testOpenLogTimeoutAfterOpenDoesNotOpenAgain() throws {
        var scheduledDelay: TimeInterval?
        var fireTimeout: (@MainActor @Sendable () -> Void)?
        let logger = RequestLogger(logFileURL: logURL) { delay, fire in
            scheduledDelay = delay
            fireTimeout = fire
        }
        logger.openLogTimeout = 7                         // not the default, so the delay check below means something
        var opens = 0
        logger.openFile = { _ in opens += 1 }

        logger.logHTTPRequest(endpoint: "/entry", body: [:])
        logger.openLog()
        drain(logger)
        XCTAssertEqual(opens, 1, "opened once the writes landed")
        XCTAssertEqual(scheduledDelay, 7, "the fallback waits `openLogTimeout`")

        try XCTUnwrap(fireTimeout, "Open log schedules a timeout fallback")()   // the timeout fires late
        XCTAssertEqual(opens, 1, "the timeout fallback must not open the log a second time")
    }

    /// Clicking "Open log" several times while an open is still pending opens the log once; a click
    /// after that open has happened opens it again.
    func testRepeatedOpenLogClicksWhilePendingOpenOnce() throws {
        let logger = RequestLogger(logFileURL: logURL,
                                   scheduleOpenTimeout: { _, _ in })   // no fallback: only the queued opens count
        var opens = 0
        logger.openFile = { _ in opens += 1 }

        logger.writeQueue.suspend()                       // slow disk: the first open is still pending
        logger.openLog()
        logger.openLog()
        logger.openLog()
        logger.writeQueue.resume()
        drain(logger)
        XCTAssertEqual(opens, 1, "clicks while an open is pending collapse into one")

        logger.openLog()                                  // a later click opens again
        drain(logger)
        XCTAssertEqual(opens, 2)
    }

    /// If pending writes never finish (hung disk), "Open log" still opens the log after a timeout,
    /// and only once: when the writes finally land, the log is not opened a second time. The first
    /// open uses the real main-thread timer, which fires however slowly the system runs the write
    /// queue; the later steps wait for that queue to drain.
    func testOpenLogOpensAfterTimeoutWhenDiskHangs() throws {
        var realTimer = true                              // switched off before the last click
        let logger = RequestLogger(logFileURL: logURL) { delay, fire in
            if realTimer { RequestLogger.mainThreadTimeout(delay, fire) }
        }
        logger.openLogTimeout = 0.2
        var opens = 0
        let opened = expectation(description: "log opened despite the hung disk")
        logger.openFile = { _ in
            opens += 1
            if opens == 1 { opened.fulfill() }
        }

        logger.writeQueue.suspend()                       // hung disk: queued writes never run
        var resumed = false
        defer {
            logger.openFile = { _ in }                    // if the test failed early, a late open stays silent
            if !resumed { logger.writeQueue.resume() }    // a suspended queue must not be released
        }
        logger.logHTTPRequest(endpoint: "/stuck", body: [:])
        logger.openLog()
        wait(for: [opened], timeout: 3)
        XCTAssertEqual(opens, 1)

        logger.writeQueue.resume()                        // the disk finally recovers
        resumed = true
        drain(logger)
        XCTAssertEqual(opens, 1, "the late, queued open must not open the log a second time")

        realTimer = false                                 // the next click must open by the queued path
        logger.openLog()
        drain(logger)
        XCTAssertEqual(opens, 2, "the next click works normally once the disk has recovered")
    }

    /// A logger created without a scheduler, like the app's `shared` one, uses the real main-thread
    /// timer: with the disk hung, "Open log" still opens the log.
    func testDefaultLoggerUsesTheRealTimeoutTimer() throws {
        let logger = RequestLogger(logFileURL: logURL)
        logger.openLogTimeout = 0.2
        var opens = 0
        let opened = expectation(description: "log opened by the real timer")
        logger.openFile = { _ in
            opens += 1
            if opens == 1 { opened.fulfill() }
        }

        logger.writeQueue.suspend()                       // hung disk: only the timer can open the log
        var resumed = false
        defer {
            logger.openFile = { _ in }                    // if the test failed early, a late open stays silent
            if !resumed { logger.writeQueue.resume() }    // a suspended queue must not be released
        }
        logger.openLog()
        wait(for: [opened], timeout: 3)

        logger.writeQueue.resume()                        // let the late, queued open run inside this test
        resumed = true
        drain(logger)
        XCTAssertEqual(opens, 1)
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
