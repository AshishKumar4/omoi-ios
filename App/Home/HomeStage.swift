import OmpKit
import OmpRpc
import SwiftUI

/// Where the list goes: a session's conversation, or a terminal.
enum Stop: Hashable {
	case session(Int)
	/// A pane of a window; one started here takes the phone's size.
	case terminal(String, pane: String?, startedHere: Bool)

	var pid: Int? { if case .session(let pid) = self { pid } else { nil } }
}

/// Every session of the PC, a line or two for each: first what waits for you, then what works, then what is ready; and
/// the terminals below them.
struct HomeStage: View {
	let remote: Remote
	@Binding var path: [Stop]
	let showUsage: () -> Void
	@State private var question: Asked?
	@State private var ending: HubSession?
	/// The session named anew, and the name typed.
	@State private var naming: HubSession?
	@State private var typedName = ""
	@State private var problem: String?
	@State private var starting = false
	/// A folder being typed for a new terminal.
	@State private var typedFolder: String?
	/// What closes a terminal from the list asks first, and names what runs.
	@State private var closing: TerminalControl
	/// The folder the last terminal started here was in.
	@AppStorage("terminal.folder") private var folder = ""

	private struct Asked: Identifiable { let id: Int }

	/// - Parameter naming: a session it opens naming anew.
	init(remote: Remote, path: Binding<[Stop]>, naming: HubSession? = nil, showUsage: @escaping () -> Void) {
		(self.remote, _path, self.showUsage) = (remote, path, showUsage)
		_closing = State(initialValue: TerminalControl(remote: remote))
		(_naming, _typedName) = (State(initialValue: naming), State(initialValue: naming?.label.name ?? ""))
	}

	/// What stands in the list. All of it is one list, so the row of a session that ends its work moves and stays the
	/// same row; a new one would drop the touch that is on it.
	private enum Line: Identifiable {
		case title(String, Int, Color)
		case attention(Attention)
		case usage
		case drafts
		case session(HubSession)
		case terminals(Int)
		case terminal(Terminal)

		var id: AnyHashable {
			switch self {
			case .title(let text, _, _): text
			case .attention(let it): it.id
			case .usage: "usage"
			case .drafts: "drafts"
			case .session(let session): session.pid
			case .terminals: "terminals"
			case .terminal(let terminal): terminal.id
			}
		}
	}

	private var lines: [Line] {
		func section(_ title: String, _ color: Color, _ lines: [Line]) -> [Line] { lines.isEmpty ? [] : [.title(title, lines.count, color)] + lines }
		// The rows and their order are the shared core's; a window with a session in it is that session. Without terminals
		// in what the PC can do, none of them shows.
		let windows = remote.listed.filter { $0.section == .terminals }.compactMap(remote.terminal(of:))
		let terminals: [Line] = remote.features.contains("terminals") ? [.terminals(windows.count)] + windows.map(Line.terminal) : []
		let drafts: [Line] = remote.draftsForNewSessions.isEmpty ? [] : [.drafts]
		return section("Needs you", .attention, Attention.all(of: remote).map(Line.attention)) + drafts + [.usage]
			+ section("Replied", .accent, sessions(.replied).map(Line.session)) + section("Working", .accent, sessions(.working).map(Line.session)) + section("Ready", .quiet, sessions(.ready).map(Line.session)) + terminals
	}

	private func sessions(_ section: OmoiCore.Section) -> [HubSession] { remote.listed.filter { $0.section == section }.compactMap(remote.session(of:)) }

