import AppKit
import OmpKit
import QuartzCore
import SwiftUI

/// How a long conversation scrolls, measured in the real window offscreen: `OmoiShots <folder> measure`. Each step of a
/// wheel is timed on the main thread, from the scroll to what Core Animation is handed.
@MainActor enum Measure {
	static func all() {
		opening()
		switching()
		scrolling()
		scrollingBothWays()
		scrollingSampled()
		rowsByKind()
		growing()
		growing(after: Demo.hours, as: "grow after hours")
		growing(isSampled: true)
		writing()
		writing(isSampled: true)
		sending()
		beginning()
		beginning(isSampled: true)
		resting()
	}

	/// Back and forth between two conversations of an agent's long work, as with a click in the sidebar: from the click to
	/// the frame that shows the other one, handed to Core Animation. The first visit of each is told apart.
	private static func switching() {
		let remote = Remote(name: "studio", copy: "measure-\(UUID().uuidString)", connection: Connection(watching: []) { Scripted.link(conversations: true) })
		let status = #"{"title":"Fix the retry bug","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"}}"#
		for pid in [11, 12] {
			remote.demo(pid, conversation: "s\(pid)", entries: "[\(work(turns: 60, steps: 6, from: pid * 100).joined(separator: ","))]", status: status, reply: nil, tools: [:], hasMore: false)
		}
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let workspace = Workspace()
		func item(_ pid: Int) -> Item { .session(computer: computer.id, conversation: nil, pid: pid) }
		let host = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.contentView = host
		defer { window.close() }
		RunLoop.main.run(until: .now + 1)
		func turn(to pid: Int, looks: TimeInterval = 0.8) -> Double {
			let start = CACurrentMediaTime()
			workspace.open(item(pid))
			while CACurrentMediaTime() - start < 5 {
				RunLoop.main.run(mode: .default, before: .now)
				window.displayIfNeeded()
				CATransaction.flush()
				if let list = host.descendants(TranscriptView.self).filter { !$0.isHiddenOrHasHiddenAncestor }.first(where: { $0.shows === remote.session(pid) }), (list.documentView?.frame.height ?? 0) > 900 { break }
			}
			let took = (CACurrentMediaTime() - start) * 1000
			// The reader looks at it for a while; rows out of sight are measured meanwhile.
			RunLoop.main.run(until: .now + looks)
			return took
		}
		let first = [11, 12].map { turn(to: $0) }
		report("switch, first visit", first, over: "2 conversations")
		report("switch, back again", (0..<12).map { turn(to: $0 % 2 == 0 ? 11 : 12) }, over: "12 clicks")
		// Where that time goes, apart from the numbers.
		if let sample = sampling("switch", seconds: 8) {
			var click = 0
			while sample.isRunning {
				_ = turn(to: click % 2 == 0 ? 11 : 12, looks: 0.05)
				click += 1
			}
		}
	}

	/// What the app takes of one core at rest, against a limit: with the owner's desk at work (three sessions working in
	/// the sidebar, a conversation whose agent has seven agents of its own running), and with one conversation and nothing
	/// working. Animations run only in a window that is on a screen and key, so this is measured on GitHub's runner, never
	/// on anyone's own Mac.
	private static func resting() {
		guard onRunner else { return print("measure rest: only on GitHub's runner, whose screen is there for it") }
		// A window is put on the screen and made key once the app has launched as an app.
		NSApp.finishLaunching()
		for (working, limit) in [(true, 10.0), (false, 3.0)] {
			let window: NSWindow
			let remote: Remote
			if working {
				(window, remote) = atWork()
			} else {
				(window, remote, _) = conversation(pairs: 20)
			}
			window.setFrame(CGRect(x: 0, y: 0, width: 1000, height: 700), display: true)
			NSApp.activate()
			window.makeKeyAndOrderFront(nil)
			// What opening it starts (rows measured beyond sight, the first cells) ends before rest is measured.
			handEvents(for: 6)
			let (cpu, start) = (cpuSeconds(), CACurrentMediaTime())
			handEvents(for: 10)
			let share = (cpuSeconds() - cpu) / (CACurrentMediaTime() - start) * 100
			let failed = !window.occlusionState.contains(.visible) ? "FAILED: the window is not on the screen, so nothing moves in it; " : share > limit ? String(format: "FAILED: over the limit of %.0f %%; ", limit) : ""
			print(String(format: "measure rest: %@%.1f %% of one core over 10 s, %@", failed, share, working ? "3 sessions and 7 agents working" : "nothing working"))
			// Where that time goes, apart from the numbers: sampling slows what it samples.
			sample(working ? "rest-working" : "rest-ready", seconds: 4)
			window.close()
			withExtendedLifetime(remote) {}
		}
	}

