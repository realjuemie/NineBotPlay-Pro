import XCTest
final class LaunchTests: XCTestCase {
    func testCustomContentSurvivesColdLaunch() {
        let app = XCUIApplication(); app.launch()
        let edit = app.buttons["editContents"]
        XCTAssertTrue(edit.waitForExistence(timeout: 15)); edit.tap()
        let picker = app.buttons["primaryPicker"]
        for _ in 0..<4 { if picker.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(picker.waitForExistence(timeout: 5)); picker.tap()
        let custom = app.buttons["自定义文字"]
        XCTAssertTrue(custom.waitForExistence(timeout: 5))
        for _ in 0..<4 { if custom.isHittable { break }; app.swipeUp() }
        custom.tap()
        // Navigation-link pickers keep the selection list open until Back.
        if !picker.waitForExistence(timeout: 2) { app.navigationBars.buttons.firstMatch.tap() }
        let field = app.textFields["customText"]
        for _ in 0..<5 { if field.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(field.isHittable); field.tap()
        let old = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + "Night Ride")
        app.buttons["finishEditing"].tap()
        app.terminate(); app.launch()
        XCTAssertTrue(edit.waitForExistence(timeout: 15)); edit.tap()
        for _ in 0..<5 { if field.isHittable { break }; app.swipeUp() }
        XCTAssertEqual(field.value as? String, "Night Ride")
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.lifetime = .keepAlways; add(attachment)
    }
    func testColdLaunchAndVehiclePage() {
        let app = XCUIApplication(); app.launch()
        XCTAssertTrue(app.navigationBars["NineBotPlay Pro"].waitForExistence(timeout: 15))
        let link = dockButton(in: app, title: "连接车机", fallback: "connectVehicle")
        for _ in 0..<5 { if link.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 5)); link.tap()
        XCTAssertTrue(app.navigationBars["连接车辆"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["scanVehicles"].exists)
        XCTAssertFalse(app.buttons["startProjection"].isEnabled)
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.lifetime = .keepAlways; add(attachment)
        app.terminate(); app.launch()
        XCTAssertTrue(app.navigationBars["NineBotPlay Pro"].waitForExistence(timeout: 10))
        let carPlay = dockButton(in: app, title: "CarPlay", fallback: "carPlayDock")
        XCTAssertTrue(carPlay.isHittable)
        carPlay.tap()
        XCTAssertTrue(app.navigationBars["CarPlay"].waitForExistence(timeout: 5))
        let wifi = app.textFields["carPlayWiFiName"]
        for _ in 0..<6 { if wifi.exists { break }; app.swipeUp() }
        XCTAssertTrue(wifi.exists)
        let home = dockButton(in: app, title: "首页", fallback: "homeDock")
        let carPlayCenter = carPlay.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let connectionCenter = link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let homeCenter = home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        carPlayCenter.press(forDuration: 0.55, thenDragTo: connectionCenter)
        XCTAssertTrue(app.navigationBars["连接车辆"].waitForExistence(timeout: 5))
        connectionCenter.press(forDuration: 0.55, thenDragTo: homeCenter)
        XCTAssertTrue(app.navigationBars["NineBotPlay Pro"].waitForExistence(timeout: 5))
        homeCenter.press(forDuration: 0.55, thenDragTo: carPlayCenter)
        XCTAssertTrue(app.navigationBars["CarPlay"].waitForExistence(timeout: 5))
        for _ in 0..<6 { if wifi.exists { break }; app.swipeUp() }
        XCTAssertTrue(wifi.exists)
        home.tap()
        XCTAssertTrue(app.navigationBars["NineBotPlay Pro"].waitForExistence(timeout: 5))
    }
    func testCarPlayPreviewDragDoesNotScrollForm() {
        let app = XCUIApplication()
        app.launchArguments = ["--verify-carplay-touch"]
        app.launch()
        let carPlay = dockButton(in: app, title: "CarPlay", fallback: "carPlayDock")
        XCTAssertTrue(carPlay.waitForExistence(timeout: 15))
        carPlay.tap()
        let preview = app.descendants(matching: .any)["carPlayPhonePreview"].firstMatch
        let window = app.windows.firstMatch.frame
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.48))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.76))
        for _ in 0..<8 {
            if preview.exists, preview.isHittable, preview.frame.midY < window.midY + 130 { break }
            bottom.press(forDuration: 0.08, thenDragTo: top, withVelocity: .slow, thenHoldForDuration: 0)
        }
        XCTAssertTrue(preview.isHittable)
        let before = preview.frame.midY
        let start = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.66))
        let end = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.38))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertEqual(preview.frame.midY, before, accuracy: 12)
        XCTAssertEqual(app.staticTexts["carPlayTouchCount"].label, "1")
        bottom.press(forDuration: 0.08, thenDragTo: top, withVelocity: .slow, thenHoldForDuration: 0)
        XCTAssertNotEqual(preview.frame.midY, before, accuracy: 30)
    }

    func testCarPlayLyricsShortcutOpensSingleMusicSettings() {
        let app = XCUIApplication()
        app.launch()
        let tab = dockButton(in: app, title: "CarPlay", fallback: "carPlayDock")
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        tab.tap()
        XCTAssertTrue(app.navigationBars["CarPlay"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["自动匹配同步歌词"].exists)
        let settings = app.buttons["openHomeMusicSettings"]
        for _ in 0..<5 { if settings.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(settings.isHittable)
        settings.tap()
        XCTAssertTrue(app.navigationBars["音乐投屏"].waitForExistence(timeout: 5))
        let timing = app.descendants(matching: .any)["carPlayLyricOffset"].firstMatch
        for _ in 0..<5 { if timing.exists { break }; app.swipeUp() }
        XCTAssertTrue(timing.exists)
    }

    private func dockButton(in app: XCUIApplication, title: String, fallback: String) -> XCUIElement {
        let system = app.tabBars.buttons[title].firstMatch
        return system.exists ? system : app.buttons[fallback]
    }
}