	var body: some View {
		NavigationStack(path: $path) {
			List(lines) { line in
				switch line {
				case .title(let text, let count, let color): title(text, count, color)
				case .attention(let it): attention(it).bare()
				case .usage: UsageStrip(remote: remote, show: showUsage).bare()
				case .drafts:
					StartingDrafts(remote: remote) { pid in if path.isEmpty { path = [.session(pid)] } }.bare()
				case .session(let session): row(session)
				case .terminals(let count): terminalsTitle(count)
				case .terminal(let terminal): row(terminal)
				}
			}
			.listStyle(.plain)
			.listSectionSpacing(0)
			.environment(\.defaultMinListRowHeight, 1)
			.stands(remote.freshness)
			.scrollContentBackground(.hidden)
			.scrollIndicators(.hidden)
			.contentMargins(.top, Stage.top, for: .scrollContent)
			.ignoresSafeArea(.container, edges: .top)
			.animation(.reveal, value: remote.sessions.map(\.pid))
			.fadesUnderEars()
			.background { backdrop }
			.overlay(alignment: .top) { band }
			.overlay(alignment: .bottom) { Standing(remote: remote, freshness: remote.freshness).padding(.bottom, 10) }
			.overlay { if remote.sessions.isEmpty { empty } }
			.ownHead()
			.navigationDestination(for: Stop.self) { stop in
				switch stop {
				case .session(let pid):
					ChatStage(remote: remote, session: remote.session(pid), startsWithAgents: remote.opensAgents == pid, go: go) { terminal, pane in
						path.append(.terminal(terminal.id, pane: pane.id, startedHere: false))
					}
				case .terminal(let id, let pane, let startedHere):
					TerminalStage(remote: remote, terminalID: id, paneID: pane, startedHere: startedHere) { other in
						// In place of this one, while it is the one shown.
						guard case .terminal(id, _, _)? = path.last else { return }
						path[path.count - 1] = .terminal(other.id, pane: nil, startedHere: false)
					}
				}
			}
			.onChange(of: path) { before, now in
				let (before, now) = (before.compactMap(\.pid), now.compactMap(\.pid))
				for pid in before where !now.contains(pid) { Task { await remote.close(pid) } }
			}
			.sheet(item: $question) { QuestionSheet(remote: remote, pid: $0.id) }
			.asks(for: closing)
			// Said here: the terminal it was typed in is left.
			.overlay(alignment: .bottom) { if let notice = closing.keys.notice { Notice(text: notice) { closing.keys.say(nil) }.padding(.bottom, 12) } }
			.onChange(of: remote.typingLost) { _, lost in closing.keys.say(lost.map(remote.sentence)) }
			.alert("A terminal in", isPresented: Binding(get: { typedFolder != nil }, set: { if !$0 { typedFolder = nil } })) {
				TextField("/home/you/project", text: Binding(get: { typedFolder ?? "" }, set: { typedFolder = $0 })).plainInput()
				Button("Start") { start(in: typedFolder.map(expanded)) }
				Button("Cancel", role: .cancel) {}
			} message: {
				Text("A folder on your PC.")
			}
			.confirmationDialog("End \(ending?.label.name ?? "this session")?", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), titleVisibility: .visible, presenting: ending) { session in
				Button("End session", role: .destructive) { if let id = session.sessionId { act { _ = try await remote.ask(.end(session.pid, showing: id)) } } }
			} message: { _ in Text("It saves first. You can go on with it later from Start something new.") }
			.alert("Rename \(naming?.label.name ?? "it")", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { session in
				TextField("Its own name", text: $typedName).plainInput()
				Button("Rename") { act { try await remote.name(session, typedName) } }
				Button("Cancel", role: .cancel) {}
			} message: { _ in Text("Its tmux window takes the name too. An empty name gives it back its own.") }
			.alert("That did not work", isPresented: .constant(problem != nil), presenting: problem) { _ in Button("OK") { problem = nil } } message: { Text($0) }
			.sensoryFeedback(.selection, trigger: path)
			.task(id: remote.isCurrent) { if remote.isCurrent { await remote.refreshUsage() } }
		}
	}

	private func go(_ pid: Int, agents: Bool) {
		remote.opensAgents = agents ? pid : nil
		path = [.session(pid)]
	}

