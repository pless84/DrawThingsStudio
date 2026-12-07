//
//  StoryImportTests.swift
//  DrawThingsStudioUITests
//
//  Tests for the "New Comic from Story" import sheet
//

import XCTest

final class StoryImportTests: XCTestCase {

    var app: XCUIApplication { SharedApp.app }

    override class func setUp() {
        super.setUp()
        SharedApp.launchOnce()
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        let button = app.buttons["sidebar_storyStudio"]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
        waitForUI(seconds: 1)
        let open = app.buttons["storyStudio.newComicFromStory"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
    }

    override func tearDownWithError() throws {
        let cancel = app.buttons["Cancel"]
        if cancel.exists { cancel.tap() }
    }

    @MainActor
    func testNewComicFromStoryOpensSheet() throws {
        XCTAssertTrue(app.textViews["storyImport.storyText"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testRunDisabledWhenStoryEmpty() throws {
        let run = app.buttons["storyImport.run"]
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        XCTAssertFalse(run.isEnabled)
    }
}
