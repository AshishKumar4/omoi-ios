import XCTest

/// A terminal of a real `omp remote serve` with a tmux server of its own, typed into from the phone
/// (`scripts/terminal-test.sh`). Lines `OMOI CUT` and `OMOI HEAL` in the log ask the runner to cut the connection and
/// to let it come back.
final class TerminalTests: XCTestCase {
	private let app = XCUIApplication()
	private static let patience: TimeInterval = 30
	private let run = String(UUID().uuidString.prefix(6)).lowercased()

	override func setUp() { continueAfterFailure = true }

	override func tearDown() {
		guard let result = testRun, !result.hasSucceeded else { return }
		attach(XCTAttachment(screenshot: app.screenshot()), "failed")
		attach(XCTAttachment(string: app.debugDescription), "tree")
	}

	private func attach(_ attachment: XCTAttachment, _ name: String) {
		attachment.name = name
		attachment.lifetime = .keepAlways
		add(attachment)
	}

	/// Dark and light, each looked at.
	private func shot(_ name: String) {
		for (style, appearance) in [("dark", XCUIDevice.Appearance.dark), ("light", .light)] {
			XCUIDevice.shared.appearance = appearance
			Thread.sleep(forTimeInterval: 0.8)
			attach(XCTAttachment(screenshot: app.screenshot()), "\(name)-\(style)")
		}
		XCUIDevice.shared.appearance = .dark
	}

	private var screen: XCUIElement { app.descendants(matching: .any)["screen"].firstMatch }

	/// Waits until the screen shows this text.
	@discardableResult private func shows(_ text: String, _ what: String, timeout: TimeInterval = patience) -> Bool {
		let found = expectation(for: NSPredicate(format: "value CONTAINS %@", text), evaluatedWith: screen)
		let done = XCTWaiter.wait(for: [found], timeout: timeout) == .completed
		XCTAssertTrue(done, "\(what): \(text)")
		return done
	}

	private func key(_ label: String) { app.buttons[label].firstMatch.tap() }

	@MainActor func testATerminalOnThePhone() throws {
		app.launchEnvironment["OMP_LINK"] = try XCTUnwrap(ProcessInfo.processInfo.environment["OMP_LINK"])
		app.launchEnvironment["OMP_RESET"] = "1"
		app.launch()

		// Home lists the PC's terminals, and a new one starts with one tap, ready to type.
		let new = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'New terminal in'")).firstMatch
		XCTAssertTrue(new.waitForExistence(timeout: 60), "paired, with terminals in the list")
		XCTAssertTrue(app.staticTexts["Terminals"].exists)
		shot("t1-home")
		let ready = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: new)
		XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: Self.patience), .completed, "the PC can start one")
		new.tap()
		XCTAssertTrue(screen.waitForExistence(timeout: Self.patience), "the terminal")
		// The screen has the keyboard: the software one shows unless the simulator has a hardware one.
		XCTAssertTrue(app.buttons["Hide the keyboard"].waitForExistence(timeout: 10), "the keyboard is up at once")
		shows("$", "a prompt")
		app.typeText("echo hello-\(run)\n")
		shows("\nhello-\(run)", "what it printed")
		shot("t2-typed")

		// The keys a phone lacks, from the row.
		app.typeText("sleep 30\n")
		key("Control")
		app.typeText("c")
		shows("^C", "Ctrl C stops it")
		app.typeText("ech")
		key("Tab")
		app.typeText(" tab-\(run)\n")
		shows("\ntab-\(run)", "Tab completes")
		key("Up")
		app.typeText(" up\n")
		shows("\ntab-\(run) up", "Up brings the command back")

		// A program on the whole screen.
		app.typeText("vi /tmp/omoi-\(run).txt\n")
		shows("omoi-\(run).txt\"", "vi")
		app.typeText("ifrom vi \(run)")
		key("Escape")
		app.typeText(":wq\n")
		app.typeText("cat /tmp/omoi-\(run).txt\n")
		shows("\nfrom vi \(run)", "what vi wrote")
		app.typeText("top\n")
		shows("PID", "top")
		shot("t3-top")
		app.typeText("q")

		// The keyboard down: the row stays, for a hardware keyboard too.
		key("Hide the keyboard")
		XCTAssertTrue(app.buttons["Show the keyboard"].waitForExistence(timeout: 5), "the keyboard went down")
		shot("t4-keyboard-down")
		key("Show the keyboard")

		// The app leaves and comes back: the last picture at once, then it goes on.
		XCUIDevice.shared.press(.home)
		Thread.sleep(forTimeInterval: 4)
		app.activate()
		XCTAssertTrue(screen.waitForExistence(timeout: 5), "back")
		shows("tab-\(run)", "the last picture", timeout: 2)
		app.typeText("echo back-\(run)\n")
		shows("\nback-\(run)", "typing goes on")

		// The connection breaks while typing: what is typed then is refused, where the user sees it.
		print("OMOI CUT")
		XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'not reached'")).firstMatch.waitForExistence(timeout: 60), "the loss shows")
		app.typeText("x")
		XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Not sent'")).firstMatch.waitForExistence(timeout: 5), "refused, visibly")
		shot("t5-away")
		print("OMOI HEAL")
		XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'not reached'")).firstMatch.waitForNonExistence(timeout: 90), "back again")
		app.typeText("echo again-\(run)\n")
		shows("\nagain-\(run)", "typing after the loss")

		// A window that was there already is looked at as it is: it keeps its size.
		app.buttons["Back"].tap()
		// The newest is the one started here; the other is the PC's own.
		let work = app.buttons.matching(identifier: "terminal").element(boundBy: 1)
		XCTAssertTrue(work.waitForExistence(timeout: Self.patience), "the window of the PC")
		work.tap()
		XCTAssertTrue(screen.waitForExistence(timeout: Self.patience))
		XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Fit to this iPhone'")).firstMatch.waitForExistence(timeout: Self.patience), "it offers to fit, and does not")
		app.typeText("echo looked-\(run)\n")
		shows("\nlooked-\(run)", "typing into it")
		shot("t6-wide")
		print("OMOI SIZE")
		app.buttons["Back"].tap()
	}
}
