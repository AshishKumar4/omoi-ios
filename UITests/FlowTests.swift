import XCTest

/// The whole app against a real `omp remote` and a real session with a scripted model (`scripts/live-test.sh app`).
final class FlowTests: XCTestCase {
	private let app = XCUIApplication()

	override func setUp() { continueAfterFailure = true }

	override func tearDown() {
		guard let run = testRun, !run.hasSucceeded else { return }
		let picture = XCTAttachment(screenshot: app.screenshot())
		picture.name = "failed"
		picture.lifetime = .keepAlways
		add(picture)
		let tree = XCTAttachment(string: app.debugDescription)
		tree.name = "tree"
		tree.lifetime = .keepAlways
		add(tree)
	}

	private func shot(_ name: String) {
		for (style, appearance) in [("dark", XCUIDevice.Appearance.dark), ("light", .light)] {
			XCUIDevice.shared.appearance = appearance
			Thread.sleep(forTimeInterval: 0.7)
			let picture = XCTAttachment(screenshot: app.screenshot())
			picture.name = "\(name)-\(style)"
			picture.lifetime = .keepAlways
			add(picture)
		}
		XCUIDevice.shared.appearance = .dark
	}

	private func text(containing part: String) -> XCUIElement {
		app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", part)).firstMatch
	}

	private func button(_ part: String) -> XCUIElement {
		app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", part)).firstMatch
	}

	/// The one session of the test, whatever it is called by now.
	private var session: XCUIElement { app.buttons["session"].firstMatch }

	private func say(_ message: String) {
		let field = app.descendants(matching: .any)["composer"].firstMatch
		XCTAssertTrue(field.waitForExistence(timeout: 10), "composer")
		field.tap()
		field.typeText(message)
		app.buttons["Send"].tap()
	}

