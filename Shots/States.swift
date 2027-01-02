import AppKit
import OmpKit
import SwiftUI

/// The states of the design, each a window of made-up computers.
@MainActor enum Shots {
	static func all() {
		shoot("one") { one() }
		shoot("asks") {
			let (desk, workspace) = one()
			workspace.open(item(desk, 1))
			return (desk, workspace)
		}
		// A session answered just now, while the owner reads another one.
		shoot("replied") {
			let (desk, workspace) = one()
			desk.computers[0].remote.demo(3, replies: "The best schedule is **cosine with a floor of 0.02**. It beats the linear one by 4 %, and the loss is flat from epoch 30 on. Shall I start the long run with it?")
			return (desk, workspace)
		}
		// The connection broke: what shows is from before.
		shoot("back") {
			let (desk, workspace) = one()
			desk.computers[0].remote.demo(comesBackSince: .now - 2 * 3600)
			return (desk, workspace)
		}
		shoot("feedback") {
			let (desk, workspace) = one()
			Demo.comments(in: desk.computers[0].remote)
			return (desk, workspace)
		}
		shoot("text") {
			let (desk, workspace) = one(state: "text")
			return (desk, workspace)
		}
		// Formulas in TeX, drawn: in the lines of a paragraph, a list, a quote and a table, on lines of their own, wider
		// than the room, and one that cannot be laid out.
		shoot("formulas") { one(state: "formulas") }
		shoot("formulas-narrow", size: CGSize(width: 900, height: 900)) { one(state: "formulas") }
		shoot("split") {
			let (desk, workspace) = one()
			workspace.split(.across)
			workspace.open(item(desk, 5))
			return (desk, workspace)
		}
		shoot("slim") {
			let (desk, workspace) = one()
			workspace.sidebar = .slim
			return (desk, workspace)
		}
		shoot("find") {
			let (desk, workspace) = one()
			workspace.isFinding = true
			return (desk, workspace)
		}
		// The panel of what is new: as it opens on a session, and as the user types a folder for a terminal.
		shoot("new") {
			let (desk, workspace) = one()
			workspace.creating = Workspace.Creating(computer: desk.computers[0].id, kind: .session)
			return (desk, workspace)
		}
		// A session named anew in place, in the sidebar.
		shoot("rename") {
			let (desk, workspace) = one()
			workspace.naming = .session(computer: desk.computers[0].id, conversation: nil, pid: 2)
			return (desk, workspace)
		}
		shoot("new-typing") {
			let (desk, workspace) = one()
			workspace.creating = Workspace.Creating(computer: desk.computers[0].id, kind: .terminal, folder: "~/src/om")
			return (desk, workspace)
		}
		shoot("first") { (Desk(computers: []), Workspace()) }
		shoot("empty") {
			let desk = Desk(computers: [computer(.here, "think")])
			return (desk, Workspace())
		}
		shoot("away") {
			let computer = Computer(.ssh("buildbox"), remote: Remote(name: "buildbox", copy: "demo-away", connection: Connection(watching: []) { throw LinkError.disconnected }))
			computer.remote.demo(away: "buildbox did not accept your SSH key.")
			return (Desk(computers: [computer]), Workspace())
		}
		shoot("computers") {
			let home = computer(.here, "chat")
			let away = Computer(.ssh("buildbox"), remote: Remote(name: "buildbox", copy: "demo-away", connection: Connection(watching: []) { throw LinkError.disconnected }))
			away.remote.demo(away: "buildbox does not answer. It may be asleep or offline.")
			let desk = Desk(computers: [home, away])
			let workspace = Workspace()
			workspace.open(item(desk, 2))
			return (desk, workspace)
		}
		shoot("one-of-two") {
			let home = computer(.here, "chat")
			let away = Computer(.ssh("buildbox"), remote: Remote(name: "buildbox", copy: "demo-away", connection: Connection(watching: []) { throw LinkError.disconnected }))
			let desk = Desk(computers: [home, away])
			let workspace = Workspace()
			workspace.sidebarComputer = home.id
			workspace.open(item(desk, 2))
			return (desk, workspace)
		}
		shoot("narrow", size: CGSize(width: 900, height: 640)) { one() }
		shoot("terminal") { terminal("@1") }
		shoot("panes") { terminal("@2") }
		shoot("keys") { terminal("@1") } then: { window in
			// The user's prefix, as the hand types it: the keys show after half a second.
			guard let screen = window.contentView?.firstDescendant(ScreenView.self),
				let prefix = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{2}", charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11)
			else { return }
			window.makeFirstResponder(screen)
			screen.keyDown(with: prefix)
		}
		// On GitHub's screen, with the real bar: one part, two parts, an agent open.
		let onScreen = [CGSize(width: 1920, height: 1205), CGSize(width: 1440, height: 900), CGSize(width: 790, height: 900), CGSize(width: 640, height: 420)]
		shootOnScreen("one", sizes: onScreen) { one() }
		shootOnScreen("two", sizes: onScreen) {
			let (desk, workspace) = one()
			workspace.split(.across)
			workspace.open(item(desk, 5))
			return (desk, workspace)
		}
		shootOnScreen("agent", sizes: onScreen) {
			let (desk, workspace) = one()
			desk.computers[0].remote.demo(2, status: Shots.agents)
			workspace.open(.agent(computer: desk.computers[0].id, conversation: nil, pid: 2, agent: "PoolFinder-0"))
			workspace.inspects = true
			return (desk, workspace)
		}
		shoot("agent") {
			let (desk, workspace) = one()
			let id = desk.computers[0].id
			desk.computers[0].remote.demo(2, status: Shots.agents)
			workspace.open(.agent(computer: id, conversation: nil, pid: 2, agent: "PoolFinder-0"))
			workspace.inspects = true
			return (desk, workspace)
		}
		shoot("inspector") {
			let (desk, workspace) = one()
			workspace.inspects = true
			return (desk, workspace)
		}
		shoot("gone") {
			let (desk, workspace) = one()
			workspace.open(item(desk, 5))
			workspace.open(.session(computer: desk.computers[0].id, conversation: "gone", pid: 99))
			return (desk, workspace)
		}
		shoot("stopped") {
			let (desk, workspace) = one()
			Demo.stopped(in: desk.computers[0].remote)
			workspace.open(item(desk, 3))
			return (desk, workspace)
		}
		shoot("pictures") {
			let (desk, workspace) = one()
			Demo.pictures(in: desk.computers[0].remote)
			workspace.open(item(desk, 2))
			return (desk, workspace)
		}
		shoot("hours") {
			let (desk, workspace) = one()
			Demo.hours(in: desk.computers[0].remote)
			workspace.open(item(desk, 4))
			return (desk, workspace)
		}
		// Files the conversation names, beside it: a PDF, a Markdown file, code at the lines a step read, and the folder of
		// the session.
		shoot("file-pdf") { besideChat { .file(computer: $0, path: "/home/a/media/timings.pdf", lines: nil) } }
		shoot("file-markdown") { besideChat { .file(computer: $0, path: "/home/a/media/REPORT.md", lines: nil) } }
		shoot("file-code") { besideChat { .file(computer: $0, path: "/home/a/media/packages/media/test/pool.ts", lines: 6...9) } }
		shoot("files") { besideChat { .folder(computer: $0, path: "/home/a/media") } }
		shoot("nothing") {
			let desk = Desk(computers: [computer(.here, "chat")])
			return (desk, Workspace())
		}
		let sheets = computer(.here, "chat")
		let media = sheets.remote.session(2)
		shootSheet("sheet-controls", wanted: SheetSize.controls) { AnyView(ControlsSheet(remote: sheets.remote, session: media) { _ in }) }
		shootSheet("sheet-model", wanted: SheetSize.controls) { AnyView(ControlsSheet(remote: sheets.remote, session: media, picksModel: true) { _ in }) }
		shootSheet("sheet-changes", wanted: SheetSize.changes) { AnyView(ChangesSheet(session: media)) }
		shootSheet("sheet-todos", wanted: SheetSize.todos) { AnyView(TodosSheet(session: media)) }
		shootSheet("sheet-usage", wanted: SheetSize.usage) { AnyView(UsageSheet(computer: sheets)) }
		shootSheet("sheet-usage-adding", wanted: SheetSize.usage) {
			sheets.remote.demo(signIn: "demo", steps: Scripted.signInSteps)
			return AnyView(UsageSheet(computer: sheets, adding: "anthropic", signIn: "demo"))
		}
		shootSheet("sheet-add-computer", wanted: SheetSize.addComputer) { AnyView(FirstStart(desk: Desk(computers: [sheets])) {}) }
		shootSheet("sheet-pair", size: CGSize(width: 520, height: 520)) { AnyView(PairSheet(desk: Desk(computers: [sheets]))) }
		shootSheet("shortcuts", size: CGSize(width: 480, height: 620)) { AnyView(ShortcutsView()) }
		shoot("beside") {
			let (desk, workspace) = terminal("@1")
			workspace.split(.across)
			workspace.open(.session(computer: desk.computers[0].id, conversation: nil, pid: 11))
			return (desk, workspace)
		}
		// Last: a conversation keeps what is selected and commented on for as long as the app runs.
		shoot("comment") { one() } then: { select(in: $0) }
		shoot("commenting") { one() } then: { select(in: $0, writing: "Why twice? The provider already retries.") }
		shoot("comments") { one() } then: { select(in: $0, writing: "Why twice? The provider already retries.", keeps: true) }
	}

