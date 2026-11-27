//
//  Five_LifeUITests.swift
//  Five LifeUITests
//
//  Created by Jens Somers on 11/01/2026.
//

import XCTest

final class Five_LifeUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testJournalStorageOpensAndSurvivesRotation() throws {
        let app = journalApp()
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(app.buttons["showSettings"].waitForExistence(timeout: 10))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["showSettings"].exists)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.buttons["showSettings"].exists)
        let journalInput = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "journalEntry.")).firstMatch
        XCTAssertTrue(journalInput.waitForExistence(timeout: 5))
    }

    @MainActor
    func testDeleteAllRequiresFiveSettingsTapsAndCanBeCancelled() throws {
        let app = journalApp()
        XCTAssertTrue(app.buttons["showSettings"].waitForExistence(timeout: 10))
        app.buttons["showSettings"].tap()
        let start = app.buttons["deleteAllStart"]
        XCTAssertFalse(start.exists)
        XCTAssertFalse(app.staticTexts["Restore my older iCloud copy"].exists)
        let title = app.staticTexts["settingsTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        title.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        XCTAssertTrue(start.waitForExistence(timeout: 3))
        XCTAssertTrue(start.isHittable)
        start.tap()
        let cancel = app.buttons["No"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 3))
        cancel.tap()
        XCTAssertTrue(start.waitForNonExistence(timeout: 3))
    }

    @MainActor
    private func journalApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-hasSeenAccessScreen", "YES", "-hasDismissedInfoCard", "YES",
                                "-appleIdConnected", "NO", "-languageRaw", "english",
                                "-dailyReminderData", "", "-nextDayReminderData", ""]
        app.launch()
        return app
    }

    @MainActor
    func testExample() throws {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        app.launch()

        // Use XCTAssert and related functions to verify your tests produce the correct results.
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}
