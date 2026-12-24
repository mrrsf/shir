import XCTest
final class Pages: XCTestCase {
    func testPages() throws {
        continueAfterFailure = true
        let app = XCUIApplication(); app.launchArguments = ["-lab", "-pages"]; app.launch()
        func say(_ s: String) { print("PAGES", s) }
        func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        func tap(_ n: String) -> Bool { let b = app.buttons[n].firstMatch; guard b.waitForExistence(timeout: 4), b.isHittable else { say("NO \(n)"); shot("missing-" + n); return false }; b.tap(); sleep(2); say("ok \(n)"); XCTAssertEqual(app.state, .runningForeground, n); return true }
        XCTAssertTrue(app.buttons["Mix"].firstMatch.waitForExistence(timeout: 70)); sleep(4); shot("01-playlist")
        _ = tap("Mix"); sleep(20); shot("02-mix")
        for (n, i) in [("Add", 3), ("Edit", 4), ("Actions", 5)] {
            if !tap(n) { continue }; sleep(2); shot("0\(i)-" + n)
            if n == "Edit" { _ = tap("Smart Reorder"); sleep(2); shot("04b-reordered"); let sv = app.buttons["Save"].firstMatch; for _ in 0..<40 where !sv.isEnabled { sleep(1) }; shot("04c-ordered"); if sv.isEnabled { sv.tap() } else { _ = tap("Cancel") }; sleep(2); shot("04d-saved") } else { at(0.45, 0.12).press(forDuration: 0.05, thenDragTo: at(0.45, 0.95)); sleep(1) }
            if !app.buttons["Mix"].firstMatch.isHittable { at(0.45, 0.03).tap(); sleep(1) }
        }
        let c = app.buttons["Actions"].firstMatch; if c.exists, c.isHittable { c.press(forDuration: 0.05, thenDragTo: app.buttons["Add"].firstMatch); sleep(1); shot("06-chips"); for n in ["Name & details", "History", "Select"] { if tap(n) { sleep(1); shot("07-" + n); if n != "Select" { at(0.45, 0.12).press(forDuration: 0.05, thenDragTo: at(0.45, 0.95)); sleep(1) } else { _ = tap("Select") } } } }
        at(0.4, 0.75).press(forDuration: 0.05, thenDragTo: at(0.4, 0.45)); sleep(1); shot("08-scrolled-a-bit")
        at(0.4, 0.8).press(forDuration: 0.05, thenDragTo: at(0.4, 0.2)); sleep(1); shot("09-scrolled")
        let auto = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Auto'")).allElementsBoundByIndex.last { $0.isHittable }
        if let auto { auto.tap(); sleep(2); shot("10-join"); if tap("Listen to this change") { sleep(12); shot("11-listening") }; at(0.45, 0.3).press(forDuration: 0.05, thenDragTo: at(0.45, 0.98)); sleep(1) } else { say("NO auto") }
        shot("12-after"); sleep(30); say("done")
    }
    func testMore() throws {
        continueAfterFailure = true
        let app = XCUIApplication(); app.launchArguments = ["-lab", "-pages", "-more"]; app.launch()
        func say(_ s: String) { print("PAGES", s) }
        func shot(_ n: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a) }
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        let edit = app.buttons["Edit library"].firstMatch
        XCTAssertTrue(app.staticTexts["Lab mix"].firstMatch.waitForExistence(timeout: 90)); sleep(3); shot("20-library"); say("edit \(edit.exists) \(edit.exists ? "\(edit.isHittable) \(edit.frame)" : "")")
        at(0.595, 0.045).tap(); sleep(3); shot("21-edit")
        at(0.4, 0.40).tap(); sleep(1); shot("22-picked"); app.buttons["Remove 1"].firstMatch.tap(); sleep(2); shot("23-ask")
        app.buttons["Remove"].firstMatch.tap(); sleep(2); shot("24-removed"); app.buttons["Done"].firstMatch.tap(); sleep(2); shot("25-library"); say("edited")
        XCTAssertFalse(app.staticTexts["Lab mix"].exists)
        sleep(28); shot("26-radio"); app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.675)).tap(); sleep(4)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.75)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4))); sleep(3); shot("27-home"); let j = app.buttons["Start a Jam"].firstMatch; _ = j.waitForExistence(timeout: 60); sleep(2); shot("28-jam"); say("done more")
    }
}