	/// Over two texts near the end of the answer, from the middle of one to the middle of the next, as a drag selects:
	/// with its bubble, a comment being written, or the comment kept.
	private static func select(in window: NSWindow, writing: String? = nil, keeps: Bool = false) {
		let pieces = (window.contentView?.descendants(PieceView.self) ?? []).filter { $0.text.length > 30 && $0.visibleRect.height > 0 }
			.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
		guard pieces.count >= 2, let selecting = pieces[0].selecting else { return print("comment: fewer than two texts show") }
		for remark in selecting.remarks.all { selecting.remarks.remove(remark.id) }
		let (first, second) = (pieces[pieces.count - 2], pieces[pieces.count - 1])
		selecting.select(from: (first, first.text.length / 2), to: (second, second.text.length / 3))
		if let writing { selecting.write(writing) }
		if keeps { selecting.keep() }

	}

	/// Twenty-three agents with long names, as a big session has: the first one ended, the newest working.
	static let agents: String = {
		let names = ["PoolFinder", "CiTimingsCollector", "FixtureShrinkerForTheMediaSuite", "SchemaDiffReader", "FlakeHunter", "ImageResizeBench"]
		let now = Date.now.timeIntervalSince1970 * 1000
		let list = (0..<23).map { index in
			let status = index == 0 || index % 4 == 1 ? "completed" : index % 7 == 3 ? "failed" : "running"
			return #"{"id":"\#(names[index % names.count])-\#(index)","name":"task","status":"\#(status)","task":"Find every test that starts its own worker pool, part \#(index + 1) of the suite","doing":"bash","startedAt":\#(now - Double(23 - index) * 60_000)}"#
		}
		return #"{"title":"🏎️ media: Speed up image pipeline","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"},"contextPercent":41,"cost":3.42,"working":true,"agents":[\#(list.joined(separator: ","))]}"#
	}()

