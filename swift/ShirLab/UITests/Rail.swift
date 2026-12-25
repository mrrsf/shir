import XCTest
final class Rail: XCTestCase {
    func testBar() throws {
        let app = XCUIApplication(); app.launchArguments = ["-lab", "-railStay", "-railOwn"]; app.launch(); sleep(12)
        func say(_ s: String) { print("RAIL", s) }
        func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        shot("0-start")
        let b = app.tabBars.buttons; say("buttons \(b.allElementsBoundByIndex.map { "\($0.label) \($0.frame)" })")
        for (n, y) in [("search", 0.745), ("library", 0.82), ("settings", 0.92), ("home", 0.675), ("home-again", 0.675)] { at(0.9, y).tap(); sleep(2); XCTAssertEqual(app.state, .runningForeground, n); shot("1-" + n); say("tapped \(n): \(app.state.rawValue)") }
        at(0.4, 0.5).tap(); sleep(1); at(0.4, 0.6).press(forDuration: 0.05, thenDragTo: at(0.4, 0.3)); sleep(1); XCTAssertEqual(app.state, .runningForeground); shot("2-page")
        // Hold, slide down to Library and stay there; pictures are taken meanwhile by the workflow.
        at(0.9, 0.675).press(forDuration: 1.5, thenDragTo: at(0.9, 0.80), withVelocity: .slow, thenHoldForDuration: 4); sleep(1)
        XCTAssertEqual(app.state, .runningForeground); shot("3-after-slide"); say("done")
    }
}