	// MARK: Terminals

	/// Terminals, and the way to a new one: a tap starts it in the folder of the last one, or the home folder; a long
	/// touch chooses another.
	private func terminalsTitle(_ count: Int) -> some View {
		HStack(spacing: 7) {
			Text("Terminals").font(.text(15, .bold)).foregroundStyle(Color.ink)
			if count > 0 { Text("\(count)").font(.mono(13, .bold)).foregroundStyle(Color.quiet) }
			Spacer(minLength: 0)
			Button { start(in: folder.isEmpty ? remote.home : folder) } label: {
				Label(starting ? "Starting" : "New", systemImage: "plus")
					.font(.text(13.5, .semibold))
					.foregroundStyle(Color.accent)
					.padding(.horizontal, 12)
					.frame(height: 32)
					.background(Color.accent.opacity(0.14), in: .capsule)
			}
			.buttonStyle(.plain)
			.disabled(starting || !remote.isCurrent || (folder.isEmpty && remote.home == nil))
			.contextMenu {
				ForEach(recentFolders, id: \.self) { path in
					Button(remote.short(path), systemImage: "folder") { start(in: path) }
				}
				Button("Another Folder…", systemImage: "folder.badge.plus") { typedFolder = remote.home ?? "" }
			}
			.accessibilityLabel("New terminal in \(remote.short(folder.isEmpty ? remote.home ?? "" : folder))")
		}
		.padding(.top, 14)
		.padding(.bottom, 3)
		.padding(.horizontal, 4)
		.accessibilityAddTraits(.isHeader)
		.bare()
	}

	/// Folders the terminals and sessions are in, newest first.
	private var recentFolders: [String] {
		var seen: Set<String> = []
		let all = [remote.home].compactMap(\.self) + remote.terminals.sorted { $0.activeAt > $1.activeAt }.map(\.cwd) + remote.sessions.map(\.project)
		return all.filter { seen.insert($0).inserted }.prefix(8).map(\.self)
	}

	/// `~/work` as the PC knows it.
	private func expanded(_ path: String) -> String {
		guard let home = remote.home, path == "~" || path.hasPrefix("~/") else { return path }
		return home + path.dropFirst()
	}

	private func start(in folder: String?) {
		guard let folder, !starting else { return }
		starting = true
		let asked = path
		Task {
			defer { starting = false }
			do {
				let started = try await remote.ask(.startTerminal(in: folder), for: StartedTerminal.self)
				self.folder = folder
				// It opens where it was asked for; one who went elsewhere meanwhile finds it in the list.
				if path == asked { path.append(.terminal(started.terminal.id, pane: nil, startedHere: true)) }
			} catch { problem = error.localizedDescription }
		}
	}

	private func row(_ terminal: Terminal) -> some View {
		Button { path.append(.terminal(terminal.id, pane: nil, startedHere: false)) } label: { TerminalRow(terminal: terminal, folder: remote.short(terminal.cwd)) }
			.buttonStyle(PressDown())
			.bare()
			.swipeActions(edge: .trailing, allowsFullSwipe: false) {
				Button("Close", systemImage: "xmark", role: .destructive) { close(terminal) }.tint(.bad)
			}
			.contextMenu {
				Button("Open", systemImage: "terminal") { path.append(.terminal(terminal.id, pane: nil, startedHere: false)) }
				Button("Close…", systemImage: "xmark", role: .destructive) { close(terminal) }
			}
	}

	private func close(_ terminal: Terminal) { closing.askToClose(terminal) }

	private func act(_ work: @escaping () async throws -> Void) {
		Task { do { try await work() } catch { problem = error.localizedDescription } }
	}

