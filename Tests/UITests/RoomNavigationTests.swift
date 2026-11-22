import XCTest

final class RoomNavigationTests: XCTestCase {
    func testSampleRoomNavigationAndEquipmentPersistence() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["roomOptions"].tap()
        app.buttons["Add sample room"].tap()
        let sample = app.staticTexts["Sample room · simulated"].firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        sample.tap()
        app.buttons["Explore room & equipment"].tap()
        XCTAssertTrue(app.buttons["Add equipment"].waitForExistence(timeout: 10))
        app.segmentedControls["explorerAppearance"].buttons["Furnished"].tap()
        XCTAssertTrue(app.staticTexts["Representative furniture · equipment sizes are illustrative"].waitForExistence(timeout: 10))
        let furnished = XCTAttachment(screenshot: app.screenshot()); furnished.name = "Furnished room"; furnished.lifetime = .keepAlways
        add(furnished)
        app.segmentedControls["explorerAppearance"].buttons["Scan geometry"].tap()
        let original = XCTAttachment(screenshot: app.screenshot()); original.name = "Original scan boxes"; original.lifetime = .keepAlways
        add(original)
        app.segmentedControls["explorerAppearance"].buttons["Furnished"].tap()
        app.buttons["Add equipment"].tap()
        let scene = app.otherElements["roomScene"].firstMatch
        XCTAssertTrue(scene.waitForExistence(timeout: 5))
        scene.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).tap()
        let field = app.textFields["Name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let name = "Test sensor " + UUID().uuidString.prefix(6)
        field.typeText(String(name))
        app.buttons["Save"].tap()
        let equipment = app.buttons[String(name)].firstMatch
        XCTAssertTrue(equipment.waitForExistence(timeout: 5))
        equipment.tap()
        XCTAssertTrue(app.staticTexts["No readings yet"].waitForExistence(timeout: 5))
        app.buttons["Start demo readings"].tap()
        XCTAssertTrue(app.staticTexts["SIMULATED · saved on this iPhone"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        let liveCard = XCTAttachment(screenshot: app.screenshot()); liveCard.name = "Live 3D equipment card"; liveCard.lifetime = .keepAlways
        add(liveCard)
        equipment.tap()
        XCTAssertTrue(app.buttons["Stop demo readings"].waitForExistence(timeout: 5))
        app.buttons["Stop demo readings"].tap()
        XCTAssertTrue(app.buttons["Start demo readings"].exists)
        let demo = XCTAttachment(screenshot: app.screenshot()); demo.name = "On-device simulated readings"; demo.lifetime = .keepAlways
        add(demo)
        app.buttons["Done"].tap()
        let overview = XCTAttachment(screenshot: app.screenshot()); overview.name = "Overview with equipment"; overview.lifetime = .keepAlways
        add(overview)
        app.buttons["Walk inside"].tap()
        scene.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
        let start = scene.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: scene.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Walk inside with equipment"; shot.lifetime = .keepAlways
        add(shot)
        app.buttons["Close"].tap()
        app.buttons["Explore room & equipment"].tap()
        XCTAssertTrue(app.buttons[String(name)].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }
}
