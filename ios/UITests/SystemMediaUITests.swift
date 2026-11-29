import XCTest

final class SystemMediaUITests: XCTestCase {
    @MainActor
    func testTrackOneControlsOnNotificationCenterCoverSheet() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.launch()
        let imports = app.buttons["Individual Imports"]
        XCTAssertTrue(imports.waitForExistence(timeout: 10), app.debugDescription)
        imports.tap()
        let pair = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Pulse pair")).firstMatch
        XCTAssertTrue(pair.waitForExistence(timeout: 5), app.debugDescription)
        pair.tap()
        app.buttons["Play Track 1"].tap()
        for cycle in 1...2 {
            // Pull Notification Center from the top left immediately after the tap.
            // Waiting for app transport or MediaSession arbitration hides this race.
            drag(in: app, x: 0.15, from: 0.001, to: 0.85)
            let title = board.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS[c] %@", "Pulse pair")).firstMatch
            let pause = board.buttons["Pause"]
            let foundTitle = title.waitForExistence(timeout: 4)
            capture("Pull-down after Play \(cycle)", board: board)
            XCTAssertTrue(foundTitle && title.isHittable, "Pulse pair is missing from the pulled-down system UI")
            XCTAssertTrue(pause.exists && pause.isHittable, "No usable Pause button on the system media card")
            pause.tap()
            XCTAssertTrue(board.buttons["Play"].waitForExistence(timeout: 4))
            drag(in: board, x: 0.5, from: 0.99, to: 0.18)
            app.activate()
            XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5), "System Pause did not reach the app")
            app.buttons["Stop"].tap()
            if cycle == 1 {
                app.buttons["Play"].tap()
            }
        }
    }

    @MainActor
    private func drag(in app: XCUIApplication, x: CGFloat, from start: CGFloat, to end: CGFloat) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: start))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: end))
        from.press(forDuration: 0.1, thenDragTo: to)
    }

    @MainActor
    private func capture(_ name: String, board: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let tree = board.debugDescription
        print("\(name)\n\(tree)")
        let hierarchy = XCTAttachment(string: tree)
        hierarchy.name = name + " accessibility hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }
}