	private func title(_ text: String, _ count: Int, _ color: Color) -> some View {
		HStack(spacing: 7) {
			Text(text).font(.text(15, .bold)).foregroundStyle(Color.ink)
			Text("\(count)").font(.mono(13, .bold)).foregroundStyle(color).contentTransition(.numericText(value: Double(count)))
		}
		.padding(.top, 14)
		.padding(.bottom, 3)
		.padding(.horizontal, 4)
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(.isHeader)
		.bare()
	}

	/// The colors of what works now, side by side at the top.
	private var backdrop: some View {
		ZStack(alignment: .top) {
			Color.page
			let alive = sessions(.working).prefix(4).map { Color.own($0.label.name).opacity(0.3) }
			LinearGradient(colors: alive.isEmpty ? [Color.accent.opacity(0.12)] : alive.count == 1 ? [alive[0], alive[0].opacity(0.4)] : Array(alive), startPoint: .leading, endPoint: .trailing)
				.mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) }
				.frame(height: 260)
				.animation(.easeInOut(duration: 1), value: sessions(.working).map(\.pid))
		}
		.ignoresSafeArea()
	}

	private var band: some View {
		Ears(isWide: remote.runningAgents > 0) {
			ear(remote.name, remote.freshness.isLive ? "live" : "not live", remote.freshness.isLive ? .quiet : .attention, .leading)
		} right: {
			let count = remote.sessions.count
			ear("\(count)", count == 1 ? "session" : "sessions", .quiet, .trailing)
		}
		.ignoresSafeArea(edges: .top)
		.allowsHitTesting(false)
	}

	private func ear(_ title: String, _ note: String, _ color: Color, _ side: HorizontalAlignment) -> some View {
		VStack(alignment: side, spacing: 1) {
			Text(title).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.8)
			Text(note).font(.system(size: 11.5)).foregroundStyle(color)
		}
		.padding(side == .leading ? .leading : .trailing, 8)
		.accessibilityElement(children: .combine)
	}

	@ViewBuilder private func attention(_ item: Attention) -> some View {
		switch item {
		case .question(let session): AskCard(session: session, remote: remote, open: { go(session.pid, agents: false) }, more: { question = Asked(id: session.pid) })
		case .asks(let session, let question):
			Button { go(session.pid, agents: false) } label: { AttentionLine(icon: "questionmark", color: .attention, title: "\(session.label.name) asks on your PC", detail: question, since: session.since) }.buttonStyle(PressDown())
		case .failed(let session, let problem):
			Button { go(session.pid, agents: false) } label: { AttentionLine(icon: "exclamationmark.triangle.fill", color: .bad, title: "\(session.label.name) stopped", detail: problem, since: session.since) }.buttonStyle(PressDown())
		case .signIn(let accounts):
			Button(action: showUsage) {
				AttentionLine(icon: "person.crop.circle.badge.exclamationmark", color: .attention, title: accounts.count == 1 ? "An account needs a new sign-in" : "\(accounts.count) accounts need a new sign-in", detail: accounts.map(\.label).joined(separator: ", "))
			}
			.buttonStyle(PressDown())
		}
	}

	/// A tap opens it; what else can be done is behind a swipe to each side, or a long touch.
	private func row(_ session: HubSession) -> some View {
		Button { go(session.pid, agents: false) } label: { SessionRow(session: session, row: remote.row(of: session), supervisor: remote.supervisor(of: session)) }
			.buttonStyle(PressDown())
			.bare()
			.swipeActions(edge: .trailing, allowsFullSwipe: false) { leave(session) }
			.swipeActions(edge: .leading) {
				if session.runningAgents > 0 { Button("Agents", systemImage: Step.Kind.agent.icon) { go(session.pid, agents: true) }.tint(.of(.magenta)) }
				if remote.isNew(session) { Button("Seen", systemImage: "checkmark") { remote.look(at: session.pid) }.tint(.accent) }
			}
			.contextMenu {
				Button("Open", systemImage: "bubble.left.and.text.bubble.right") { go(session.pid, agents: false) }
				if session.runningAgents > 0 { Button("\(session.runningAgents) agents", systemImage: Step.Kind.agent.icon) { go(session.pid, agents: true) } }
				Button("Rename", systemImage: "pencil") {
					typedName = session.label.name
					naming = session
				}
				SupervisorMenu(session: session, remote: remote) { problem = $0 }
				leave(session)
			}
	}

	@ViewBuilder private func leave(_ session: HubSession) -> some View {
		if session.controllable {
			// Without its conversation the computer could only be told a process, which can run another by then.
			if session.sessionId != nil { Button("End", systemImage: "power", role: .destructive) { ending = session }.tint(.bad) }
			if session.status == .working { Button("Stop", systemImage: "stop.fill") { act { try await remote.interrupt(session.pid) } }.tint(.attention) }
		}
	}

	@ViewBuilder private var empty: some View {
		if remote.isCurrent {
			ContentUnavailableView("Nothing runs", systemImage: "moon.zzz", description: Text("Start something below, or run omp on your PC."))
		} else if case .refused(let message) = remote.state {
			ContentUnavailableView("Not connected", systemImage: "lock.slash", description: Text(message))
		} else if remote.state == .offline {
			ContentUnavailableView("Can’t reach your PC", systemImage: "wifi.slash", description: Text("It may be asleep or offline. The app keeps trying."))
		} else {
			ProgressView()
		}
	}
}

