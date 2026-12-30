import AppKit
import OmpKit
import QuartzCore
import SwiftUI

/// How a long conversation scrolls, measured in the real window offscreen: `OmoiShots <folder> measure`. Each step of a
/// wheel is timed on the main thread, from the scroll to what Core Animation is handed.
@MainActor enum Measure {
	static func all() {
		opening()
		scrolling()
		scrollingSampled()
		rowsByKind()
		growing()
		resting()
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
			("prompt", { .prompt(id: "p\($0)", Turn.Prompt(text: "Step \($0): what is left of the plan, and where? Keep the old behaviour for the leak test.", images: 0)) }),
			("paragraphs", { .text(id: "t\($0)", String(repeating: "The leak test counts live workers, so it keeps a pool of its own \($0). ", count: 8) + "\n\n" + String(repeating: "Then every test passes. ", count: 20)) }),
			("table", { .text(id: "b\($0)", "Here is the plan \($0).\n\n" + table) }),
			("code of 200 lines", { .text(id: "c\($0)", "The change \($0):\n\n```swift\n" + code + "\n```") }),
			("thoughts", { .thoughts(id: "h\($0)", ["**Looking at the history** \($0)\nThe pool moved into beforeAll in March, when the leak test was added."], isNewest: false) }),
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
		return sample
	}

	/// Where a wheel step's time goes: another conversation, scrolled the same way while the system samples the process;
	/// apart from the numbers, which sampling would slow.
	private static func scrollingSampled() {
		let (window, _, scroll) = conversation(pairs: 80)
		defer { window.close() }
		guard let scroll else { return }
		scroll.scrollPageUp(nil)
		guard let sample = sampling("scroll", seconds: 6) else { return }
		var top = scroll.contentView.bounds.minY
		while top > 0, sample.isRunning {
			top = max(0, top - 120)
			scroll.contentView.scroll(to: CGPoint(x: 0, y: top))
			scroll.reflectScrolledClipView(scroll.contentView)
			window.displayIfNeeded()
			CATransaction.flush()
			RunLoop.main.run(mode: .default, before: .now)
			RunLoop.main.run(until: .now + 0.012)
		}
		while sample.isRunning { RunLoop.main.run(until: .now + 0.1) }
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
	private static func growing() {
		let (window, remote, _) = conversation(pairs: 80)
		defer { window.close() }
		var said = ""
		var steps: [Double] = []
		for word in 0..<120 {
			said += word % 12 == 11 ? "word\(word).\n\n" : "word\(word) "
			let start = CACurrentMediaTime()
			remote.demo(11, reply: Session.Reply(demo: [(.text, said)]))
			RunLoop.main.run(mode: .default, before: .now)
			window.displayIfNeeded()
			CATransaction.flush()
			steps.append((CACurrentMediaTime() - start) * 1000)
			RunLoop.main.run(until: .now + 0.012)
		}
		report("grow", steps, over: "120 words of a reply")
	}

	private static func report(_ name: String, _ steps: [Double], over: String) {
		let sorted = steps.sorted()
		guard !sorted.isEmpty else { return print("measure \(name): nothing measured") }
		let mean = sorted.reduce(0, +) / Double(sorted.count)
		let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
		print(String(format: "measure %@: %d steps over %@; mean %.1f ms, p95 %.1f ms, worst %.1f ms, %d over 8 ms", name, sorted.count, over, mean, p95, sorted.last ?? 0, sorted.count { $0 > 8 }))
	}

	/// A conversation of `pairs` questions and answers, each answer with a paragraph, a table and code, open in a window.
	private static func conversation(pairs: Int, settles: Bool = true) -> (NSWindow, Remote, NSScrollView?) {
		let remote = Remote(name: "studio", copy: "measure-\(UUID().uuidString)", connection: Connection(watching: []) { Scripted.link() })
		let answer = """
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
		var entries: [[String: Any]] = []
		for number in 1...pairs {
			for (role, text) in [("user", "Step \(number): what is left of the plan, and where?"), ("assistant", String(format: answer, number))] {
				entries.append(["type": "message", "id": "\(role)\(number)", "timestamp": "2026-12-29T10:00:00Z", "message": ["role": role, "content": [["type": "text", "text": text]]]])
			}
		}
		let json = String(decoding: (try? JSONSerialization.data(withJSONObject: entries)) ?? Data("[]".utf8), as: UTF8.self)
		remote.demo(11, entries: json, status: #"{"title":"Fix the retry bug","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"}}"#, reply: nil, tools: [:])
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
