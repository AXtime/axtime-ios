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
/// The entry-code tests type a car label's code and press Return, as a USB or Bluetooth scanner
/// does (the camera needs a real device). Give one of the event's codes, e.g. from
/// `GET /api/v1/events/8/participants`, as `TEST_RUNNER_AXTIME_UITEST_ENTRY_CODE`.
///
/// The car photo test needs a club with photos on (Club settings, Photos) and a photo in the
/// device's library, which new simulators have.
///
/// The queue, tech and check-in tests change the event (they queue and remove a car, pass and
/// fail cars, check a driver in and out, add a walk-up), so run them against a demo or practice
/// event only.
///
/// On a server with several clubs, the tests pick the club with today's live event, or the one
/// whose name starts with `TEST_RUNNER_AXTIME_UITEST_CLUB`.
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
        // The line comes first; On course is below it, maybe below the fold.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'In line ('")).firstMatch.exists)
        shot(app, "car-queuer")

        // Queue the first car matching "1" that isn't queued yet, typed on the number pad.
        app.buttons["queueKey1"].tap()
        let free = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH 'Queue car' AND NOT (label CONTAINS 'already queued')")).firstMatch
        XCTAssertTrue(free.waitForExistence(timeout: 10), "search results")
        shot(app, "car-queuer-search")
        let number = try XCTUnwrap(free.label.split(separator: " ").dropFirst(2).first)
            .trimmingCharacters(in: CharacterSet(charactersIn: ","))
        free.tap()
        // Asked about first when they're from another run group than the one on course.
        let anyway = app.buttons["Queue anyway"]
        if anyway.waitForExistence(timeout: 2) { anyway.tap() }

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

    // MARK: - Car photos (from the library: the simulator has no camera)

    /// Tech takes a car's photo; then check-in and the Car Queuer see it. Needs a club with
    /// photos on and a photo in the device's library.
    @MainActor
    func testCarPhotoFlow() throws {
        let techPin = try XCTUnwrap(env["AXTIME_UITEST_TECH_PIN"].flatMap { $0.isEmpty ? nil : $0 })
        var app = try signIn(role: "Tech Inspector", pin: techPin)
        let all = app.buttons["All"]
        XCTAssertTrue(all.waitForExistence(timeout: 15), "Tech filter")
        all.tap()
        let take = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Take photo of car'")).firstMatch
        try XCTSkipUnless(take.waitForExistence(timeout: 10), "This club has photos off, or every car has one")
        shot(app, "photo-tech-before")
        let car = take.label.replacingOccurrences(of: "Take photo of car ", with: "")
        take.tap()
        pickFirstPhoto(app)
        let photo = app.buttons["Photo of car \(car)"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "car \(car)'s photo is on RM")
        shot(app, "photo-tech")
        photo.tap()
        XCTAssertTrue(app.images["carPhotoLarge"].waitForExistence(timeout: 10), "the large photo")
        XCTAssertTrue(app.buttons["Replace"].exists && app.buttons["Remove"].exists)
        sleep(1)
        shot(app, "photo-large")
        app.buttons["Done"].tap()

        if let pin = env["AXTIME_UITEST_REGISTRAR_PIN"], !pin.isEmpty {
            app = try signIn(role: "Registrar", pin: pin)
            XCTAssertTrue(app.buttons["All"].waitForExistence(timeout: 15), "check-in filter")
            app.buttons["All"].tap()
            let search = app.searchFields.firstMatch
            search.tap()
            search.typeText(car)
            XCTAssertTrue(app.buttons["Photo of car \(car)"].firstMatch.waitForExistence(timeout: 10), "check-in sees it")
            shot(app, "photo-checkin")
        }
        if let pin = env["AXTIME_UITEST_QUEUER_PIN"], !pin.isEmpty {
            app = try signIn(role: "Car Queuer", pin: pin)
            let search = app.textFields["queueSearch"]
            XCTAssertTrue(search.waitForExistence(timeout: 15), "Car Queuer search")
            search.tap()
            search.typeText(car)
            let thumb = app.buttons["Photo of car \(car)"].firstMatch
            XCTAssertTrue(thumb.waitForExistence(timeout: 10), "the grid sees it")
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Take photo'")).firstMatch.exists)
            shot(app, "photo-queuer")
            thumb.tap()
            XCTAssertTrue(app.images["carPhotoLarge"].waitForExistence(timeout: 10), "the large photo")
            XCTAssertFalse(app.buttons["Remove"].exists, "the grid only looks")
            app.buttons["Done"].tap()

            // In line it has its photo too.
            let queue = app.buttons.matching(NSPredicate(
                format: "label BEGINSWITH %@ AND NOT (label CONTAINS 'already queued')", "Queue car \(car),")).firstMatch
            if queue.waitForExistence(timeout: 5) {
                queue.tap()
                let remove = app.buttons["Take car \(car) out of the queue"]
                XCTAssertTrue(remove.waitForExistence(timeout: 10), "car \(car) in the queue")
                shot(app, "photo-queue")
                try takeOut(app, car)
            }
        }

        // And away again, so the test can run twice.
        app = try signIn(role: "Tech Inspector", pin: techPin)
        XCTAssertTrue(app.buttons["All"].waitForExistence(timeout: 15))
        app.buttons["All"].tap()
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText(car)
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        app.buttons["Remove"].tap()
        app.buttons["Remove photo"].tap()
        XCTAssertTrue(app.buttons["Take photo of car \(car)"].firstMatch.waitForExistence(timeout: 10), "removed")
    }

    /// Someone sends an event photo without a PIN, then the Photographer opens and approves it.
    /// Needs a club that lets anyone send photos, with approval, and a device not signed in to
    /// this server: RM approves volunteers' photos itself.
    /// Once per event: it ends by blocking this computer's address from sending more, which RM
    /// can't undo. Refresh the demo data to run it again.
    @MainActor
    func testEventPhotoFlow() throws {
        let pin = try XCTUnwrap(env["AXTIME_UITEST_PHOTOGRAPHER_PIN"].flatMap { $0.isEmpty ? nil : $0 })
        var app = try openEvent()
        let link = app.buttons["eventPhotos"]
        try XCTSkipUnless(link.waitForExistence(timeout: 10), "This club has photos off")
        link.tap()
        let choose = app.buttons["choosePhotos"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10), "anyone may send")
        shot(app, "event-photos")
        choose.tap()
        pickFirstPhoto(app)
        // "Add" up to iOS 26, "Done" from iOS 27.
        app.buttons.matching(NSPredicate(format: "label IN {'Add', 'Done'}")).firstMatch.tap()
        let caption = "Test \(Int(Date().timeIntervalSince1970) % 100_000)"
        let field = app.textViews["photoCaption"].exists ? app.textViews["photoCaption"] : app.textFields["photoCaption"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the form")
        field.tap()
        field.typeText(caption)
        app.switches["photoConsent"].switches.firstMatch.tap()
        shot(app, "event-photo-form")
        app.buttons["sendPhotos"].tap()
        let sent = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Waiting for approval' AND label CONTAINS %@", caption)).firstMatch
        let shown = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Shown' AND label CONTAINS %@", caption)).firstMatch
        let arrived = sent.waitForExistence(timeout: 30)
        try XCTSkipIf(shown.exists, "This device is signed in as a volunteer, whose photos need no approval")
        XCTAssertTrue(arrived, "waiting for approval")
        shot(app, "event-photo-sent")

        app = try signIn(role: "Photographer", pin: pin)
        let tile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo '")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "a photo to check")
        shot(app, "photo-review")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tick Photo'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["approveSelected"].waitForExistence(timeout: 5))
        shot(app, "photo-review-ticked")
        app.buttons["approveSelected"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shown'")).firstMatch.tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 10), "shown")
        tile.tap()
        XCTAssertTrue(app.buttons["Hide"].waitForExistence(timeout: 10), "the decision")
        sleep(1)
        shot(app, "photo-review-open")
        app.buttons["Hide"].tap()

        // A visitor sent it, so they can be blocked.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Hidden'")).firstMatch.tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 10), "hidden")
        tile.tap()
        let block = app.buttons["Block this sender"]
        reveal(block, in: app)
        block.tap()
        XCTAssertTrue(app.buttons["Block sender"].waitForExistence(timeout: 5), "asks first")
        shot(app, "photo-review-block")
        app.buttons["Block sender"].tap()
        XCTAssertTrue(block.waitForNonExistence(timeout: 10), "RM took the block")
    }

    /// The system's photo picker runs outside the app, but its photos are reachable from it.
    @MainActor
    private func pickFirstPhoto(_ app: XCUIApplication) {
        // Not the app's own photo icons, which are still there behind the picker.
        let picture = app.images.matching(NSPredicate(
            format: "label BEGINSWITH 'Photo' AND NOT (identifier BEGINSWITH 'photo')")).firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 15), "the photo library")
        picture.tap()
    }

    // MARK: - Entry codes (typed, as a keyboard-wedge scanner sends them)

    private func entryCode() throws -> String {
        try XCTUnwrap(env["AXTIME_UITEST_ENTRY_CODE"].flatMap { $0.isEmpty ? nil : $0 }, "No entry code given")
    }

    /// The same code from another event: the event id one higher.
    private func otherEventCode(_ code: String) -> String {
        var parts = code.split(separator: "-").map(String.init)
        parts[1] = String((Int(parts[1]) ?? 0) + 1)
        return parts.joined(separator: "-")
    }

    private func label(_ app: XCUIApplication, beginningWith text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    @MainActor
    func testCarQueuerEntryCode() throws {
        let pin = try XCTUnwrap(env["AXTIME_UITEST_QUEUER_PIN"].flatMap { $0.isEmpty ? nil : $0 })
        let code = try entryCode()
        let app = try signIn(role: "Car Queuer", pin: pin)
        let search = app.textFields["queueSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 15), "Car Queuer search")
        XCTAssertTrue(app.buttons["scanLabel"].waitForExistence(timeout: 5), "camera button (RM has entry codes)")

        // Another event's label is refused on the spot.
        search.tap()
        search.typeText(otherEventCode(code) + "\n")
        XCTAssertTrue(app.staticTexts["That label is from another event."].waitForExistence(timeout: 5))
        shot(app, "queuer-code-other-event")

        // This event's label, in lower case with colons (a scanner on another layout), queues them.
        // If an earlier run left them in line, RM says so: take them out and scan again.
        let scan = code.lowercased().replacingOccurrences(of: "-", with: ":") + "\n"
        search.typeText(scan)
        let queued = label(app, beginningWith: "Queued #")
        let already = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'is already in the queue.'")).firstMatch
        XCTAssertTrue(queued.waitForExistence(timeout: 10) || already.exists, "the scan found the driver")
        if already.exists {
            let number = try XCTUnwrap(already.label.dropFirst().split(separator: " ").first)
            try takeOut(app, String(number))
            search.tap()
            search.typeText(scan)
        }
        XCTAssertTrue(queued.waitForExistence(timeout: 10), "queued from the code")
        shot(app, "queuer-code-queued")
        let number = try XCTUnwrap(queued.label.dropFirst("Queued #".count).split(separator: " ").first)

        // Again: RM says they're already in line, and nothing more is queued.
        search.typeText(code + "\n")
        XCTAssertTrue(already.waitForExistence(timeout: 10), "already queued")
        XCTAssertTrue(already.label.hasPrefix("#\(number) "))
        shot(app, "queuer-code-already-queued")

        try takeOut(app, String(number))
    }

    /// Takes a car out of the queue; it's at the back of the line, so maybe below the fold.
    @MainActor
    private func takeOut(_ app: XCUIApplication, _ number: String) throws {
        let remove = app.buttons["Take car \(number) out of the queue"]
        let list = app.collectionViews.firstMatch
        // Drag in the top part of the list: on iPhone the keyboard covers the rest.
        for _ in 0..<12 where !remove.exists || !remove.isHittable {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
        }
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        remove.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: remove)
        waitForExpectations(timeout: 10)
    }

    @MainActor
    func testCheckInEntryCode() throws {
        let pin = try XCTUnwrap(env["AXTIME_UITEST_REGISTRAR_PIN"].flatMap { $0.isEmpty ? nil : $0 })
        let code = try entryCode()
        let app = try signIn(role: "Registrar", pin: pin)
        XCTAssertTrue(app.buttons["All"].waitForExistence(timeout: 15), "check-in filter")
        XCTAssertTrue(app.buttons["scanLabel"].waitForExistence(timeout: 5), "camera button (RM has entry codes)")

        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText(code + "\n")
        let done = label(app, beginningWith: "Checked in #")
        let already = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'is already checked in.'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10) || already.exists, "the scan found the driver")
        shot(app, "checkin-code")
        let notice = done.exists ? done.label : already.label
        let number = try XCTUnwrap(notice.split(separator: "#").last?.split(separator: " ").first)
        let undo = app.buttons["Undo check-in for car \(number)"]
        XCTAssertTrue(undo.waitForExistence(timeout: 10), "their row, checked in")
        if done.exists {
            undo.tap()  // Undo still works after a scan.
            XCTAssertTrue(app.buttons["Check in car \(number)"].waitForExistence(timeout: 10))
            shot(app, "checkin-code-undone")
        }
    }

    @MainActor
    func testTechEntryCode() throws {
        let pin = try XCTUnwrap(env["AXTIME_UITEST_TECH_PIN"].flatMap { $0.isEmpty ? nil : $0 })
        let code = try entryCode()
        let app = try signIn(role: "Tech Inspector", pin: pin)
        XCTAssertTrue(app.buttons["All"].waitForExistence(timeout: 15), "Tech filter")
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText(code + "\n")
        let found = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' tech.' OR label ENDSWITH 'not teched yet.'")).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: 10), "the scan found the car")
        let number = try XCTUnwrap(found.label.dropFirst().split(separator: " ").first)
        XCTAssertTrue(app.staticTexts[String(number)].exists, "their row")
        shot(app, "tech-code")
    }

    /// Scrolls down to something below the fold, as at a large text size.
    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 where !element.exists || !element.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
        }
    }

    /// Connects and picks the event.
    @MainActor
    private func openEvent() throws -> XCUIApplication {
        let address = try XCTUnwrap(env["AXTIME_UITEST_ADDRESS"].flatMap { $0.isEmpty ? nil : $0 },
                                    "No server given")
        let eventName = env["AXTIME_UITEST_EVENT"] ?? ""

        let app = XCUIApplication()
        app.launchArguments = ["-AXtimeAddress", address]
        if let size = env["AXTIME_UITEST_TEXT_SIZE"], !size.isEmpty {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"]
        }
        app.launch()
        shot(app, "connect")

        reveal(app.buttons["connect"], in: app)
        app.buttons["connect"].tap()
        // A server with several clubs asks for the club first: the one named, else today's live one.
        let clubs = app.navigationBars["Choose the club"]
        let event = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", eventName)).firstMatch
        let deadline = Date().addingTimeInterval(10)
        while !clubs.exists && !event.exists && Date() < deadline { usleep(200_000) }
        if clubs.exists {
            let clubName = env["AXTIME_UITEST_CLUB"] ?? ""
            let club = clubName.isEmpty
                ? app.buttons.containing(NSPredicate(format: "label ENDSWITH ', live event today'")).firstMatch
                : app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", clubName)).firstMatch
            XCTAssertTrue(club.waitForExistence(timeout: 10), "club list")
            club.tap()
        }
        XCTAssertTrue(event.waitForExistence(timeout: 10), "event list")
        event.tap()
        return app
    }

    /// Connects, picks the event and signs in as `role`.
    @MainActor
    private func signIn(role: String, pin: String) throws -> XCUIApplication {
        let app = try openEvent()
        let roleButton = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", role)).firstMatch
        _ = roleButton.waitForExistence(timeout: 5)
        reveal(roleButton, in: app)
        XCTAssertTrue(roleButton.waitForExistence(timeout: 10), "role \(role)")
        roleButton.tap()
        let pinField = app.secureTextFields["pin"]
        _ = pinField.waitForExistence(timeout: 2)
        reveal(pinField, in: app)
        XCTAssertTrue(pinField.waitForExistence(timeout: 10), "PIN field")
        pinField.tap()
        pinField.typeText(pin)
        reveal(app.buttons["signIn"], in: app)
        app.buttons["signIn"].tap()
        return app
    }

    /// Pictures of every event-day screen and the event's results, to look over by eye at a text
    /// size and orientation: `TEST_RUNNER_AXTIME_UITEST_TEXT_SIZE=AccessibilityXXXL` (default
    /// `L`) and `TEST_RUNNER_AXTIME_UITEST_LANDSCAPE=1`. Changes nothing on the server.
    @MainActor
    func testScreenTour() throws {
        try XCTSkipIf(env["AXTIME_UITEST_SHOTS"] == nil, "No screenshot folder given")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = env["AXTIME_UITEST_LANDSCAPE"] == "1" ? .landscapeLeft : .portrait

        var app = try openEvent()
        sleep(1)
        shot(app, "tour-roles")

        // A job's screen hides the tabs, so Results opens from here.
        app.buttons["Results"].firstMatch.tap()
        sleep(3)
        shot(app, "tour-results")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '1, #'")).firstMatch
        if row.waitForExistence(timeout: 5) {
            row.tap()
            sleep(1)
            shot(app, "tour-driver")
            app.buttons["Done"].firstMatch.tap()
        }
        app.swipeUp()
        sleep(1)
        shot(app, "tour-results-scrolled")

        app = try signIn(role: "Cone Counter", pin: env["AXTIME_UITEST_PIN"] ?? "")
        sleep(3)
        shot(app, "tour-cones")

        app = try signIn(role: "Car Queuer", pin: env["AXTIME_UITEST_QUEUER_PIN"] ?? "")
        sleep(3)
        shot(app, "tour-queuer")
        if app.buttons["queueKey1"].exists { app.buttons["queueKey1"].tap() }
        sleep(1)
        shot(app, "tour-queuer-search")

        app = try signIn(role: "Tech Inspector", pin: env["AXTIME_UITEST_TECH_PIN"] ?? "")
        sleep(3)
        app.buttons["All"].firstMatch.tap()
        sleep(1)
        shot(app, "tour-tech")

        app = try signIn(role: "Registrar", pin: env["AXTIME_UITEST_REGISTRAR_PIN"] ?? "")
        sleep(3)
        app.buttons["All"].firstMatch.tap()
        sleep(1)
        shot(app, "tour-checkin")
        let fix = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fix number, class or car'")).firstMatch
        if fix.waitForExistence(timeout: 5) {
            fix.tap()
            sleep(1)
            shot(app, "tour-fix")
            app.buttons["Cancel"].firstMatch.tap()
        }
        app.buttons["addWalkUp"].firstMatch.tap()
        sleep(1)
        shot(app, "tour-walkup")
    }

    /// Skipped unless the event has an announcement showing now. Write one on RM's event page.
    @MainActor
    func testAnnouncements() throws {
        let app = try signIn(role: "Cone Counter", pin: env["AXTIME_UITEST_PIN"] ?? "")
        let banner = app.buttons["announcement"].firstMatch
        try XCTSkipIf(!banner.waitForExistence(timeout: 10), "No announcement on this event")
        banner.tap()
        XCTAssertTrue(app.navigationBars["Announcements"].waitForExistence(timeout: 5), "the list")
        shot(app, "announcements")
        app.buttons["Done"].firstMatch.tap()

        // Closing one shows the next, until none is left.
        let close = app.buttons["closeAnnouncement"].firstMatch
        for _ in 0..<20 where close.waitForExistence(timeout: 2) { close.tap() }
        XCTAssertFalse(banner.exists, "closed announcements stay away")
        shot(app, "announcements-closed")
        app.buttons["announcementsList"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Announcements"].waitForExistence(timeout: 5), "still in the list")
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
        // The app's own picture comes out cropped in landscape.
        let screenshot = XCUIDevice.shared.orientation.isLandscape ? XCUIScreen.main.screenshot() : app.screenshot()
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