extension View {
	/// A row of a list with nothing of the list around it.
	fileprivate func bare() -> some View {
		listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 4, leading: Stage.side - 4, bottom: 4, trailing: Stage.side - 4))
	}
}

/// What is left for the sessions, a provider beside the other: of each the account sessions take next, as the shared
/// core says.
private struct UsageStrip: View {
	let remote: Remote
	let show: () -> Void

	private var left: [(id: String, name: String, left: Double)] {
		guard let usage = remote.usage else { return [] }
		let lines = (remote.usageLook?.inUse ?? []).compactMap { line -> (id: String, name: String, left: Double)? in
			guard usage.accounts.indices.contains(Int(line.account)), usage.accounts[Int(line.account)].limits.indices.contains(Int(line.limit)) else { return nil }
			return usage.accounts[Int(line.account)].limits[Int(line.limit)].left.map { (line.provider, line.name, $0) }
		}
		return Array(lines.prefix(4))
	}

	var body: some View {
		if !left.isEmpty {
			Button(action: show) {
				HStack(spacing: 14) {
					ForEach(left, id: \.id) { item in
						VStack(alignment: .leading, spacing: 6) {
							HStack(alignment: .firstTextBaseline, spacing: 0) {
								Text(item.name).font(.text(12.5, .medium)).foregroundStyle(Color.quiet)
								Spacer(minLength: 2)
								Text("\(Int(item.left))%").font(.mono(12.5, .bold)).foregroundStyle(Bar.color(item.left))
							}
							.lineLimit(1).minimumScaleFactor(0.75)
							Bar(left: item.left).frame(height: 4)
						}
						.accessibilityElement(children: .combine)
					}
				}
				.padding(.horizontal, 14)
				.padding(.vertical, 11)
				.background(Color.card.opacity(0.6), in: .rect(cornerRadius: 16, style: .continuous))
				.contentShape(.rect)
			}
			.buttonStyle(PressDown())
			.accessibilityIdentifier("left")
		}
	}
}

/// A session on two lines, three while it works: who, what now, and how far.
private struct SessionRow: View {
	let session: HubSession
	/// As the shared core lists it.
	let row: Listed?
	/// What supervises it, by name.
	let supervisor: String?

