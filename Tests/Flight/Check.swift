import XCTest

@MainActor final class UI: XCTestCase {
    func open(_ args: String...) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        // Active states intentionally hide Settings. Wait for the relevant
        // view rather than requiring a hidden control in their AX tree.
        if !args.contains("--test-preview") {
            XCTAssertTrue(app.buttons["flight.settings"].firstMatch.waitForExistence(timeout: 12))
        }
        return app
    }
    @discardableResult
    func button(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let element = app.buttons[name].firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 6), name)
        XCTAssertTrue(element.isHittable && element.isEnabled, name)
        return element
    }
    func visible(_ app: XCUIApplication, _ text: String, _ why: String = "") {
        XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 8), why.isEmpty ? text : why)
    }
    func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = "flight-" + name
        image.lifetime = .keepAlways
        add(image)
    }
    func testVoicePresentation() {
        for (state, title) in [("warming", "Warming up"), ("listening", "I’m listening")] {
            let app = open("--test-paired", "--test-signed-in", "--test-preview", state)
            defer { app.terminate() }
            visible(app, title)
            let stop = button(app, "flight.stop")
            XCTAssertGreaterThanOrEqual(stop.frame.height, 44)
            XCTAssertFalse(app.buttons["flight.start"].exists)
            let settings = app.buttons["flight.settings"].firstMatch
            XCTAssertFalse(settings.exists && settings.isHittable)
            capture(app, state)
            stop.tap()
            button(app, "flight.start")
        }
    }

    func testReplyAndReturn() {
        let app = open("--test-paired", "--test-signed-in", "--test-preview", "reply")
        defer { app.terminate() }
        let reply = button(app, "flight.answer")
        capture(app, "reply")
        reply.tap()
        visible(app, "83 × 17 is 1,411.")
        button(app, "flight.done")
        capture(app, "answer")
        button(app, "flight.done").tap()
        button(app, "flight.start")
        button(app, "flight.settings").tap()
        button(app, "flight.logout")
        capture(app, "account")
        button(app, "flight.done").tap()
        button(app, "flight.answer")
    }

    /// Coming back during a call is for answering. Only Stop ends it.
    func testAnsweringDuringCall() {
        let app = open("--test-paired", "--test-signed-in", "--test-preview", "asking")
        visible(app, "Allow this step?")
        XCTAssertTrue(app.staticTexts["flight.ask"].label.contains("Send “Running ten minutes late” to Sam"))
        button(app, "flight.deny")
        button(app, "flight.stop")
        capture(app, "asking")
        button(app, "flight.allow").tap()
        visible(app, "You said yes.")
        button(app, "flight.stop")
        app.terminate()

        let talk = open("--test-paired", "--test-signed-in", "--test-preview", "question")
        defer { talk.terminate() }
        visible(talk, "I’m listening")
        XCTAssertTrue(talk.staticTexts["flight.said"].label.hasSuffix("Which one should I book?"))
        let field = talk.descendants(matching: .any)["flight.reply"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        XCTAssertFalse(talk.buttons["flight.send"].isEnabled)
        capture(talk, "question")
        field.tap()
        field.typeText("The later one")
        button(talk, "flight.send").tap()
        visible(talk, "You wrote: The later one")
        button(talk, "flight.stop").tap()
        button(talk, "flight.start")
    }

    func testPreparing() {
        let app=open("--test-missing","--test-progress")
        defer {app.terminate()}
        // The download is announced before setup starts and needs no tap.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","downloads 20.5 MB")).firstMatch.waitForExistence(timeout:6))
        button(app,"flight.pair").tap()
        visible(app,"Preparing")
        XCTAssertFalse(app.buttons["flight.prepare"].exists)
        XCTAssertTrue(app.progressIndicators["flight.preparation.progress"].waitForExistence(timeout:6))
        capture(app,"preparing")
        XCTAssertEqual(app.progressIndicators.count,1,app.debugDescription)
        XCTAssertTrue((app.progressIndicators.firstMatch.value as? String)?.contains("49") == true)
        XCTAssertGreaterThanOrEqual(app.buttons["flight.stop"].frame.height,44)
        for word in ["Developer","GitHub","signing","20.5 MB","Apple","ticket"] {
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format:"label CONTAINS[c] %@",word)).firstMatch.exists)
        }
        button(app,"flight.stop").tap()
        button(app,"flight.verify")
        XCTAssertFalse(app.buttons["flight.start"].exists)
    }
    func testPairingRecovery() {
        let app=open("--test-paired","--test-signed-in","--test-repair","--test-missing")
        defer {app.terminate()}
        // The check runs by itself when setup isn't finished.
        visible(app,"Pair this iPhone again")
        button(app,"flight.repair")
        capture(app,"reconnect")
        button(app,"flight.repair").tap()
        visible(app,"Controls verified")
        button(app,"flight.finish")
        XCTAssertFalse(app.buttons["flight.start"].exists)
    }
    /// A failure names itself, says what to do and offers a private report.
    func testFaultExplainsItself() {
        let app=open("--test-paired","--test-signed-in","--test-not-found")
        defer {app.terminate()}
        button(app,"flight.settings").tap()
        button(app,"flight.guide").tap()
        button(app,"flight.verify").tap()
        visible(app,"Controls aren’t running")
        XCTAssertTrue(app.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH %@","Step 1. Check that Developer Mode is on")).firstMatch.waitForExistence(timeout:6))
        let details=button(app,"flight.fault.details")
        XCTAssertTrue(details.label.contains("MD-31"))
        XCTAssertGreaterThanOrEqual(details.frame.height,44)
        capture(app,"fault")
        details.tap()
        let report=app.staticTexts["flight.fault.report"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout:6))
        XCTAssertTrue(report.label.contains("greeting no-answer port 49152"))
        XCTAssertTrue(app.buttons["flight.fault.guide"].exists || app.links["flight.fault.guide"].exists)
        button(app,"flight.fault.share")
        button(app,"flight.fault.copy").tap()
        XCTAssertTrue(app.buttons["Copied"].firstMatch.waitForExistence(timeout:4))
        capture(app,"report")
        button(app,"flight.fault.done").tap()
        button(app,"flight.verify").tap()
        visible(app,"Controls verified")
        XCTAssertFalse(app.buttons["flight.fault.details"].exists)
    }
    func testPairingTimeoutExplainsDeveloperMode() {
        let app=open("--test-pair-timeout")
        defer {app.terminate()}
        button(app,"flight.pair").tap()
        visible(app,"Pairing timed out")
        XCTAssertTrue(app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@","If Developer Mode isn’t listed")).firstMatch.waitForExistence(timeout:6))
        button(app,"flight.repair")
        XCTAssertTrue(app.buttons["flight.fault.details"].firstMatch.label.contains("MD-12"))
    }
    func testTapFault() {
        let app=open("--test-paired","--test-tap-fault")
        defer {app.terminate()}
        button(app,"flight.settings").tap()
        button(app,"flight.test").tap()
        button(app,"Test one tap").tap()
        visible(app,"The control connection stalled")
        capture(app,"tapfault")
        XCTAssertTrue(app.buttons["flight.fault.details"].firstMatch.waitForExistence(timeout:4))
        button(app,"Test one tap")
    }
    func testReturningGuide() {
        let app = open("--test-paired","--test-signed-in","--test-missing")
        defer { app.terminate() }
        button(app,"flight.settings").tap()
        button(app,"flight.guide").tap()
        visible(app,"Check this iPhone")
        capture(app,"paired")
        button(app,"flight.verify").tap()
        visible(app,"Controls verified")
        capture(app,"finished")
        button(app,"flight.guide.tap").tap()
        button(app,"Test one tap")
        app.navigationBars["Local controls"].buttons.firstMatch.tap()
        button(app,"flight.finish").tap()
        button(app,"flight.start")
        app.terminate()
        app.launch()
        button(app,"flight.start")
        XCTAssertFalse(app.buttons["flight.verify"].exists)
    }
    func testGuestPairingAndAccountEntry() {
        let app = open()
        defer { app.terminate() }
        visible(app,"Your iPhone, by voice")
        XCTAssertFalse(app.buttons["flight.start"].exists)
        button(app,"flight.pair")
        capture(app,"guest")
        button(app,"flight.help").tap()
        button(app,"flight.done")
        capture(app,"help")
        button(app,"flight.done").tap()
        button(app,"flight.pair").tap()
        visible(app,"Controls verified")
        button(app,"flight.connect")
        visible(app,"Independent app. Experimental sign-in opens in Safari and may be labeled Codex.")
        XCTAssertFalse(app.buttons["test.closeLogin"].exists)
        capture(app,"connect")
        button(app,"flight.connect").tap()
        button(app,"test.closeLogin").tap()
        button(app,"flight.connect")
        XCTAssertFalse(app.buttons["flight.start"].exists)
    }
    func testForegroundTouch() {
        let app = open("--test-paired")
        defer { app.terminate() }
        button(app,"flight.settings").tap()
        button(app,"flight.test")
        capture(app,"settings")
        button(app,"flight.test").tap()
        button(app,"Test one tap")
        capture(app,"tap")
        button(app,"Test one tap").tap()
        visible(app,"No verified tap","A positive transport response is not an actual tap")
        button(app,"Test one tap").tap()
        visible(app,"Testing")
        button(app,"Cancel").tap()
        visible(app,"Test stopped")
        button(app,"Test one tap").tap()
        visible(app,"Testing")
        app.images["Local touch target"].firstMatch.tap()
        visible(app,"Touch verified","Only the actual event can confirm")
        capture(app,"target")
        app.navigationBars["Local controls"].buttons.firstMatch.tap()
        // Setup checked the controls by itself when the app opened.
        button(app,"flight.connect")
    }
    func testMissingSupportBeforeSignIn() {
        let app = open("--test-missing")
        defer { app.terminate() }
        button(app,"flight.pair").tap()
        visible(app,"Controls verified")
        button(app,"flight.connect")
        XCTAssertFalse(app.buttons["test.closeLogin"].exists)
        XCTAssertFalse(app.buttons["flight.start"].exists)
    }
    func testCheckCannotStartSharing() {
        let app = open("--test-paired","--test-signed-in")
        defer { app.terminate() }
        if app.buttons["flight.skip"].exists { button(app,"flight.skip").tap() }
        button(app,"flight.settings").tap()
        button(app,"flight.check").tap()
        visible(app,"Controls verified")
        button(app,"flight.start")
        XCTAssertFalse(app.buttons["flight.stop"].exists)
        XCTAssertFalse(app.staticTexts["Share your screen"].exists)
    }
    func testErrorRecoveryAndSharingCancel() {
        let app = open("--test-paired","--test-signed-in","--test-error")
        defer { app.terminate() }
        if app.buttons["flight.skip"].exists { button(app,"flight.skip").tap() }
        if app.buttons["flight.dismiss"].exists {button(app,"flight.dismiss").tap()}
        visible(app,"Ready when you are")
        button(app,"flight.start")
        capture(app,"ready")
        button(app,"flight.start").tap()
        visible(app,"Share your screen")
        capture(app,"sharing")
        let settings = app.buttons["flight.settings"].firstMatch
        XCTAssertTrue(!settings.exists || !settings.isHittable)
        button(app,"flight.stop").tap()
        button(app,"flight.start")
    }
}