	/// The desk of the pictures at work, its conversation open, with seven agents running in it.
	private static func atWork() -> (NSWindow, Remote) {
		let remote = Demo.remote("long")
		let now = Date.now.timeIntervalSince1970 * 1000
		let agents = (1...7).map { #"{"id":"Agent\#($0)","name":"expert","status":"running","task":"Look into part \#($0) of the suite","doing":"Read the tests","tool":"read","startedAt":\#(now - Double($0) * 60_000)}"# }
		remote.demo(2, status: #"{"title":"Speed up image pipeline","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"},"working":true,"agents":[\#(agents.joined(separator: ","))]}"#)
		let computer = Computer(.here, remote: remote)
		let workspace = Workspace()
		workspace.open(.session(computer: computer.id, conversation: remote.sessions.first { $0.pid == 2 }?.sessionId, pid: 2))
		let window = Looked(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.contentView = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
		return (window, remote)
	}

	/// The window the owner looks at: things move only in a key window, and a tool on the runner cannot be made the
	/// active app (macOS takes activation only as a wish), so its window says it is key.
	private final class Looked: NSWindow {
		override var isKeyWindow: Bool { true }
	}

	/// The app's own events, as its run loop would hand them: the window server tells through them that a window is on the
	/// screen, in front and key. The tool never runs NSApp.run, so it hands them itself while it waits.
	private static func handEvents(for seconds: Double) {
		let end = Date.now.addingTimeInterval(seconds)
		while Date.now < end {
			if let event = NSApp.nextEvent(matching: .any, until: min(end, Date.now.addingTimeInterval(0.05)), inMode: .default, dequeue: true) {
				NSApp.sendEvent(event)
			}
		}
	}

	/// What each kind of row costs, ten of each at the column's width: made anew and measured, as the list's sizer does,
	/// and shown in a hosting view that showed another row of its kind before, as the list's reused cells do.
	private static func rowsByKind() {
		let width: CGFloat = 820
		let code = (1...200).map { "    let value\($0) = compute(\($0)) // step \($0) of the retries" }.joined(separator: "\n")
		let table = "| Step | What | Where | Time |\n|---|---|---|---|\n" + (1...12).map { "| \($0) | Read the retries of order \($0) | `billing/retry\($0).ts` | \($0) min |" }.joined(separator: "\n")
		let kinds: [(String, (Int) -> Row)] = [
			("prompt", { .prompt(id: "p\($0)", prompt: Turn.Prompt(text: "Step \($0): what is left of the plan, and where? Keep the old behaviour for the leak test.", images: 0)) }),
			("paragraphs", { .text(id: "t\($0)", text: String(repeating: "The leak test counts live workers, so it keeps a pool of its own \($0). ", count: 8) + "\n\n" + String(repeating: "Then every test passes. ", count: 20)) }),
			("table", { .text(id: "b\($0)", text: "Here is the plan \($0).\n\n" + table) }),
			("code of 200 lines", { .text(id: "c\($0)", text: "The change \($0):\n\n```swift\n" + code + "\n```") }),
			("thoughts", { .thoughts(id: "h\($0)", texts: ["**Looking at the history** \($0)\nThe pool moved into beforeAll in March, when the leak test was added."], isNewest: false) }),
		]
		let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 2000), styleMask: [.borderless], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		let cell = NSHostingView(rootView: AnyView(EmptyView()))
		(cell.sizingOptions, cell.safeAreaRegions) = ([], [])
		window.contentView = cell
		defer { window.close() }
		for (name, row) in kinds {
			var (made, shown) = ([Double](), [Double]())
			for index in 0..<10 {
				let view = AnyView(RowView(row: row(index), context: RowContext()).frame(maxWidth: Transcript.column, alignment: .leading).padding(.horizontal, Transcript.side(for: width)).frame(maxWidth: .infinity))
				var start = CACurrentMediaTime()
				let sizer = NSHostingController(rootView: view)
				(sizer.sizingOptions, sizer.safeAreaRegions) = ([], [])
				let height = sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
				made.append((CACurrentMediaTime() - start) * 1000)
				start = CACurrentMediaTime()
				cell.rootView = view
				cell.frame = CGRect(x: 0, y: 0, width: width, height: height)
				cell.layoutSubtreeIfNeeded()
				cell.display()
				CATransaction.flush()
				shown.append((CACurrentMediaTime() - start) * 1000)
			}
			report("row \(name), made and measured", made, over: "10 rows")
			report("row \(name), shown in a used cell", shown, over: "10 rows")
			// Where a heavy kind's time goes: its rows made and shown again and again while the system samples.
			guard name.hasPrefix("table") || name.hasPrefix("code"), let sample = sampling("row-\(name.prefix(4))", seconds: 3) else { continue }
			var index = 10
			while sample.isRunning {
				let view = AnyView(RowView(row: row(index), context: RowContext()).frame(maxWidth: Transcript.column, alignment: .leading).padding(.horizontal, Transcript.side(for: width)).frame(maxWidth: .infinity))
				let sizer = NSHostingController(rootView: view)
				(sizer.sizingOptions, sizer.safeAreaRegions) = ([], [])
				let height = sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
				cell.rootView = view
				cell.frame = CGRect(x: 0, y: 0, width: width, height: height)
				cell.layoutSubtreeIfNeeded()
				cell.display()
				CATransaction.flush()
				index += 1
			}
		}
	}

	/// The system's sample of this process for a few seconds, while the run loop goes on: a call tree for each thread,
	/// into the measure's folder.
	private static func sample(_ name: String, seconds: Int) {
		guard let sample = sampling(name, seconds: seconds) else { return }
		while sample.isRunning { RunLoop.main.run(until: .now + 0.1) }
	}

	private static func sampling(_ name: String, seconds: Int) -> Process? {
		guard let folder = Run.folder else { return nil }
		let sample = Process()
		sample.executableURL = URL(filePath: "/usr/bin/sample")
		sample.arguments = [String(getpid()), String(seconds), "-mayDie", "-file", folder.appending(path: "\(name)-sample.txt").path]
		do { try sample.run() } catch {
			print("measure sample: \(error)")
			return nil
		}
		// It takes a moment to begin: what is of interest starts after that.
		RunLoop.main.run(until: .now + 1.2)
		return sample
	}

	/// Where a wheel step's time goes: another conversation, scrolled the same way while the system samples the process;
	/// apart from the numbers, which sampling would slow.
	private static func scrollingSampled() {
		guard let sample = sampling("scroll", seconds: 8) else { return }
		// One conversation after the other, each read up for the first time, for as long as the system samples.
		while sample.isRunning {
			let (window, _, scroll) = conversation(pairs: 80)
			defer { window.close() }
			guard let scroll else { return }
			scroll.scrollPageUp(nil)
			var top = scroll.contentView.bounds.minY
			while top > 0, sample.isRunning {
				top = max(0, top - 120)
				_ = frame(window) {
					scroll.contentView.scroll(to: CGPoint(x: 0, y: top))
					scroll.reflectScrolledClipView(scroll.contentView)
				}
			}
		}
	}

	private static func cpuSeconds() -> Double {
		var usage = rusage()
		getrusage(RUSAGE_SELF, &usage)
		return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
	}

	/// From opening the long conversation to its rows laid out and drawn, three times: what the reader waits for.
	private static func opening() {
		var times: [Double] = []
		for _ in 0..<3 {
			let start = CACurrentMediaTime()
			let (window, _, _) = conversation(pairs: 80, settles: false)
			while CACurrentMediaTime() - start < 20 {
				window.displayIfNeeded()
				CATransaction.flush()
				RunLoop.main.run(mode: .default, before: .now)
				// The conversation's scroll view, once it is there: others come first.
				let scroll = window.contentView?.descendants(NSScrollView.self).max { $0.frame.width < $1.frame.width }
				if (scroll?.documentView?.frame.height ?? 0) > 2000 { break }
			}
			// The rows that came in this pass are drawn too.
			window.displayIfNeeded()
			CATransaction.flush()
			times.append((CACurrentMediaTime() - start) * 1000)
			window.close()
		}
		report("open", times, over: "3 openings of 160 messages")
	}

	/// From the end to the top, 120 points at a time, as a wheel turns.
	private static func scrolling() {
		let (window, _, scroll) = conversation(pairs: 80)
		defer { window.close() }
		guard let scroll, let paper = scroll.documentView else { return print("measure scroll: no conversation shows") }
		// Away from the end as a reader goes: only the reader's own scroll stops following it, and a list that follows
		// would go back there between the steps.
		scroll.scrollPageUp(nil)
		var steps: [Double] = []
		var top = scroll.contentView.bounds.minY
		while top > 0 {
			top = max(0, top - 120)
			let start = CACurrentMediaTime()
			scroll.contentView.scroll(to: CGPoint(x: 0, y: top))
			scroll.reflectScrolledClipView(scroll.contentView)
			window.displayIfNeeded()
			CATransaction.flush()
			RunLoop.main.run(mode: .default, before: .now)
			steps.append((CACurrentMediaTime() - start) * 1000)
			// The rest of a frame at 60 a second.
			RunLoop.main.run(until: .now + 0.012)
		}
		report("scroll", steps, over: "\(Int(paper.frame.height)) points")
	}

	/// A reply that grows at the end of the long conversation a word at a time, as one streams in: how long each word
	/// takes, from the change to what Core Animation is handed.
	private static func growing(after before: [(BlockKind, String)] = [], as name: String = "grow", isSampled: Bool = false) {
		let (window, remote, _) = conversation(pairs: 80)
		defer { window.close() }
		let session = remote.session(11)
		let sample = isSampled ? sampling("grow", seconds: 4) : nil
		var said = ""
		var steps: [Double] = []
		for word in 0..<120 {
			said += word % 12 == 11 ? "word\(word).\n\n" : "word\(word) "
			let start = CACurrentMediaTime()
			remote.demo(11, reply: before + [(.text, said)])
			// Until the session has the word, wherever it reads it.
			while session.reply?.blocks.last?.text != said, CACurrentMediaTime() - start < 1 { RunLoop.main.run(mode: .default, before: .now) }
			RunLoop.main.run(mode: .default, before: .now)
			window.displayIfNeeded()
			CATransaction.flush()
			steps.append((CACurrentMediaTime() - start) * 1000)
			RunLoop.main.run(until: .now + 0.012)
		}
		if let sample {
			while sample.isRunning { RunLoop.main.run(until: .now + 0.1) }
		} else {
			report(name, steps, over: "120 words of a reply")
		}
	}

	/// An agent at work, its turn growing: each entry it writes (a thought with its call, then the call's result) comes at
	/// the end of a turn of 200, as the computer sends it, timed from there to what Core Animation is handed. A new entry
	/// costs most where its turn is long. Told apart: one that is a row of its own, and one that changes a row there.
	private static func writing(isSampled: Bool = false) {
		let lines = Stretch.messages(260)
		let ask = #"{"type":"message","id":"ask","timestamp":"2026-12-29T10:00:00Z","message":{"role":"user","content":[{"type":"text","text":"Find why the retries double, and fix it."}]}}"#
		let status = #"{"title":"Fix the retry bug","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"},"working":true}"#
		let (window, remote, _) = conversation(entries: "[\(([ask] + lines[..<200]).joined(separator: ","))]", status: status)
		defer { window.close() }
		let session = remote.session(11)
		guard let table = window.contentView?.descendants(TranscriptView.self).filter({ !$0.isHiddenOrHasHiddenAncestor }).first?.documentView as? NSTableView else { return print("measure written: FAILED: no conversation shows") }
		let sample = isSampled ? sampling("written", seconds: 4) : nil
		var (added, changed, missed): ([Double], [Double], Int) = ([], [], 0)
		for entry in lines[200...] {
			let (start, version, rows) = (CACurrentMediaTime(), session.version, table.numberOfRows)
			remote.demo(11, written: "[\(entry)]")
			// Until the session took it in, wherever it reads it.
			while session.version == version, CACurrentMediaTime() - start < 1 { RunLoop.main.run(mode: .default, before: .now) }
			if session.version == version { missed += 1 }
			window.displayIfNeeded()
			CATransaction.flush()
			let took = (CACurrentMediaTime() - start) * 1000
			if table.numberOfRows == rows { changed.append(took) } else { added.append(took) }
			RunLoop.main.run(until: .now + 0.012)
		}
		if let sample {
			while sample.isRunning { RunLoop.main.run(until: .now + 0.1) }
			return
		}
		report("written", added + changed, over: "60 entries at the end of a turn of 200\(missed > 0 ? ", FAILED: \(missed) never showed" : "")")
		report("written, a row more", added, over: "\(added.count) of them")
		report("written, a row changed", changed, over: "\(changed.count) of them")
	}

	/// Up and down apart, over a stretch of turns that fold, each with its steps, a table and code. Up, rows above get
	/// their height as they come into sight, and earlier pages come in at the top as the PC sends them; down, neither.
	private static func scrollingBothWays() {
		let hub = NumberedHub(changes: true, entries: work(turns: 80, steps: 4), isWorking: false, shown: 60)
		let (window, session, _) = hub.opened(width: 1440, height: 900)
		defer { window.close() }
		for _ in 0..<8 {
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.25)
		}
		guard let scroll = window.contentView?.descendants(TranscriptView.self).filter { !$0.isHiddenOrHasHiddenAncestor }.first, let paper = scroll.documentView else { return print("measure scroll up: FAILED: no conversation shows") }
		// Away from the end as a reader goes: only the reader's own scroll stops following it.
		scroll.scrollPageUp(nil)
		let start = CACurrentMediaTime()
		var up: [Double] = []
		// To the top, where no earlier page is left; pages that never come end it after a minute.
		while scroll.contentView.bounds.minY > 0 || session.hasMore, CACurrentMediaTime() - start < 60 {
			up.append(frame(window) {
				scroll.contentView.scroll(to: CGPoint(x: 0, y: max(0, scroll.contentView.bounds.minY - 120)))
				scroll.reflectScrolledClipView(scroll.contentView)
			})
		}
		report("scroll up, turns that fold, pages coming in", up, over: "\(Int(paper.frame.height)) points\(session.hasMore ? ", FAILED: earlier pages did not all come" : "")")
		var down: [Double] = []
		let end = { paper.frame.height + scroll.contentInsets.bottom - scroll.contentView.bounds.height }
		while scroll.contentView.bounds.minY < end() - 1, CACurrentMediaTime() - start < 120 {
			down.append(frame(window) {
				scroll.contentView.scroll(to: CGPoint(x: 0, y: min(end(), scroll.contentView.bounds.minY + 120)))
				scroll.reflectScrolledClipView(scroll.contentView)
			})
		}
		report("scroll down, turns that fold", down, over: "\(Int(paper.frame.height)) points")
	}

	/// One frame at 60 a second: the change, drawn and handed to Core Animation, then what the run loop does in the rest
	/// of the frame (a page coming in, rows measured beyond sight). Its work in ms: the change and every pass of the run
	/// loop that did something.
	private static func frame(_ window: NSWindow, _ change: () -> Void) -> Double {
		let start = CACurrentMediaTime()
		change()
		window.displayIfNeeded()
		CATransaction.flush()
		RunLoop.main.run(mode: .default, before: .now)
		var work = CACurrentMediaTime() - start
		while CACurrentMediaTime() - start < 1.0 / 60 {
			let pass = CACurrentMediaTime()
			RunLoop.main.run(mode: .default, before: .now)
			window.displayIfNeeded()
			CATransaction.flush()
			let took = CACurrentMediaTime() - pass
			if took > 0.0005 { work += took }
		}
		return work * 1000
	}

	/// The agent begins and ends its work, and nothing else changes: the longest frame of each, which is part of every
	/// send to a session at rest.
	private static func beginning(isSampled: Bool = false) {
		let hub = NumberedHub(changes: true, entries: work(turns: 10, steps: 0) + work(turns: 1, steps: 30, lines: 60, from: 11), isWorking: false)
		let (window, session, _) = hub.opened(width: 1440, height: 900)
		defer { window.close() }
		for _ in 0..<20 {
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.25)
		}
		let sample = isSampled ? sampling("begin", seconds: 10) : nil
		if isSampled { RunLoop.main.run(until: .now + 3) }
		let longest = (0..<40).map { turn in
			let isWorking = turn % 2 == 0
			hub.tell(isWorking: isWorking)
			var longest = 0.0
			let start = CACurrentMediaTime()
			while CACurrentMediaTime() - start < 0.2 {
				let frame = CACurrentMediaTime()
				RunLoop.main.run(mode: .default, before: .now)
				window.displayIfNeeded()
				CATransaction.flush()
				longest = max(longest, (CACurrentMediaTime() - frame) * 1000)
			}
			if session.status.working != isWorking { print("measure begin: FAILED: the session did not turn") }
			return longest
		}
		if let sample { while sample.isRunning { RunLoop.main.run(until: .now + 0.1) } }
		if !isSampled { report("work begins or ends", longest, over: "20 of each") }
	}