	var body: some View {
		let label = session.label
		let color = Color.own(label.name)
		let (isNew, hasReplied) = (row?.sign == .new, row?.section == .replied)
		// Its agents and its commands work on after its own turn, as the core lists it.
		let isWorking = row.map { $0.section == .working } ?? (session.status == .working)
		HStack(alignment: .top, spacing: 12) {
			SessionSign(label: label, size: 42)
			VStack(alignment: .leading, spacing: 3) {
				HStack(alignment: .firstTextBaseline, spacing: 7) {
					Text(label.name).font(.text(16.5, .bold)).foregroundStyle(Color.ink)
					if isNew { Circle().fill(Color.accent).frame(width: 8, height: 8).accessibilityLabel("New") }
					if let supervisor { SupervisedMark(name: supervisor) }
					// What it is about gives way first.
					Text(label.topic ?? "").font(.text(13.5)).foregroundStyle(Color.faint).layoutPriority(-1)
					Spacer(minLength: 0)
					Elapsed(since: row?.since ?? session.since).font(.mono(12.5, .semibold)).foregroundStyle(isWorking ? color : hasReplied ? .accent : .faint).layoutPriority(1)
				}
				if isWorking {
					HStack(alignment: .firstTextBaseline, spacing: 7) {
						Image(systemName: session.signIcon).font(.system(size: 11, weight: .bold)).foregroundStyle(session.signColor).frame(width: 15)
						Shimmer { Text(row?.quiet ?? session.line ?? "Working").font(.text(14, .medium)).foregroundStyle(Color.ink) }
					}
				} else if hasReplied, let row {
					Text(row.quiet).font(.text(14)).foregroundStyle(Color.ink).lineLimit(2)
				} else if let line = session.line { Text(line).font(.text(14)).foregroundStyle(isNew ? Color.ink : .quiet) }
				// Its agents can go on after its own turn.
				if isWorking || session.runningAgents > 0 { facts.padding(.top, 3) }
			}
			.lineLimit(1)
		}
		.multilineTextAlignment(.leading)
		.padding(.horizontal, 12)
		.padding(.vertical, 10)
		.background { if isWorking || hasReplied { Color.clear.surface(hasReplied ? .accent : color, radius: 20) } else { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.card.opacity(0.5)) } }
		.contentShape(.rect(cornerRadius: 20))
		.accessibilityElement(children: .combine)
		.accessibilityIdentifier("session")
	}

	private var facts: some View {
		HStack(spacing: 8) {
			if let todos = session.todos, todos.count == 2, todos[0] < todos[1] {
				TodoBar(done: todos[0], all: todos[1]).frame(width: 54)
				Text("\(todos[0])/\(todos[1])").font(.mono(11.5, .semibold)).foregroundStyle(Color.quiet)
			}
			Text([session.model, session.contextPercent.map { "\($0)% full" }, session.cost.flatMap { $0 >= 0.01 ? $0.formatted(.currency(code: "USD")) : nil }].compactMap(\.self).joined(separator: " · ")).font(.text(12)).foregroundStyle(Color.faint)
			Spacer(minLength: 0)
			let agents = session.agents ?? []
			if !agents.isEmpty { HStack(spacing: -7) { ForEach(agents.prefix(3), id: \.id) { Face(name: $0.id, size: 18).background(Color.card, in: .rect(cornerRadius: 6)) } } }
			if session.runningAgents > 0 { Text("\(session.runningAgents)").font(.mono(11.5, .bold)).foregroundStyle(Color.of(.magenta)) }
		}
	}
}

/// A question, answered right here when it is one choice.
private struct AskCard: View {
	let session: HubSession
	let remote: Remote
	let open: () -> Void
	let more: () -> Void
	@State private var sent: String?
	@State private var problem: String?