	@MainActor func testEverything() throws {
		app.launchEnvironment["OMP_LINK"] = try XCTUnwrap(ProcessInfo.processInfo.environment["OMP_LINK"])
		app.launchEnvironment["OMP_RESET"] = "1"
		app.launch()

		XCTAssertTrue(session.waitForExistence(timeout: 45), "paired, with a session in the list")
		shot("1-home")
		session.tap()

		say("demo")
		XCTAssertTrue(text(containing: "Thinking").waitForExistence(timeout: 30), "it thinks where one can see it")
		shot("2-thinking")
		XCTAssertTrue(text(containing: "one shared pool").waitForExistence(timeout: 60), "the reply")
		shot("2-chat")
		XCTAssertTrue(text(containing: "Finding the slow part").waitForExistence(timeout: 5), "its thoughts stay")
		let step = button("Look at the folder")
		let work = app.buttons["work"].firstMatch
		// One step alone has a line of its own.
		let isGrouped = !step.exists
		if isGrouped { work.tap() }
		XCTAssertTrue(step.waitForExistence(timeout: 5), "a step says what it is for")
		shot("2-work")
		step.tap()
		let all = button("Full screen")
		XCTAssertTrue(all.waitForExistence(timeout: 5), "a step opens in place")
		shot("2-step")
		all.tap()
		XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5), "the whole output")
		XCTAssertFalse(text(containing: "couldn’t be read").exists)
		app.buttons["Close"].tap()
		XCTAssertTrue(app.buttons["Close"].waitForNonExistence(timeout: 5))
		if isGrouped {
			work.tap()
			XCTAssertTrue(step.waitForNonExistence(timeout: 5), "the work folds away")
		}

		let field = app.descendants(matching: .any)["composer"].firstMatch
		field.tap()
		field.typeText("/comp")
		XCTAssertTrue(button("/compact").waitForExistence(timeout: 5), "a command to complete")
		field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))

		say("ask me")
		XCTAssertTrue(text(containing: "Tea or coffee?").waitForExistence(timeout: 30), "the question")
		let coffee = button("Coffee")
		XCTAssertTrue(coffee.waitForExistence(timeout: 5))
		XCTAssertFalse(app.buttons["Send answer"].isEnabled, "nothing is chosen yet")
		coffee.tap()
		shot("3-question")
		app.buttons["Send answer"].tap()
		XCTAssertTrue(app.buttons["Send answer"].waitForNonExistence(timeout: 5), "the sheet closed")
		XCTAssertTrue(text(containing: "Tool said").waitForExistence(timeout: 30), "the session goes on")

		say("agents")
		let island = app.buttons["island"]
		XCTAssertTrue(island.waitForExistence(timeout: 20), "the island counts the agents")
		Thread.sleep(forTimeInterval: 3)
		shot("4-island")
		island.tap()
		XCTAssertTrue(app.staticTexts["Agents"].waitForExistence(timeout: 5), "the agents")
		let agent = button("scout")
		XCTAssertTrue(agent.waitForExistence(timeout: 8), "an agent in the list")
		shot("5-agents")
		// The conversation under the sheet names the same agent.
		app.buttons.containing(NSPredicate(format: "label CONTAINS 'scout'")).allElementsBoundByIndex.last?.tap()
		let back = app.buttons["Back"]
		XCTAssertTrue(back.waitForExistence(timeout: 5), "what the agent did")
		Thread.sleep(forTimeInterval: 2)
		shot("5-agent")
		back.tap()
		XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
		app.buttons["Close"].tap()
		XCTAssertTrue(app.buttons["Close"].waitForNonExistence(timeout: 5), "the agents close")

		// Home shows how it ended, and has the rest.
		app.buttons["All sessions"].tap()
		XCTAssertTrue(app.buttons["Start something new"].waitForExistence(timeout: 8), "back home")
		shot("6-home")
		// Leaving a conversation and coming back at once is no end of it.
		for _ in 0..<4 {
			session.tap()
			XCTAssertTrue(app.buttons["All sessions"].waitForExistence(timeout: 5))
			Thread.sleep(forTimeInterval: 0.7)
			XCTAssertFalse(text(containing: "Not running on your PC").exists, "it did not end")
			app.buttons["All sessions"].tap()
			XCTAssertTrue(app.buttons["All sessions"].waitForNonExistence(timeout: 5))
		}
		app.buttons["Start something new"].tap()
		XCTAssertTrue(app.descendants(matching: .any)["task"].firstMatch.waitForExistence(timeout: 5), "a new session starts with what it should do")
		Thread.sleep(forTimeInterval: 2)
		shot("6-new")
		app.buttons["Close"].tap()
		app.tabBars.buttons["Usage"].tap()
		Thread.sleep(forTimeInterval: 8)
		shot("7-usage")
		app.buttons["Statistics"].tap()
		Thread.sleep(forTimeInterval: 14)
		XCTAssertFalse(text(containing: "Could not load").exists, "statistics")
		shot("8-statistics")
		app.tabBars.buttons["Settings"].tap()
		let approval = button("Tool Approval")
		XCTAssertTrue(approval.waitForExistence(timeout: 10), "the settings of the PC")
		shot("8-settings")
		approval.tap()
		XCTAssertTrue(text(containing: "Always ask").waitForExistence(timeout: 5), "each choice says what it does")
		shot("8-choice")
		button("Always ask").tap()
		app.navigationBars.buttons.firstMatch.tap()
		let search = app.searchFields.firstMatch
		search.tap()
		search.typeText("approval")
		XCTAssertTrue(text(containing: "Always ask").waitForExistence(timeout: 8), "the change is saved")
		shot("8-search")

		// Opens again without pairing, and comes back from another app where it was.
		app.terminate()
		app.launchEnvironment = [:]
		app.launch()
		XCTAssertTrue(session.waitForExistence(timeout: 10), "the list after a restart")
		XCUIDevice.shared.press(.home)
		Thread.sleep(forTimeInterval: 2)
		app.activate()
		Thread.sleep(forTimeInterval: 1)
		session.tap()
		say("still there")
		XCTAssertTrue(text(containing: "You said").waitForExistence(timeout: 20), "the session answers again")
	}
}
