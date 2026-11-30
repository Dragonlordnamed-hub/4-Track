import XCTest

/// Drives the app on an iPhone simulator the size of an iPhone 13: every control must be on screen,
/// big enough to tap and do what it says. Screenshots of every screen are saved for review.
final class FourTrackUITests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = true
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
        XCTAssertTrue(el("play").waitForExistence(timeout: 8), "the app didn't open")
    }

    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    func shot(_ name: String) {
        let png = app.screenshot().pngRepresentation
        let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    /// On screen, not covered, and at least `min` points each way.
    func tappable(_ id: String, minW: CGFloat = 28, minH: CGFloat = 28, file: StaticString = #filePath, line: UInt = #line) {
        let e = el(id)
        guard e.waitForExistence(timeout: 3) else { XCTFail("\(id): missing", file: file, line: line); return }
        let f = e.frame, screen = app.windows.firstMatch.frame
        XCTAssertTrue(screen.insetBy(dx: -1, dy: -1).contains(f), "\(id): off screen \(f)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(f.width, minW, "\(id): too narrow (\(f.width))", file: file, line: line)
        XCTAssertGreaterThanOrEqual(f.height, minH, "\(id): too short (\(f.height))", file: file, line: line)
        XCTAssertTrue(e.isHittable, "\(id): can't be tapped", file: file, line: line)
    }

    func status() -> String { el("status").label }

    func test1_MixerLayout() {
        for id in ["help", "songs", "menu", "click", "tempo", "loop", "input", "start", "back15", "play", "fwd15", "record"] { tappable(id) }
        tappable("scrub", minW: 100, minH: 20)
        for i in 0..<4 {
            for p in ["track", "pan", "arm", "mute", "solo"] { tappable("\(p)\(i)", minH: 32) }
            tappable("fader\(i)", minW: 28, minH: 120)
            tappable("meter\(i)", minW: 10, minH: 120)
        }
        let w = ["click", "tempo", "loop", "input"].map { el($0).frame.width }
        XCTAssertLessThan((w.max() ?? 0) - (w.min() ?? 0), 12, "tools row buttons are uneven: \(w)")
        shot("01-mixer")
    }

    func test2_EveryPanelOpensAndCloses() {
        for (id, name) in [("help", "02-help"), ("songs", "03-songs"), ("menu", "04-menu"), ("tempo", "05-tempo"),
                           ("input", "06-input"), ("track0", "07-track")] {
            el(id).tap()
            XCTAssertTrue(el("done").waitForExistence(timeout: 3), "\(id): panel didn't open")
            tappable("done")
            shot(name)
            el("done").tap()
            XCTAssertTrue(el("play").waitForExistence(timeout: 2))
            XCTAssertFalse(el("done").exists, "\(id): panel didn't close")
        }
    }

    func test3_ControlsDoWhatTheySay() {
        // arm toggles
        let armedAtStart = status().contains("armed")
        el("arm0").tap()
        XCTAssertNotEqual(status().contains("armed"), armedAtStart, "R didn't change the armed track: \(status())")
        if !status().contains("armed") { el("arm0").tap() }
        XCTAssertTrue(status().contains("Track 1 armed"), "track 1 should be armed: \(status())")

        // tempo + and the tools button follow it
        el("tempo").tap()
        app.buttons["+"].firstMatch.tap()
        el("done").tap()
        XCTAssertTrue(el("tempo").label.contains("121"), "tempo didn't go up: \(el("tempo").label)")

        // loop turns on, shows in the status line, turns off
        el("loop").tap()
        XCTAssertTrue(status().contains("loop"), "loop on not shown: \(status())")
        el("loop").tap()
        XCTAssertFalse(status().contains("loop"), "loop off not shown: \(status())")

        // play / stop
        el("play").tap()
        el("start").tap()
        el("back15").tap()
        el("fwd15").tap()

        // record a few seconds: a message must come back (take saved, silent, or no mic on this simulator)
        el("record").tap()
        sleep(4)
        el("record").tap()
        XCTAssertTrue(el("toast").waitForExistence(timeout: 4), "recording gave no message")
        shot("08-after-record")
    }

    func test4_EightTracks() {
        el("menu").tap()
        el("tracks8").tap()
        el("done").tap()
        tappable("bank0")
        tappable("bank1")
        el("bank1").tap()
        for i in 4..<8 { for p in ["track", "arm", "mute", "solo"] { tappable("\(p)\(i)") } }
        shot("09-tracks-5-8")
        el("arm6").tap()
        XCTAssertTrue(status().contains("Track 7 armed"), "track 7 should be armed: \(status())")
        el("bank0").tap()
        XCTAssertTrue(el("bank1").label.contains("●"), "bank 5–8 should show it holds the armed track")
        shot("10-tracks-1-4")
        el("menu").tap()
        el("tracks4").tap()
        el("done").tap()
        XCTAssertFalse(el("bank0").exists, "4 tracks should hide the banks")
    }

    func test5_Songs() {
        el("songs").tap()
        app.buttons["+ NEW SONG"].firstMatch.tap()
        XCTAssertTrue(el("songs").label.hasPrefix("Song "), "new song not open: \(el("songs").label)")
        el("songs").tap()
        shot("11-songs-list")
        el("done").tap()
    }

    func test6_SwitchMicsThenReopen() {
        for _ in 0..<2 {
            el("input").tap()
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Headset mic'")).firstMatch.tap()
            sleep(2)
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'iPhone mic'")).firstMatch.tap()
            sleep(2)
            el("done").tap()
        }
        // reopen: the app must start again with the saved mic choice
        app.terminate()
        app.launch()
        XCTAssertTrue(el("play").waitForExistence(timeout: 10), "the app didn't reopen after switching mics")
        el("input").tap()
        XCTAssertTrue(el("done").waitForExistence(timeout: 3), "input panel didn't open after reopening")
        el("testMic").tap()
        XCTAssertTrue(el("micResult").waitForExistence(timeout: 2), "mic test showed nothing")
        sleep(4)
        XCTAssertFalse(el("micResult").label.contains("Listening"), "mic test never finished")
        shot("12-input-after-reopen")
    }
}
