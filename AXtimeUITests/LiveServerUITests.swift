// SPDX-License-Identifier: MPL-2.0
import XCTest

/// Walks through connect → event → PIN → each role's screen against a real AXti.me RM server.
///
/// Skipped unless you point it at one, because it needs a server with an event and role PINs.
/// With RM's demo club (`npm run demo`), today's event and its PINs:
///
///     TEST_RUNNER_AXTIME_UITEST_ADDRESS=localhost:5181 \
///     TEST_RUNNER_AXTIME_UITEST_EVENT="Points Event #8" \
///     TEST_RUNNER_AXTIME_UITEST_PIN=444444 \
///     TEST_RUNNER_AXTIME_UITEST_QUEUER_PIN=333333 \
///     TEST_RUNNER_AXTIME_UITEST_TECH_PIN=555555 \
///     TEST_RUNNER_AXTIME_UITEST_REGISTRAR_PIN=222222 \
///     xcodebuild test -scheme AXtime -only-testing:AXtimeUITests …
///
/// The queue, tech and check-in tests change the event (they queue and remove a car, pass and
/// fail cars, check a driver in and out, add a walk-up), so run them against a demo or practice
/// event only.
///
/// Set `TEST_RUNNER_AXTIME_UITEST_SHOTS` to a folder to save screenshots there too.
final class LiveServerUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    @MainActor
    func testConeCounterFlow() throws {
        let app = try signIn(role: "Cone Counter", pin: env["AXTIME_UITEST_PIN"] ?? "")

        let plus = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Add a cone'")).firstMatch
        XCTAssertTrue(plus.waitForExistence(timeout: 15), "Cone Counter tiles")
        XCTAssertTrue(app.staticTexts["Live"].waitForExistence(timeout: 10), "live connection")
        shot(app, "cone-counter")

        plus.tap()
        plus.tap()
        // Leaves time for cars to finish if something is feeding the timer meanwhile.
        sleep(UInt32(env["AXTIME_UITEST_WATCH_SECONDS"] ?? "2") ?? 2)
        shot(app, "cone-counter-after-taps")
    }

    @MainActor
    func testCarQueuerFlow() throws {
        let pin = try XCTUnwrap(env["AXTIME_UITEST_QUEUER_PIN"].flatMap { $0.isEmpty ? nil : $0 })
        let app = try signIn(role: "Car Queuer", pin: pin)

        let search = app.textFields["queueSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 15), "Car Queuer search")
        XCTAssertTrue(app.staticTexts["Live"].waitForExistence(timeout: 10), "live connection")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'On course ('")).firstMatch.exists)
        shot(app, "car-queuer")

        // Queue the first car matching "1" that isn't queued yet.
        search.tap()
        search.typeText("1")
        let free = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH 'Queue car' AND NOT (label CONTAINS 'already queued')")).firstMatch
        XCTAssertTrue(free.waitForExistence(timeout: 10), "search results")
        shot(app, "car-queuer-search")
        let number = try XCTUnwrap(free.label.split(separator: " ").dropFirst(2).first)
            .trimmingCharacters(in: CharacterSet(charactersIn: ","))
        free.tap()

        let remove = app.buttons["Take car \(number) out of the queue"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "car \(number) in the queue")
        shot(app, "car-queuer-queued")

        // Move it up one place, then take it out again.
        let up = app.buttons["Move car \(number) up"]
        if up.isEnabled {
            up.tap()
            sleep(1)
            shot(app, "car-queuer-moved")
        }
        remove.tap()
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: remove)
        waitForExpectations(timeout: 10)
    }

    @MainActor
    func testTechFlow() throws {
        let pin = try XCTUnwrap(env["AXTIME_UITEST_TECH_PIN"].flatMap { $0.isEmpty ? nil : $0 })
        let app = try signIn(role: "Tech Inspector", pin: pin)

        let all = app.buttons["All"]
        XCTAssertTrue(all.waitForExistence(timeout: 15), "Tech filter")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' passed'")).firstMatch
            .waitForExistence(timeout: 10), "tech count")
        shot(app, "tech-waiting")

        all.tap()
        let pass = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Pass car'")).firstMatch
        let undo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Undo pass'")).firstMatch
        if !pass.waitForExistence(timeout: 5) {
            // Everyone passed: undo one so there's a car to inspect.
            XCTAssertTrue(undo.waitForExistence(timeout: 5))
            undo.tap()
        }
        XCTAssertTrue(pass.waitForExistence(timeout: 10), "a car waiting for tech")
        let car = pass.label.replacingOccurrences(of: "Pass car ", with: "")
        pass.tap()
        XCTAssertTrue(app.buttons["Undo pass for car \(car)"].waitForExistence(timeout: 10), "car \(car) passed")
        shot(app, "tech-passed")

        // Fail it with a note instead.
        app.buttons["Undo pass for car \(car)"].tap()
        let fail = app.buttons["Fail car \(car) with a note"]
        XCTAssertTrue(fail.waitForExistence(timeout: 10))
        fail.tap()
        let note = app.textViews["techNote"].exists ? app.textViews["techNote"] : app.textFields["techNote"]
        XCTAssertTrue(note.waitForExistence(timeout: 5), "note field")
        note.typeText("Loose battery tie-down")
        app.navigationBars["Fail tech"].buttons["Fail"].tap()
        XCTAssertTrue(app.staticTexts["Loose battery tie-down"].waitForExistence(timeout: 10), "note shown")
        shot(app, "tech-failed")

        // And pass it again, as tech would once it's fixed.
        app.buttons["Pass car \(car)"].tap()
        XCTAssertTrue(app.buttons["Undo pass for car \(car)"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testCheckInFlow() throws {
        let pin = try XCTUnwrap(env["AXTIME_UITEST_REGISTRAR_PIN"].flatMap { $0.isEmpty ? nil : $0 })
        let app = try signIn(role: "Registrar", pin: pin)

        let all = app.buttons["All"]
        XCTAssertTrue(all.waitForExistence(timeout: 15), "check-in filter")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' checked in'")).firstMatch
            .waitForExistence(timeout: 10), "check-in count")
        shot(app, "checkin")

        // Check a driver in and undo it.
        all.tap()
        let checkIn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Check in car'")).firstMatch
        let undo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Undo check-in'")).firstMatch
        if !checkIn.waitForExistence(timeout: 5) {
            XCTAssertTrue(undo.waitForExistence(timeout: 5))
            undo.tap()
        }
        XCTAssertTrue(checkIn.waitForExistence(timeout: 10), "a driver to check in")
        let car = checkIn.label.replacingOccurrences(of: "Check in car ", with: "")
        checkIn.tap()
        XCTAssertTrue(app.buttons["Undo check-in for car \(car)"].waitForExistence(timeout: 10))
        shot(app, "checkin-checked-in")
        app.buttons["Undo check-in for car \(car)"].tap()
        XCTAssertTrue(app.buttons["Check in car \(car)"].waitForExistence(timeout: 10))

        // Fixing the number to one that's taken shows RM's reason.
        app.buttons["Fix number, class or car for car \(car)"].tap()
        let number = app.textFields["fixNumber"]
        XCTAssertTrue(number.waitForExistence(timeout: 5))
        shot(app, "checkin-fix")
        app.navigationBars["Fix entry"].buttons["Cancel"].tap()

        // A walk-up, added and checked in.
        let walkUp = app.buttons["addWalkUp"]
        XCTAssertTrue(walkUp.waitForExistence(timeout: 5), "Registrar can add walk-ups")
        walkUp.tap()
        let stamp = String(Int(Date().timeIntervalSince1970) % 10000)
        app.textFields["walkUpFirst"].tap()
        app.textFields["walkUpFirst"].typeText("Test")
        app.textFields["walkUpLast"].tap()
        app.textFields["walkUpLast"].typeText("Walkup\(stamp)")
        app.textFields["walkUpNumber"].tap()
        app.textFields["walkUpNumber"].typeText("9\(stamp)")
        app.buttons["classPicker"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'CS'")).firstMatch.tap()
        shot(app, "checkin-walkup")
        app.buttons["walkUpSave"].tap()
        XCTAssertTrue(app.buttons["Undo check-in for car 9\(stamp)"].waitForExistence(timeout: 10),
                      "walk-up added and checked in")
        shot(app, "checkin-walkup-added")
    }

    /// Connects, picks the event and signs in as `role`.
    @MainActor
    private func signIn(role: String, pin: String) throws -> XCUIApplication {
        let address = try XCTUnwrap(env["AXTIME_UITEST_ADDRESS"].flatMap { $0.isEmpty ? nil : $0 },
                                    "No server given")
        let eventName = env["AXTIME_UITEST_EVENT"] ?? ""

        let app = XCUIApplication()
        app.launchArguments = ["-AXtimeAddress", address]
        app.launch()
        shot(app, "connect")

        app.buttons["connect"].tap()
        let event = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", eventName)).firstMatch
        XCTAssertTrue(event.waitForExistence(timeout: 10), "event list")
        event.tap()

        let roleButton = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", role)).firstMatch
        XCTAssertTrue(roleButton.waitForExistence(timeout: 10), "role \(role)")
        roleButton.tap()
        let pinField = app.secureTextFields["pin"]
        XCTAssertTrue(pinField.waitForExistence(timeout: 10), "PIN field")
        pinField.tap()
        pinField.typeText(pin)
        app.buttons["signIn"].tap()
        return app
    }

    @MainActor
    func testConnectScreenShot() throws {
        try XCTSkipIf(env["AXTIME_UITEST_SHOTS"] == nil, "No screenshot folder given")
        let app = XCUIApplication()
        app.launchArguments = ["-AXtimeAddress", env["AXTIME_UITEST_ADDRESS"] ?? ""]
        app.launch()
        XCTAssertTrue(app.buttons["connect"].waitForExistence(timeout: 10))
        shot(app, "connect")
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        if !name.contains("testConnectScreenShot") {
            try XCTSkipIf((env["AXTIME_UITEST_ADDRESS"] ?? "").isEmpty, "No AXti.me RM server given")
        }
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let screenshot = app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["AXTIME_UITEST_SHOTS"] {
            let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
            try? screenshot.pngRepresentation.write(
                to: URL(fileURLWithPath: dir).appendingPathComponent("\(device)-\(name).png"))
        }
    }
}
