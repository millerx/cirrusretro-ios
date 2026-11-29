import XCTest

final class SystemMediaUITests: XCTestCase {
    @MainActor
    func testTrackOneControlsOnNotificationCenterCoverSheet() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        playPulsePair(in: app)
        for cycle in 1...2 {
            // Pull Notification Center from the top left immediately after the tap.
            // Waiting for app transport or MediaSession arbitration hides this race.
            drag(in: app, x: 0.15, from: 0.001, to: 0.85)
            let sheet = board.windows["SBCoverSheetWindow"]
            XCTAssertTrue(sheet.waitForExistence(timeout: 4), "The pull-down did not open the cover sheet")
            let title = sheet.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@", "Pulse pair", "Track 1")).firstMatch
            let pause = sheet.buttons["Pause"]
            let foundTitle = title.waitForExistence(timeout: 4)
            capture("Pull-down after Play \(cycle)", board: board)
            if !foundTitle {
                captureControlCenter(from: app, board: board, name: "Pulse pair Control Center after missing card")
            }
            XCTAssertTrue(foundTitle && !title.frame.isEmpty && sheet.frame.intersects(title.frame), "Pulse pair is missing from the pulled-down system UI")
            XCTAssertTrue(pause.exists && pause.isHittable, "No usable Pause button on the system media card")
            pause.tap()
            XCTAssertTrue(sheet.buttons["Play"].waitForExistence(timeout: 4))
            drag(in: board, x: 0.5, from: 0.99, to: 0.18)
            app.activate()
            XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5), "System Pause did not reach the app")
            let stop = app.buttons["Stop"]
            XCTAssertTrue(stop.isEnabled, "The player stopped instead of pausing")
            stop.tap()
            if cycle == 1 {
                drag(in: app, x: 0.15, from: 0.001, to: 0.85)
                XCTAssertTrue(sheet.waitForExistence(timeout: 4))
                XCTAssertTrue(title.waitForNonExistence(timeout: 4), "Pulse pair remained on the cover sheet after Stop")
                capture("Pull-down after Stop", board: board)
                drag(in: board, x: 0.5, from: 0.99, to: 0.18)
                app.activate()
                app.buttons["Play"].tap()
            }
        }
    }

    @MainActor
    func testFirstPullDownAfterStopThenReplay() {
        checkReplay(firstPullWhilePlaying: false)
    }

    @MainActor
    func testFirstPullDownDuringPlayThenStopAndReplay() {
        checkReplay(firstPullWhilePlaying: true)
    }

    @MainActor
    func testReplayWithoutVisitingSheetWhileStopped() {
        checkReplay(firstPullWhilePlaying: true, inspectWhileStopped: false)
    }

    @MainActor
    private func playPulsePair(in app: XCUIApplication) {
        app.launch()
        let imports = app.buttons["Individual Imports"]
        XCTAssertTrue(imports.waitForExistence(timeout: 10), app.debugDescription)
        imports.tap()
        let pair = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Pulse pair")).firstMatch
        XCTAssertTrue(pair.waitForExistence(timeout: 5), app.debugDescription)
        pair.tap()
        app.buttons["Play Track 1"].tap()
    }

    @MainActor
    private func checkReplay(firstPullWhilePlaying: Bool, inspectWhileStopped: Bool = true) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let sheet = board.windows["SBCoverSheetWindow"]
        let title = sheet.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] %@ AND label CONTAINS[c] %@", "Pulse pair", "Track 1")).firstMatch
        var failures: [String] = []

        func inspectSheet(after action: String, playing: Bool) {
            drag(in: app, x: 0.15, from: 0.001, to: 0.85)
            XCTAssertTrue(sheet.waitForExistence(timeout: 4), "Cover sheet did not open after " + action)
            let pause = sheet.buttons["Pause"]
            let matches: Bool
            if playing {
                matches = title.waitForExistence(timeout: 4) && sheet.frame.intersects(title.frame)
                    && pause.exists && pause.isHittable
            } else {
                matches = title.waitForNonExistence(timeout: 4) && !(pause.exists && pause.isHittable)
            }
            let label = (firstPullWhilePlaying ? "Play first" : "Stop first")
                + (inspectWhileStopped ? ", visit after Stop" : ", stay in app after Stop") + " – " + action
            print("Media observation: " + label + (matches ? " matched" : " FAILED"))
            capture(label, board: board)
            if !matches { failures.append(label) }
        }

        playPulsePair(in: app)
        if firstPullWhilePlaying {
            inspectSheet(after: "initial Play", playing: true)
            drag(in: board, x: 0.5, from: 0.99, to: 0.18)
        }
        // Use the same uninterrupted app session; neither Pause nor Control Center
        // participates in the reported reproduction.
        app.buttons["Stop"].tap()
        if inspectWhileStopped {
            inspectSheet(after: "Stop", playing: false)
            drag(in: board, x: 0.5, from: 0.99, to: 0.18)
        }
        app.buttons["Play"].tap()
        inspectSheet(after: "replay", playing: true)
        drag(in: board, x: 0.5, from: 0.99, to: 0.18)
        let status = app.descendants(matching: .any).matching(identifier: "playback-status").firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 4))
        status.press(forDuration: 1)
        let copy = app.buttons["Copy Playback Report"]
        XCTAssertTrue(copy.waitForExistence(timeout: 4))
        copy.tap()
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: ", "))
    }

    @MainActor
    func testAVKitReferenceOnCoverSheet() throws {
        // Run independently after the cold-start case on the same simulator.
        let reference = XCUIApplication(bundleIdentifier: "org.cirrusretro.test.mediareference")
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        reference.launch()
        defer { reference.terminate() }
        drag(in: reference, x: 0.15, from: 0.001, to: 0.85)
        let sheet = board.windows["SBCoverSheetWindow"]
        let pause = sheet.buttons["Pause"]
        let title = sheet.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] %@", "Reference tone")).firstMatch
        let appeared = title.waitForExistence(timeout: 5)
        capture("AVKit reference pull-down", board: board)
        if !appeared {
            captureControlCenter(from: reference, board: board, name: "AVKit Control Center after missing card")
        }
        XCTAssertTrue(appeared && pause.exists && pause.isHittable, "The reference AVKit player also lacks system controls")
    }

    @MainActor
    private func captureControlCenter(from app: XCUIApplication, board: XCUIApplication, name: String) {
        drag(in: board, x: 0.5, from: 0.99, to: 0.18)
        drag(in: app, x: 0.95, from: 0.001, to: 0.85)
        capture(name, board: board)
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
