import XCTest

@MainActor final class AnswerTests: XCTestCase {
    func capture(_ name:String) {
        let a = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }
    func testUnpairedWelcome() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments.append("--qa-unpaired")
        app.launch()
        let start = app.buttons["session.toggle"]
        XCTAssertTrue(start.waitForExistence(timeout:5), app.debugDescription)
        XCTAssertTrue(start.label.contains("Get started"), start.label)
        capture("0-welcome")
        start.tap()
        let guide = app.navigationBars["Setup guide"]
        XCTAssertTrue(guide.waitForExistence(timeout:4), app.debugDescription)
        let mac = app.staticTexts["setup.step.0"]
        let developer = app.staticTexts["setup.step.1"]
        XCTAssertTrue(mac.waitForExistence(timeout:4), app.debugDescription)
        capture("0-setup-mac")
        app.buttons["setup.details"].tap()
        XCTAssertTrue(app.navigationBars["Get the Mac app"].waitForExistence(timeout:4), app.debugDescription)
        capture("0-requirements")
        app.navigationBars["Get the Mac app"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(mac.waitForExistence(timeout:4), app.debugDescription)
        app.buttons["Continue"].tap()
        XCTAssertTrue(developer.waitForExistence(timeout:4), app.debugDescription)
        capture("0-setup-developer")
        app.buttons["Previous step"].tap()
        XCTAssertTrue(mac.waitForExistence(timeout:4), app.debugDescription)
        guide.buttons["Done"].tap()
        XCTAssertTrue(guide.waitForNonExistence(timeout:4), app.debugDescription)
        XCTAssertTrue(start.isHittable)
        XCTAssertTrue(start.label.contains("Get started"), start.label)
    }