	/// Answered with one tap where one key answers it, as the core says, and its options fit.
	private var options: [Question.Option]? {
		guard let options = session.question?.quickOptions, options.count <= 4 else { return nil }
		return options
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Button(action: open) {
				HStack(spacing: 8) {
					SessionSign(label: session.label, size: 34, agent: session.agent)
					VStack(alignment: .leading, spacing: 1) {
						Text(session.label.name).font(.text(15.5, .bold)).foregroundStyle(Color.ink)
						Text("asks you").font(.text(12.5, .semibold)).foregroundStyle(Color.attention)
					}
					.lineLimit(1)
					Spacer(minLength: 4)
					Elapsed(since: session.since).font(.mono(12.5, .semibold)).foregroundStyle(Color.attention)
				}
				.foregroundStyle(Color.quiet)
				.contentShape(.rect)
			}
			.buttonStyle(.plain)
			Text(session.question?.title ?? "").font(.system(size: 20, weight: .semibold)).lineSpacing(1.5).lineLimit(5)
			// The field's own question, below the title, where it has one.
			if let asks = session.question?.quick?.asks { Text(asks).font(.system(size: 16, weight: .medium)).foregroundStyle(Color.quiet).lineLimit(3) }
			if let options, let question = session.question {
				VStack(spacing: 8) {
					ForEach(options) { option in
						Button { Task { await answer(question, option) } } label: {
							HStack(spacing: 10) {
								VStack(alignment: .leading, spacing: 2) {
									Text(option.label).font(.system(size: 16, weight: .semibold))
									if let detail = option.detail { Text(detail).font(.system(size: 13.5)).foregroundStyle(Color.quiet).lineLimit(2) }
								}
								Spacer(minLength: 0)
								if sent == option.id { ProgressView() }
							}
							.multilineTextAlignment(.leading)
							.padding(.horizontal, 15)
							.padding(.vertical, 12)
							.background(Color.attention.opacity(0.13), in: .rect(cornerRadius: 17, style: .continuous))
						}
						.buttonStyle(PressDown())
						.disabled(sent != nil || option.disabled)
					}
				}
				Button("Write my own answer", action: more).font(.meta).foregroundStyle(Color.quiet).buttonStyle(.plain)
			} else {
				Button("Answer", action: more).buttonStyle(ProminentButton())
			}
			if let problem { Text(problem).font(.meta).foregroundStyle(Color.bad) }
		}
		.padding(16)
		.surface(.attention, radius: 26)
		.sensoryFeedback(.success, trigger: sent) { _, now in now != nil }
	}

	private func answer(_ question: Question, _ option: Question.Option) async {
		guard let response = question.quickAnswer(option) else { return }
		sent = option.id
		do { _ = try await remote.ask(.answer(session.pid, response)) } catch {
			problem = error.localizedDescription
			sent = nil
		}
	}
}

/// A tmux window of the PC: its name or what runs in it, its folder, and when it was last used.
private struct TerminalRow: View {
	let terminal: Terminal
	let folder: String

	var body: some View {
		let color = Color.own(terminal.title)
		HStack(spacing: 12) {
			Image(systemName: "terminal")
				.font(.system(size: 17, weight: .semibold))
				.foregroundStyle(color)
				.frame(width: 42, height: 42)
				.background(color.opacity(0.16), in: .rect(cornerRadius: 12, style: .continuous))
			VStack(alignment: .leading, spacing: 3) {
				HStack(alignment: .firstTextBaseline, spacing: 7) {
					Text(terminal.title).font(.text(16.5, .bold)).foregroundStyle(Color.ink)
					if terminal.panes.count > 1 { Text("\(terminal.panes.count) panes").font(.text(13.5)).foregroundStyle(Color.faint) }
					Spacer(minLength: 0)
					Elapsed(since: terminal.activeAt).font(.mono(12.5, .semibold)).foregroundStyle(Color.faint).layoutPriority(1)
				}
				Text(folder).font(.mono(13)).foregroundStyle(Color.quiet)
			}
			.lineLimit(1)
		}
		.padding(.horizontal, 12)
		.padding(.vertical, 10)
		.background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.card.opacity(0.5)))
		.contentShape(.rect(cornerRadius: 20))
		.accessibilityElement(children: .combine)
		.accessibilityIdentifier("terminal")
	}
}