	/// A message sent at the end of a long turn of work, as the owner sends it: every frame from Return until the list is
	/// still again, when the message stands below the last answer, on its way, and when it is a row of the conversation.
	/// The turn before it folds then: one of 30 steps and one of 300 show whether that grows with the turn. Then once
	/// more while the system samples.
	private static func sending() {
		// The first one warms up what every later one finds ready, and one run of a shared machine says little: five, and
		// the one in the middle counts.
		sent(after: 30, isPrinted: false)
		for steps in [30, 300] {
			let runs = (0..<5).compactMap { _ in sent(after: steps, isPrinted: true) }.sorted { $0.longest < $1.longest }
			guard runs.count == 5 else { return }
			let (middle, inSight, isRow) = (runs[2].longest, runs.map(\.inSight).sorted()[2], runs.map(\.isRow).sorted()[2])
			// The middle counts for the times alone: a message that never showed, or never became a row, is one too many.
			let isMissing = runs.contains { $0.inSight == .infinity || $0.isRow == .infinity }
			let failed = isMissing || inSight > 50 || middle > 50
			print(String(format: "measure send after %d steps: %@message in sight after %.1f ms, a row after %.1f ms; longest frame %.1f ms (%.1f–%.1f), the middle of 5", steps, failed ? "FAILED: " : "", inSight, isRow, middle, runs[0].longest, runs[4].longest))
		}
		sent(after: 300, isPrinted: false, isSampled: true)
	}

