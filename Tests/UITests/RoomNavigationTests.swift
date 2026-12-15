import XCTest

final class RoomNavigationTests: XCTestCase {
    func testScanReviewPlacesAndPersistsTwoNamedSensors() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestScanReview"]
        app.launch()

        app.buttons["roomOptions"].tap()
        app.buttons["Review sample scan"].tap()
        XCTAssertTrue(app.navigationBars["Scan setup"].waitForExistence(timeout: 5))
        let names = ["Thermometer A", "Thermometer B"]
        for name in names {
            let sensor = app.switches[name]
            XCTAssertTrue(sensor.waitForExistence(timeout: 5))
            XCTAssertEqual(sensor.value as? String, "0")
            sensor.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            XCTAssertEqual(sensor.value as? String, "1")
        }
        app.buttons["Start scan"].tap()
        XCTAssertTrue(app.navigationBars["Review room"].waitForExistence(timeout: 10))
        let nameField = app.textFields["Room name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        if !nameField.isHittable { app.swipeUp() }
        let previousName = try XCTUnwrap(nameField.value as? String)
        nameField.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let roomName = "Sensor review " + UUID().uuidString.prefix(6)
        nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previousName.count) + roomName + "\n")

        let addSensor = app.buttons["Add sensor"]
        XCTAssertTrue(addSensor.waitForExistence(timeout: 5))
        if !addSensor.isHittable { app.swipeUp() }
        addSensor.tap()
        app.buttons["Thermometer A"].tap()
        XCTAssertTrue(app.navigationBars["Place Thermometer A"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(addSensor.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Thermometer A"].exists)

        for (index, name) in names.enumerated() {
            let place = app.buttons["Place \(name)"]
            XCTAssertTrue(place.waitForExistence(timeout: 5))
            if !place.isHittable { app.swipeUp() }
            place.tap()
            XCTAssertTrue(app.navigationBars["Place \(name)"].waitForExistence(timeout: 5))
            let scene = app.otherElements["sensorPlacementScene"].firstMatch
            XCTAssertTrue(scene.waitForExistence(timeout: 5))
            let x = index == 0 ? 0.48 : 0.52
            scene.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.60)).tap()
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5))
        }

        let save = app.buttons["Save room"]
        if !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.staticTexts["Saved on this iPhone"].waitForExistence(timeout: 10))

        app.terminate()
        app.launchArguments = []
        app.launch()
        let savedRoom = app.staticTexts[String(roomName)].firstMatch
        XCTAssertTrue(savedRoom.waitForExistence(timeout: 10))
        savedRoom.tap()
        app.buttons["Explore room & equipment"].tap()
        for name in names {
            XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 5))
        }
    }

    func testLinkTwoRoomsAndEnterFromTheDoorway() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Add home"].tap()
        let homeName = "Test home " + UUID().uuidString.prefix(6)
        let name = app.textFields["Home name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText(String(homeName))
        app.buttons["Save"].tap()
        let home = app.staticTexts[String(homeName)].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        home.tap()

        let firstRoom = "Sample room · simulated"
        let secondRoom = "Sample room 2 · simulated"
        for room in [firstRoom, secondRoom] {
            XCTAssertTrue(app.buttons["homeOptions"].waitForExistence(timeout: 5))
            app.buttons["homeOptions"].tap()
            app.buttons["Add sample room"].tap()
            XCTAssertTrue(app.staticTexts[room].firstMatch.waitForExistence(timeout: 5))
        }

        app.buttons["Link rooms"].tap()
        for label in ["Mark first doorway", "Mark second doorway"] {
            let mark = app.buttons[label]
            XCTAssertTrue(mark.waitForExistence(timeout: 5))
            mark.tap()
            let plan = app.otherElements["doorwayPlan"].firstMatch
            XCTAssertTrue(plan.waitForExistence(timeout: 5))
            plan.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.653)).tap()
            plan.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50)).tap()
            app.buttons["Use doorway"].tap()
        }
        app.buttons["Save link"].tap()
        let layout = app.buttons["View 3D layout"]
        XCTAssertTrue(layout.waitForExistence(timeout: 5))
        app.buttons["editDoorways"].tap()
        app.buttons["Change first doorway"].tap()
        XCTAssertTrue(app.switches["Snap to nearest wall"].waitForExistence(timeout: 5))
        let plan = app.otherElements["doorwayPlan"].firstMatch
        plan.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.63)).tap()
        plan.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50)).tap()
        app.buttons["Use doorway"].tap()
        app.buttons["Save changes"].tap()
        layout.tap()
        XCTAssertTrue(app.staticTexts["2 aligned rooms"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.otherElements["homeLayoutScene"].firstMatch.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Connected 3D home layout"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Done"].tap()

        app.staticTexts[firstRoom].firstMatch.tap()
        app.buttons["Explore room & equipment"].tap()
        let enter = app.buttons["Enter \(secondRoom)"]
        XCTAssertTrue(enter.waitForExistence(timeout: 10))
        enter.tap()
        XCTAssertTrue(app.navigationBars[secondRoom].waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls.buttons["Walk inside"].isSelected)
        app.buttons["Enter \(firstRoom)"].tap()
        XCTAssertTrue(app.navigationBars[firstRoom].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()

        app.terminate()
        app.launch()
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        home.tap()
        XCTAssertTrue(layout.waitForExistence(timeout: 5))
    }

    func testSampleRoomNavigationAndEquipmentPersistence() {
        continueAfterFailure = false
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
        field.typeText(String(name) + "\n")
        let enableAlarm = app.switches["Enable temperature alarm"]
        if !enableAlarm.isHittable { app.swipeUp() }
        enableAlarm.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let threshold = app.textFields["Limit in °C"]
        XCTAssertTrue(threshold.waitForExistence(timeout: 5))
        threshold.tap()
        let oldLimit = threshold.value as? String ?? "28"
        threshold.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: oldLimit.count) + "22")
        app.buttons["Save"].tap()
        let equipment = app.buttons[String(name)].firstMatch
        XCTAssertTrue(equipment.waitForExistence(timeout: 5))
        equipment.tap()
        XCTAssertTrue(app.staticTexts["No readings yet"].waitForExistence(timeout: 5))
        app.buttons["Start demo readings"].tap()
        XCTAssertTrue(app.staticTexts["SIMULATED · saved on this iPhone"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Temperature alarm active"].waitForExistence(timeout: 5))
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
