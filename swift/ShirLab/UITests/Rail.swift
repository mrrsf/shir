import XCTest
final class Rail: XCTestCase {
    func hold(_ extra: [String]) {
        let app = XCUIApplication(); app.launchArguments = ["-lab", "-railStay"] + extra; app.launch(); sleep(10)
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        at(0.9, 0.82).tap(); sleep(2)       // Library: names and covers behind the glass
        for (a, b) in [(0.82, 0.745), (0.745, 0.70), (0.675, 0.80)] {
            at(0.9, a).press(forDuration: 1, thenDragTo: at(0.9, b), withVelocity: .slow, thenHoldForDuration: 5); sleep(1)
            XCTAssertEqual(app.state, .runningForeground)
        }
        for y in [0.745, 0.82, 0.92, 0.675] { at(0.9, y).tap(); sleep(1); XCTAssertEqual(app.state, .runningForeground) }
        app.terminate(); sleep(2)
    }
    func test1Own() { hold(["-railOwn"]) }
    func test2System() { hold([]) }
}