	/// One message sent at the end of a turn of that many steps: when it was in sight and when it was a row, and the
	/// longest frame meanwhile, in ms.
	@discardableResult
	private static func sent(after steps: Int, isPrinted: Bool, isSampled: Bool = false) -> (inSight: Double, isRow: Double, longest: Double)? {
		let words = "Run the payment tests again"
		let hub = NumberedHub(changes: true, entries: work(turns: 10, steps: 0) + work(turns: 1, steps: steps, lines: 60, from: 11), isWorking: false)
		let (window, session, _) = hub.opened(width: 1440, height: 900)
		defer { window.close() }
		// Open a while, as the owner's is: its rows are measured.
		for _ in 0..<20 {
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.25)
		}
		guard let list = window.contentView?.descendants(TranscriptView.self).filter { !$0.isHiddenOrHasHiddenAncestor }.first, session.turns.count == 11 else {
			print("measure send: FAILED: the conversation did not open")
			return nil
		}
		let sample = isSampled ? sampling("send", seconds: 8) : nil
		// A busy Mac takes seconds to attach: sent before that, the profile shows an app at rest.
		if isSampled { RunLoop.main.run(until: .now + 3) }
		var frames: [(start: Double, took: Double)] = []
		var (inSight, isRow) = (Double.infinity, Double.infinity)
		var height: CGFloat { list.documentView?.frame.height ?? 0 }
		let was = height
		let start = CACurrentMediaTime()
		session.send(words)
		let sent = (CACurrentMediaTime() - start) * 1000
		while CACurrentMediaTime() - start < 3 {
			let frame = CACurrentMediaTime()
			RunLoop.main.run(mode: .default, before: .now)
			window.displayIfNeeded()
			CATransaction.flush()
			let now = CACurrentMediaTime()
			frames.append(((frame - start) * 1000, (now - frame) * 1000))
			// The list grew by it, and its end is in sight.
			let isLaidOut = height > was && height - list.contentView.bounds.maxY < 12
			if inSight == .infinity, isLaidOut, session.outbox.contains(where: { $0.text == words }) || session.turns.last?.prompt?.text == words { inSight = (now - start) * 1000 }
			if isRow == .infinity, let turn = session.turns.last, turn.prompt?.text == words, let top = list.offset(of: turn.id), top >= 0, top < list.contentView.bounds.height { isRow = (now - start) * 1000 }
		}
		if let sample { while sample.isRunning { RunLoop.main.run(until: .now + 0.1) } }
		if isPrinted {
			// Which of them is the longest: that of the message as it waits, or that of its row in the conversation.
			let when = frames.filter { $0.took > 16 }.map { String(format: "%.0f–%.0f", $0.start, $0.start + $0.took) }.joined(separator: ", ")
			print(String(format: "measure send after %d steps, one: the send itself %.1f ms, in sight at %.0f, a row at %.0f; frames over 16 ms at %@ ms", steps, sent, inSight, isRow, when))
		}
		return (inSight, isRow, frames.map(\.took).max() ?? 0)
	}

	/// Entries of a conversation, in JSON, oldest first: `turns` questions from `first` on, each answered after `steps`
	/// steps of work (a thought, a command and its result of `lines` lines) with a paragraph, a table and code. The
	/// earlier turns fold; the last stays open.
	private static func work(turns: Int, steps: Int, lines: Int = 12, from first: Int = 1) -> [String] {
		let dates = ISO8601DateFormatter()
		var clock = Date(timeIntervalSince1970: 1_798_000_000 + Double(first) * 3600)
		var entries: [[String: Any]] = []
		func add(_ id: String, _ message: [String: Any]) {
			clock += 7
			entries.append(["type": "message", "id": id, "timestamp": dates.string(from: clock), "message": message])
		}
		for turn in first..<(first + turns) {
			add("u\(turn)", ["role": "user", "content": [["type": "text", "text": "Step \(turn): what is left of the plan, and where?"]]])
			for step in 0..<steps {
				let call = "call\(turn).\(step)"
				let thought = "The suite for part \(step) of step \(turn) is next: it shows whether a retry still charges twice."
				add("c\(turn).\(step)", ["role": "assistant", "content": [["type": "thinking", "thinking": thought], ["type": "toolCall", "id": call, "name": "bash", "arguments": ["command": "bun test test/part\(step).test.ts"]] as [String: Any]]])
				let output = (1...lines).map { "test/part\(step).test.ts > case \($0) of the retries passed in \($0 * 3) ms" }.joined(separator: "\n")
				add("r\(turn).\(step)", ["role": "toolResult", "toolCallId": call, "toolName": "bash", "isError": false, "content": [["type": "text", "text": output]]])
			}
			add("a\(turn)", ["role": "assistant", "content": [["type": "text", "text": String(format: answer, turn)]]])
		}
		return entries.map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
	}

	private static func report(_ name: String, _ steps: [Double], over: String) {
		let sorted = steps.sorted()
		guard !sorted.isEmpty else { return print("measure \(name): nothing measured") }
		let mean = sorted.reduce(0, +) / Double(sorted.count)
		let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
		print(String(format: "measure %@: %d steps over %@; mean %.1f ms, p95 %.1f ms, worst %.1f ms, %d over 8 ms", name, sorted.count, over, mean, p95, sorted.last ?? 0, sorted.count { $0 > 8 }))
	}

	/// An answer with a paragraph, a table and code; `%d` is its step.
	private static let answer = """
		Here is the plan for step %d, as the tests asked for it.

		| Step | What | Where | Time |
		|---|---|---|---|
		| 1 | Read the retries | `billing/retry.ts` | 5 min |
		| 2 | Fix the double charge when the provider times out | `billing/charge.ts` | 20 min |
		| 3 | Test it with a provider that answers late | `billing/tests/charge.test.ts` | 10 min |

		```ts
		export async function charge(order: Order): Promise<Receipt> {
		  const key = idempotencyKey(order)
		  return await provider.charge(order.total, { key, timeout: 30_000 })
		}
		```

		Then **every test passes**, and the provider sees one charge for each order, also after a retry.
		"""

	/// A conversation of `pairs` questions and answers, each answer with a paragraph, a table and code, open in a window.
	private static func conversation(pairs: Int, settles: Bool = true) -> (NSWindow, Remote, NSScrollView?) {
		var entries: [[String: Any]] = []
		for number in 1...pairs {
			for (role, text) in [("user", "Step \(number): what is left of the plan, and where?"), ("assistant", String(format: Self.answer, number))] {
				entries.append(["type": "message", "id": "\(role)\(number)", "timestamp": "2026-12-29T10:00:00Z", "message": ["role": role, "content": [["type": "text", "text": text]]]])
			}
		}
		let json = String(decoding: (try? JSONSerialization.data(withJSONObject: entries)) ?? Data("[]".utf8), as: UTF8.self)
		return conversation(entries: json, status: #"{"title":"Fix the retry bug","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"}}"#, settles: settles)
	}

	/// The session of `entries` (JSON as the computer writes them) open in a window.
	private static func conversation(entries json: String, status: String, settles: Bool = true) -> (NSWindow, Remote, NSScrollView?) {
		let remote = Remote(name: "studio", copy: "measure-\(UUID().uuidString)", connection: Connection(watching: []) { Scripted.link() })
		remote.demo(11, entries: json, status: status, reply: nil, tools: [:])
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let workspace = Workspace()
		workspace.open(.session(computer: computer.id, conversation: nil, pid: 11))
		let host = NSHostingView(rootView: DeskWindow(desk: Desk(computers: [computer]), workspace: workspace).tint(.accent))
		let window = Looked(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
		window.contentView = host
		for _ in 0..<(settles ? 8 : 0) {
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.25)
		}
		return (window, remote, host.descendants(NSScrollView.self).max { $0.frame.width < $1.frame.width })
	}
}
