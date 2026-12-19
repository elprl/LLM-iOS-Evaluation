import XCTest

final class TaskManagerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAddToggleAndDeleteTask() throws {
        let app = XCUIApplication()
        app.launchArguments.append("-ui-testing")
        app.launch()

        let titleField = app.textFields["New task title"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 5))
        titleField.tap()
        titleField.typeText("Buy milk")

        app.buttons["Add task"].tap()

        if app.keyboards.buttons["Done"].waitForExistence(timeout: 1) {
            app.keyboards.buttons["Done"].tap()
        }

        let taskButton = app.buttons["Buy milk"]
        XCTAssertTrue(taskButton.waitForExistence(timeout: 5))
        XCTAssertEqual(taskButton.value as? String, "Not completed")

        taskButton.tap()
        let completed = NSPredicate(format: "value == %@", "Completed")
        expectation(for: completed, evaluatedWith: taskButton)
        waitForExpectations(timeout: 5)

        taskButton.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertFalse(taskButton.waitForExistence(timeout: 2))
    }
}
