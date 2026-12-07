//
//  ComicLayoutTests.swift
//  DrawThingsStudioUITests
//
//  Tests for the Story Studio "Comic" mode (layout + export controls)
//

import XCTest

final class ComicLayoutTests: XCTestCase {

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
        try openAnyProject()
    }

    override func tearDownWithError() throws {
        let scenes = app.buttons["storyStudio.modeScenes"]
        if scenes.exists { scenes.tap() }
        let close = app.buttons["storyStudio_closeProject"]
        if close.exists { close.tap() }
    }

    /// Opens a project: reuses the comic-mode switch if a project is already open, otherwise
    /// creates a fresh one through the New Project sheet.
    private func openAnyProject() throws {
        if app.buttons["storyStudio.modeComic"].exists { return }
        let first = app.buttons["storyStudio_createFirstProject"]
        let new = app.buttons["storyStudio_newProject"]
        if first.waitForExistence(timeout: 3) {
            first.tap()
        } else {
            XCTAssertTrue(new.waitForExistence(timeout: 5))
            new.tap()
        }
        let name = app.textFields["newProject_name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeText("Comic UITest")
        app.buttons["newProject_create"].tap()
        XCTAssertTrue(app.buttons["storyStudio.modeComic"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testComicModeShowsControls() throws {
        app.buttons["storyStudio.modeComic"].tap()
        XCTAssertTrue(app.buttons["comic.autoLayout"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["comic.exportPDF"].exists)
        XCTAssertTrue(app.buttons["comic.exportCBZ"].exists)
    }
}