    func testAnswerPipeline() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let shell = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout:5))
        let ready = app.staticTexts["Ready to talk"]
        let title = app.staticTexts["Mobile Dive"]
        let start = app.buttons["session.toggle"]
        XCTAssertTrue(ready.waitForExistence(timeout:4), app.debugDescription)
        XCTAssertTrue(title.exists, app.debugDescription)
        XCTAssertLessThan(title.frame.maxY, ready.frame.minY)
        XCTAssertTrue(start.label.contains("Start Skydive"), start.label)
        XCTAssertGreaterThan(start.frame.minY, ready.frame.maxY)
        capture("0-ready")
        app.buttons["sharing.info"].tap()
        XCTAssertTrue(app.navigationBars["Screen & mic"].waitForExistence(timeout:4))
        capture("0-sharing-info")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout:4))
        app.buttons["Settings"].tap()
        let check = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "Check connection")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout:4),app.debugDescription)
        check.tap()
        let good = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "Mac controls and audio are ready.")).firstMatch
        XCTAssertTrue(good.waitForExistence(timeout:5), app.debugDescription)
        capture("1-connection")
        let toggle = app.switches["Answer notifications"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout:3),app.debugDescription)
        if toggle.value as? String != "1" {
            toggle.coordinate(withNormalizedOffset:CGVector(dx:0.91,dy:0.5)).tap()
            let alert = shell.alerts.firstMatch
            // Cold simulators can take several seconds to start the notification service.
            // This test always uses a new bundle ID and needs evidence of the real prompt.
            guard alert.waitForExistence(timeout:65) else {
                XCTFail("The simulator did not present the notification prompt")
                return
            }
            capture("2-permission")
            let labels = alert.staticTexts.allElementsBoundByIndex.map{$0.label}.joined(separator:" ")
            guard labels.contains("Mobile Dive QA") && labels.localizedCaseInsensitiveContains("notification") else {
                XCTFail("Unexpected permission dialog")
                return
            }
            alert.buttons["Allow"].tap()
            let on = NSPredicate(format:"value == %@", "1")
            let expected = XCTNSPredicateExpectation(predicate:on,object:toggle)
            XCTAssertEqual(XCTWaiter.wait(for:[expected],timeout:6),.completed,app.debugDescription)
        }
        capture("3-enabled")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(start.waitForExistence(timeout:4))
        start.tap()
        let correction = "Close the iPhone viewer on your Mac first. Wait a few seconds, then try again."
        XCTAssertTrue(app.staticTexts[correction].waitForExistence(timeout:5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Couldn’t start"].exists)
        XCTAssertFalse(app.staticTexts["Listening"].exists)
        capture("3-blocked")
        let orb = app.buttons["session.reset"]
        XCTAssertTrue(orb.waitForExistence(timeout:3), app.debugDescription)
        orb.tap()
        XCTAssertTrue(ready.waitForExistence(timeout:3))
        XCTAssertFalse(app.staticTexts[correction].exists)
        XCTAssertTrue(start.label.contains("Start Skydive"))
        capture("3-reset")
        start.tap()
        let paused = "Skydive paused at a usage limit. Review the Usage prompt in Skydive on your Mac before trying again."
        XCTAssertTrue(app.staticTexts[paused].waitForExistence(timeout:5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Couldn’t start"].exists)
        XCTAssertFalse(app.staticTexts["Listening"].exists)
        capture("3-usage")
        start.tap()
        XCTAssertTrue(app.staticTexts["Warming up"].waitForExistence(timeout:4), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Checking your Mac"].exists)
        XCTAssertFalse(app.staticTexts["Connecting…"].exists)
        capture("3-warming")
        XCTAssertTrue(app.staticTexts["Listening"].waitForExistence(timeout:10),app.debugDescription)
        XCTAssertTrue(title.exists, app.debugDescription)
        XCTAssertLessThan(title.frame.maxY, app.staticTexts["Listening"].frame.minY)
        let fg = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "1,411")).firstMatch
        XCTAssertTrue(fg.waitForExistence(timeout:5),app.debugDescription)
        sleep(1)
        capture("4-foreground")
        XCUIDevice.shared.press(.home)
        usleep(2200000)
        capture("5-banner")
        let label = shell.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@", "1,363")).firstMatch
        let visible = label.waitForExistence(timeout:2)
        print("visible SpringBoard match: \(visible)")
        XCTAssertTrue(visible)
        capture("5-notification")
        print("QA delivery element: " + label.label)
        sleep(1)
        app.activate()
        let bg = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "1,363")).firstMatch
        XCTAssertTrue(bg.waitForExistence(timeout:5),app.debugDescription)
        capture("6-return")
        bg.tap()
        XCTAssertTrue(app.staticTexts["47 times 29 is 1,363."].waitForExistence(timeout:4))
        capture("7-expanded")
        app.navigationBars["Skydive"].buttons["Clear answer"].tap()
        XCTAssertTrue(app.staticTexts["Control paused"].waitForExistence(timeout:5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Reconnecting…"].exists)
        XCTAssertTrue(start.isEnabled)
        XCTAssertFalse(app.buttons["practice.toggle"].isEnabled)
        capture("7-paused")
        XCTAssertTrue(app.staticTexts["Listening"].waitForExistence(timeout:9),app.debugDescription)
        let practice = app.buttons["practice.toggle"]
        let plus = app.buttons["practice.plus"]
        XCTAssertTrue(practice.waitForExistence(timeout:5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Listening"].exists)
        XCTAssertFalse(plus.exists)
        XCTAssertTrue(app.staticTexts["Go ahead, I’m listening"].waitForExistence(timeout:3))
        XCTAssertEqual(start.label, "End session")
        capture("8-cleared")
        app.buttons["Settings"].tap()
        let glow = app.switches["Voice glow"].firstMatch
        XCTAssertTrue(glow.waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["Pair a different Mac"].exists)
        XCTAssertTrue(app.buttons["End session"].exists)
        capture("8-live-settings")
        for value in ["0", "1"] {
            glow.coordinate(withNormalizedOffset:CGVector(dx:0.91,dy:0.5)).tap()
            let changed = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@", value),object:glow)
            XCTAssertEqual(XCTWaiter.wait(for:[changed],timeout:4),.completed)
        }
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(practice.waitForExistence(timeout:5))
        practice.tap()
        XCTAssertTrue(plus.waitForExistence(timeout:4), app.debugDescription)
        XCTAssertTrue(app.staticTexts["0"].exists)
        plus.tap()
        XCTAssertTrue(app.staticTexts["1"].waitForExistence(timeout:3))
        plus.tap()
        XCTAssertTrue(app.staticTexts["2"].waitForExistence(timeout:3))
        app.buttons["practice.minus"].tap()
        XCTAssertTrue(app.staticTexts["1"].waitForExistence(timeout:3))
        capture("8-practice")
        practice.tap()
        XCTAssertTrue(plus.waitForNonExistence(timeout:4), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Listening"].exists)
        start.tap()
        XCTAssertTrue(ready.waitForExistence(timeout:4))
        XCTAssertTrue(start.label.contains("Start Skydive"), start.label)
        capture("9-ended")
    }
}