	/// A computer on the wire with terminals, one of them open.
	private static func terminal(_ id: String) -> (Desk, Workspace) {
		let remote = Remote(name: "studio", copy: "demo-studio", connection: Connection(watching: []) { Scripted.link() })
		remote.demo(11, entries: "[\(said("c1", "user", "Make a repeated request unable to charge twice.")),\(said("c2", "assistant", "The new client sends the same key for every try of a charge, so a repeated request cannot charge twice. **87 tests pass**; one still fails, and I am on it."))]", status: #"{"title":"Fix the retry bug","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"},"working":true}"#, reply: nil, tools: [:])
		let computer = Computer(.here, remote: remote)
		Task { await remote.start() }
		let workspace = Workspace()
		workspace.open(.terminal(computer: computer.id, id: id))
		return (Desk(computers: [computer]), workspace)
	}

	/// The conversation of the media tests, and beside it a file or folder of its computer.
	private static func besideChat(_ item: (String) -> Item) -> (Desk, Workspace) {
		let (desk, workspace) = one()
		workspace.openAside(item(desk.computers[0].id))
		return (desk, workspace)
	}

	/// One computer, its conversation of the media tests open.
	private static func one(state: String = "chat") -> (Desk, Workspace) {
		let desk = Desk(computers: [computer(.here, state)])
		let workspace = Workspace()
		workspace.open(item(desk, 2))
		return (desk, workspace)
	}

	private static func computer(_ place: Place, _ state: String) -> Computer {
		let remote = Demo.remote(state)
		remote.demo(terminals: terminals)
		// The question and the finished rename have a conversation of their own.
		remote.demo(1, entries: "[\(said("u1", "user", "Retries charge twice when the provider times out. Fix it."))]", status: #"{"title":"Fix the retry bug","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"}}"#, reply: nil, tools: [:])
		remote.demo(5, entries: "[\(said("u5", "user", "Rename the billing module to payments.")),\(said("a5", "assistant", "Done. **14 files** changed, and every test passes.\\n\\n- `billing/` is `payments/` now\\n- the old imports still work for one release"))]", status: #"{"title":"Rename the billing module","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"}}"#, reply: nil, tools: [:])
		return Computer(place, remote: remote)
	}

	private static func said(_ id: String, _ role: String, _ text: String) -> String {
		#"{"type":"message","id":"\#(id)","timestamp":"\#(Date.now.addingTimeInterval(-600).ISO8601Format())","message":{"role":"\#(role)","content":[{"type":"text","text":"\#(text)"}]}}"#
	}

	private static func item(_ desk: Desk, _ pid: Int) -> Item {
		let computer = desk.computers[0]
		return .session(computer: computer.id, conversation: computer.remote.sessions.first { $0.pid == pid }?.sessionId, pid: pid)
	}

	private static var terminals: [Terminal] {
		let now = Date.now.timeIntervalSince1970 * 1000
		let json = """
			[{"id":"@4","group":"work","index":4,"name":"logs","command":"journalctl -f","cwd":"/home/a/shop","activeAt":\(now - 42 * 60_000),"layout":"b25d,120x40,0,0,4","panes":[{"id":"%4","pid":4100,"tty":"/dev/pts/4","active":true}]},
			{"id":"@5","group":"work","index":5,"name":"shell","cwd":"/home/a/work/shop","activeAt":\(now - 49 * 60_000),"layout":"b25e,120x40,0,0,5","panes":[{"id":"%5","pid":4200,"tty":"/dev/pts/5","active":true}]}]
			"""
		return (try? JSONDecoder().decode([Terminal].self, from: Data(json.utf8))) ?? []
	}
}
