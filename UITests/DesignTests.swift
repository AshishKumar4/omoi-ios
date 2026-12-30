import XCTest

/// Taps on the design with made-up sessions: no PC needed.
final class DesignTests: XCTestCase {
	@MainActor func testEverythingOpensAndCloses() {
		let app = XCUIApplication()
		app.launchEnvironment["OMP_DEMO"] = "home"
		app.launch()
		let close = app.buttons["Close"]
		XCTAssertTrue(app.buttons["left"].waitForExistence(timeout: 6), "what is left")
		app.buttons["left"].tap()
		XCTAssertTrue(app.buttons["Statistics"].waitForExistence(timeout: 4), "leads to the usage")
		// Adding an account says what it risks, and only then leads to the provider's page, right where it was asked.
		let add = app.buttons["add-antigravity-cli"]
		for _ in 0..<3 where !add.isHittable { app.swipeUp(velocity: .slow) }
		add.tap()
		XCTAssertTrue(app.buttons["Accept and sign in"].waitForExistence(timeout: 4), "the risk")
		app.buttons["Accept and sign in"].tap()
		let code = app.textFields["code"]
		XCTAssertTrue(app.buttons["Open the sign-in page"].waitForExistence(timeout: 4), "the way to the page")
		XCTAssertFalse(app.buttons["Go on"].isEnabled, "no end without a code")
		code.tap()
		code.typeText("4/0AbCd")
		app.buttons["Go on"].tap()
		XCTAssertTrue(app.staticTexts["Added new@example.com"].waitForExistence(timeout: 4), "added")
		XCTAssertTrue(app.buttons["Open the sign-in page"].waitForNonExistence(timeout: 4), "and out of the way")
		for _ in 0..<3 { app.swipeDown() }
		app.buttons["Statistics"].tap()
		app.tabBars.buttons["Settings"].tap()
		XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 4), "the settings")
		for (page, inside) in [("Look", "Text size"), ("Conversations", "Answers")] {
			app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", page)).firstMatch.tap()
			XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", inside)).firstMatch.waitForExistence(timeout: 4), page)
			app.navigationBars.buttons.firstMatch.tap()
			XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 4), "back from \(page)")
		}
		app.tabBars.buttons["Sessions"].tap()
		app.buttons["Start something new"].tap()
		XCTAssertTrue(close.waitForExistence(timeout: 4), "a new session")
		close.tap()
		XCTAssertTrue(close.waitForNonExistence(timeout: 4))
		// What else a session can do is behind a swipe.
		let row = app.buttons.containing(NSPredicate(format: "label CONTAINS 'media'")).firstMatch
		row.swipeRight()
		XCTAssertTrue(app.buttons["Agents"].waitForExistence(timeout: 3), "a swipe to the right shows its agents")
		app.buttons["Agents"].tap()
		XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'PoolFinder'")).firstMatch.waitForExistence(timeout: 5), "they open")
		close.tap()
		XCTAssertTrue(close.waitForNonExistence(timeout: 4))
		// The conversation has the whole screen, and can be seen: what covers it is found only in a picture.
		XCTAssertFalse(app.tabBars.firstMatch.isHittable, "no tabs in a conversation")
		XCTAssertTrue(app.shows(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'leak test counts'")).firstMatch), "its text is drawn")
		app.buttons["All sessions"].tap()
		XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 4), "the tabs are back")
	}

	/// On Home and in a conversation, touched beside the hole in the screen.
	@MainActor func testTheIslandLeadsToTheAgents() {
		let app = XCUIApplication()
		app.launchEnvironment["OMP_DEMO"] = "home"
		app.launch()
		let island = app.buttons["island"]
		func opens(at x: Double, _ place: String) {
			XCTAssertTrue(island.waitForExistence(timeout: 6), place)
			XCTAssertEqual(island.label, "4 agents working", place)
			island.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
			XCTAssertTrue(app.staticTexts["Agents"].waitForExistence(timeout: 4), "\(place): the agents")
		}
		opens(at: 0.9, "home")
		// Another session's agents lead into that session.
		app.buttons.containing(NSPredicate(format: "label CONTAINS 'media' AND label CONTAINS 'working'")).allElementsBoundByIndex.last?.tap()
		XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'PoolFinder'")).firstMatch.waitForExistence(timeout: 5), "the agents of the session")
		app.buttons["Close"].tap()
		XCTAssertTrue(app.buttons["Close"].waitForNonExistence(timeout: 4))
		XCTAssertTrue(app.buttons["All sessions"].exists, "in its conversation")
		opens(at: 0.1, "a conversation")
	}

	@MainActor func testTheGesturesOfTheSystemWork() {
		let app = XCUIApplication()
		app.launchEnvironment["OMP_DEMO"] = "home"
		app.launch()
		func drag(_ from: (Double, Double), _ to: (Double, Double)) {
			app.coordinate(withNormalizedOffset: CGVector(dx: from.0, dy: from.1)).press(forDuration: 0.03, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: to.0, dy: to.1)), withVelocity: .fast, thenHoldForDuration: 0)
		}
		let back = app.buttons["All sessions"]
		let row = app.buttons.containing(NSPredicate(format: "label CONTAINS 'media'")).firstMatch
		func openChat() {
			XCTAssertTrue(row.waitForExistence(timeout: 6), "home")
			row.tap()
			XCTAssertTrue(back.waitForExistence(timeout: 4), "a conversation")
			Thread.sleep(forTimeInterval: 0.8)
		}
		openChat()
		drag((0.0, 0.45), (0.95, 0.45))
		XCTAssertTrue(back.waitForNonExistence(timeout: 3), "a swipe from the edge goes back")
		openChat()
		app.swipeRight()
		XCTAssertTrue(back.waitForNonExistence(timeout: 3), "a flick anywhere goes back")
		openChat()
		app.descendants(matching: .any)["composer"].firstMatch.tap()
		XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
		drag((0.5, 0.3), (0.5, 0.98))
		XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "a pull puts the keyboard away")
		// Made-up sessions are empty once they were left.
		app.launch()
		openChat()
		app.buttons["island"].tap()
		let agent = app.buttons.containing(NSPredicate(format: "label CONTAINS 'PoolFinder'")).firstMatch
		XCTAssertTrue(agent.waitForExistence(timeout: 4))
		agent.tap()
		XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 4), "an agent")
		Thread.sleep(forTimeInterval: 0.8)
		drag((0.0, 0.6), (0.95, 0.6))
		XCTAssertTrue(app.buttons["Back"].waitForNonExistence(timeout: 3), "a swipe goes back in a sheet")
		drag((0.5, 0.12), (0.5, 0.95))
		XCTAssertTrue(app.buttons["Close"].waitForNonExistence(timeout: 3), "a pull closes the sheet")
	}

	/// Held text opens as a page with that part selected; comments on it go out as one message.
	@MainActor func testTextIsSelectedCopiedAndCommentedOn() {
		let app = XCUIApplication()
		app.launchEnvironment["OMP_DEMO"] = "chat"
		app.launch()
		let said = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'keeps a pool of its own'")).firstMatch
		XCTAssertTrue(said.waitForExistence(timeout: 6), "a conversation")
		said.press(forDuration: 0.7)
		let page = app.textViews["reader"]
		XCTAssertTrue(page.waitForExistence(timeout: 4), "its page")
		XCTAssertTrue((page.value as? String ?? "").contains("keeps a pool of its own"), "with its text")
		XCTAssertTrue(app.buttons["Copy the selection"].waitForExistence(timeout: 3), "what was held is selected")
		add(XCTAttachment(screenshot: app.screenshot()).kept("reader-selected"))
		let comment = app.descendants(matching: .any)["comment"].firstMatch
		func write(_ text: String) {
			comment.tap()
			comment.typeText(text)
			add(XCTAttachment(screenshot: app.screenshot()).kept("reader-writing"))
			app.buttons["Add comment"].tap()
		}
		write("Count them twice")
		XCTAssertTrue(app.buttons["Send the comment"].waitForExistence(timeout: 3), "one comment")
		XCTAssertTrue(app.buttons["Copy all"].exists, "nothing is selected any more")
		// A comment without a selection is about all of it. Typed and not added, it counts as well.
		comment.tap()
		comment.typeText("Good otherwise")
		add(XCTAttachment(screenshot: app.screenshot()).kept("reader-notes"))
		// Notes stay when the page is closed.
		app.buttons["Close"].tap()
		XCTAssertTrue(page.waitForNonExistence(timeout: 4))
		said.press(forDuration: 0.7)
		XCTAssertTrue(app.buttons["Send 2 comments"].waitForExistence(timeout: 4), "both are kept")
		// The menu of the system comments, too, on what it selects.
		page.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1)).doubleTap()
		let entry = app.menuItems["Comment"].exists ? app.menuItems["Comment"] : app.buttons["Comment"]
		XCTAssertTrue(entry.waitForExistence(timeout: 4), "Comment in the menu")
		entry.tap()
		XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4), "it leads to the comment")
		app.buttons["Send 2 comments"].tap()
		XCTAssertTrue(page.waitForNonExistence(timeout: 4), "sent")
		XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Feedback on your reply'")).firstMatch.waitForExistence(timeout: 4), "in the conversation")
		add(XCTAttachment(screenshot: app.screenshot()).kept("reader-sent"))
	}

	/// Lists, code and tables open like plain text does, each with what was held selected.
	@MainActor func testEveryKindOfTextOpens() {
		let app = XCUIApplication()
		app.launchEnvironment["OMP_DEMO"] = "text"
		app.launch()
		func holds(_ words: String, selects part: String) {
			let text = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
			XCTAssertTrue(text.waitForExistence(timeout: 6), words)
			text.press(forDuration: 0.7)
			XCTAssertTrue(app.buttons["Copy the selection"].waitForExistence(timeout: 4), "\(words): selected")
			add(XCTAttachment(screenshot: app.screenshot()).kept("text-\(part)"))
			app.buttons["Close"].tap()
			XCTAssertTrue(app.textViews["reader"].waitForNonExistence(timeout: 4), words)
		}
		XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Shall I go on'")).firstMatch.waitForExistence(timeout: 6))
		add(XCTAttachment(screenshot: app.screenshot()).kept("text-chat"))
		holds("Shall I go on", selects: "end")
		holds("leak.test.ts", selects: "table")
		holds("createPool({ size", selects: "code")
		holds("reset it between", selects: "item")
		holds("holds its workers", selects: "quote")
	}

	@MainActor func testTheWorkOpensInPlace() {
		let app = XCUIApplication()
		app.launchEnvironment["OMP_DEMO"] = "long"
		app.launch()
		func opens(_ line: XCUIElement, to inside: XCUIElement, _ what: String) {
			XCTAssertTrue(line.waitForExistence(timeout: 6), what)
			let place = line.frame.midY
			line.tap()
			XCTAssertTrue(inside.waitForExistence(timeout: 3), "\(what) opens")
			Thread.sleep(forTimeInterval: 0.6)
			XCTAssertEqual(line.frame.midY, place, accuracy: 4, "\(what) stays under the finger")
		}
		let copy = app.buttons["Copy"].firstMatch
		let newest = app.buttons["work"].firstMatch
		opens(newest, to: app.buttons["item"].firstMatch, "the newest work, at the end")
		newest.tap()
		app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)))
		Thread.sleep(forTimeInterval: 1)
		let all = app.buttons.matching(identifier: "past")
		let past = all.element(boundBy: (0..<all.count).first { (300...600).contains(all.element(boundBy: $0).frame.midY) } ?? 0)
		let work = app.buttons.matching(NSPredicate(format: "identifier == 'work' AND label CONTAINS 'read 2 files'")).firstMatch
		opens(past, to: work, "an earlier turn")
		let step = app.buttons.matching(NSPredicate(format: "identifier == 'item' AND label CONTAINS 'bun test'")).firstMatch
		opens(work, to: step, "its work")
		opens(step, to: copy, "a step")
		step.tap()
		XCTAssertTrue(copy.waitForNonExistence(timeout: 3), "closes")
		app.buttons["To the latest"].tap()
		XCTAssertTrue(app.buttons["To the latest"].waitForNonExistence(timeout: 3), "back to the end")
	}

	/// Nothing on screen moves by itself while a reply is written and saved, wherever one reads.
	@MainActor func testReadingStaysInPlaceWhileAReplyGrows() {
		for inside in [false, true] {
			let app = XCUIApplication()
			app.launchEnvironment = ["OMP_DEMO": "long", "OMP_WRITES": inside ? "2" : "9"]
			app.launch()
			let read = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", inside ? "Line 6 " : "leak test counts")).firstMatch
			XCTAssertTrue(read.waitForExistence(timeout: 10))
			app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.66)))
			Thread.sleep(forTimeInterval: 0.6)
			/// The text is drawn anew with each word, so a look can miss it.
			func at() -> CGFloat? {
				for _ in 0..<8 { if read.exists, let found = try? read.snapshot() { return found.frame.minY } }
				return nil
			}
			let place = at() ?? 0
			for look in 0..<(inside ? 7 : 14) {
				// A look can fall between the two steps of one frame, the growth and the move; that is never drawn. Being elsewhere lasts.
				let isInPlace = (0..<2).contains { _ in abs((at() ?? -1) - place) <= 2 }
				XCTAssertTrue(isInPlace, "look \(look), inside \(inside): at \(at() ?? -1), not \(place)")
				Thread.sleep(forTimeInterval: 0.8)
			}
			app.buttons["To the latest"].tap()
			XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Line 40 '")).firstMatch.waitForExistence(timeout: 4), "the end of the reply")
		}
	}

	/// A session can end its work under the finger that opens it.
	@MainActor func testATapOpensARowThatChanges() {
		let app = XCUIApplication()
		app.launchEnvironment = ["OMP_DEMO": "home", "OMP_TURNS": "0.3"]
		app.launch()
		let back = app.buttons["All sessions"]
		let row = app.buttons["session"].firstMatch
		XCTAssertTrue(row.waitForExistence(timeout: 6))
		var lost: [Int] = []
		for round in 0..<30 {
			row.press(forDuration: 0.12)
			if !back.waitForExistence(timeout: 3) { lost.append(round); continue }
			back.tap()
			_ = back.waitForNonExistence(timeout: 4)
		}
		XCTAssertEqual(lost, [], "rounds in which nothing opened]")
	}
}

extension XCUIApplication {
	/// Something is drawn where `text` stands, not only one color.
	@MainActor fileprivate func shows(_ text: XCUIElement) -> Bool {
		guard text.exists, let picture = screenshot().image.cgImage else { return false }
		let scale = CGFloat(picture.width) / frame.width
		let place = text.frame.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
		guard let part = picture.cropping(to: place), let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
		context.draw(part, in: CGRect(x: 0, y: 0, width: 64, height: 32))
		guard let pixels = context.data?.bindMemory(to: UInt8.self, capacity: 64 * 32) else { return false }
		let light = UnsafeBufferPointer(start: pixels, count: 64 * 32)
		return Int(light.max() ?? 0) - Int(light.min() ?? 0) > 60
	}
}

extension XCTAttachment {
	fileprivate func kept(_ name: String) -> XCTAttachment {
		self.name = name
		lifetime = .keepAlways
		return self
	}
}
