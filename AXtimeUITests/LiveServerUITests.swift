// SPDX-License-Identifier: MPL-2.0
import XCTest

/// Walks through connect → event → PIN → Cone Counter against a real AXti.me RM server.
///
/// Skipped unless you point it at one, because it needs a server with an event and a Cone
/// Counter PIN:
///
///     TEST_RUNNER_AXTIME_UITEST_ADDRESS=localhost:5181 \
///     TEST_RUNNER_AXTIME_UITEST_EVENT="Points Event #8" \
///     TEST_RUNNER_AXTIME_UITEST_PIN=123456 \
///     xcodebuild test -scheme AXtime -only-testing:AXtimeUITests …
///
/// Set `TEST_RUNNER_AXTIME_UITEST_SHOTS` to a folder to save screenshots there too.
final class LiveServerUITests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    @MainActor
    func testConeCounterFlow() throws {
        let address = try XCTUnwrap(env["AXTIME_UITEST_ADDRESS"].flatMap { $0.isEmpty ? nil : $0 },
                                    "No server given")
        let eventName = env["AXTIME_UITEST_EVENT"] ?? ""
        let pin = env["AXTIME_UITEST_PIN"] ?? ""

        let app = XCUIApplication()
        app.launchArguments = ["-AXtimeAddress", address]
        app.launch()
        shot(app, "connect")

        app.buttons["connect"].tap()
        let event = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", eventName)).firstMatch
        XCTAssertTrue(event.waitForExistence(timeout: 10), "event list")
        event.tap()

        let pinField = app.secureTextFields["pin"]
        XCTAssertTrue(pinField.waitForExistence(timeout: 10), "PIN field")
        pinField.tap()
        pinField.typeText(pin)
        app.buttons["signIn"].tap()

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
        if name.contains("testConeCounterFlow") {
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
