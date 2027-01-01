import AppKit
import OmpKit
import SwiftUI

/// All that is new, in one small panel: a session of omp or a terminal of its own, in a folder of the computer. The
/// folders used most stand first, as their sessions are named: a click or ⌘1 to ⌘9 starts a session there, with ⌥ it
/// goes on with the last conversation there. Then the choice, the one used last on the left; below it the folder, which begins with the folder of what is open,
/// with recent folders under it, and the computer's own folders as one types (Tab or → goes in, `..` goes up). Return
/// starts, Esc closes. While the choice has the keyboard, ←/→ change it and what is typed goes to the folder. What a
/// session can take beyond that (a first message, a conversation to go on with) waits behind one quiet line.
struct NewPanel: View {
	let desk: Desk
	let workspace: Workspace
	let asked: Workspace.Creating

	@AppStorage("newKind") private var lastKind = NewKind.session
	@State private var kind = NewKind.session
	@State private var path = ""
	/// The user changed the folder: the computer's folders for it show, not the recent ones.
	@State private var isTyped = false
	@State private var found: [String] = []
	@State private var chosen: Int?
	@State private var recent = Fetched<RecentWork>()
	/// The folders used most, read once the recent ones come.
	@State private var starts: [QuickStart] = []
	/// The agents the computer offers beside Omoi Agent, and the one chosen.
	@State private var offers = Fetched<[AgentOffer]>()
	@State private var agent: AgentOffer?
	@State private var showsMore = false
	@State private var message = ""
	@State private var starting: String?
	@State private var problem: String?
	@FocusState private var focus: Focus?

	private enum Focus: Hashable { case kind, folder, message }

	private var computer: Computer? { desk.computer(asked.computer) }
	private var remote: Remote? { computer?.remote }
	/// The computer finds its folders for what is typed; an older one knows only its recent ones.
	private var findsFolders: Bool { remote?.features.contains("folders") == true }

	/// What the list under the folder shows: whole paths.
	private var rows: [String] {
		let known = (recent.value?.projects ?? []).map(\.cwd)
		guard isTyped else { return Array(known.filter { $0 != whole(path) }.prefix(8)) }
		if findsFolders { return Array(found.prefix(8)) }
		let typed = whole(path)
		return Array(known.filter { $0.hasPrefix(typed) && $0 != typed }.prefix(8))
	}

	var body: some View {
		let rows = rows
		VStack(alignment: .leading, spacing: 0) {
			if !starts.isEmpty {
				quick.padding(12)
				Divider().opacity(0.4)
			}
			choices.padding(12)
			if kind == .session, let offers = offers.value, !offers.isEmpty { AgentChoice(offers: offers, chosen: $agent).padding([.horizontal, .bottom], 12) }
			Divider().opacity(0.4)
			HStack(spacing: 10) {
				Image(systemName: "folder").foregroundStyle(Color.faint)
				TextField("Folder, such as ~/work/shop", text: $path)
					.textFieldStyle(.plain)
					.font(.system(size: 15, design: .monospaced))
					.focused($focus, equals: .folder)
					.onSubmit { start(rows) }
					.onKeyPress(.downArrow) { move(1, rows.count) }
					.onKeyPress(.upArrow) { move(-1, rows.count) }
					.onKeyPress(.tab) { goIn(rows) }
					.onKeyPress(.rightArrow) { isTyped && chosen != nil ? goIn(rows) : .ignored }
					.onKeyPress(.escape) { close() }
			}
			.padding(.horizontal, 16)
			.frame(height: 44)
			if !rows.isEmpty {
				VStack(alignment: .leading, spacing: 1) {
					if !isTyped { Heading("Recent folders").padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 2) }
					ForEach(Array(rows.enumerated()), id: \.element) { index, row in
						folder(row, isChosen: index == chosen).onTapGesture {
							chosen = index
							start(rows)
						}
					}
				}
				.padding(.horizontal, 6)
				.padding(.bottom, 6)
			}
			if kind == .session { more }
			Divider().opacity(0.4)
			HStack(spacing: 12) {
				if let problem {
					Text(problem).font(.system(size: 12)).foregroundStyle(Color.bad).lineLimit(2)
				} else {
					Text(computer?.name ?? "").font(.system(size: 12)).foregroundStyle(Color.faint)
				}
				Spacer(minLength: 8)
				if starting != nil { ProgressView().controlSize(.small) }
				Text(starts.isEmpty ? "Return starts  ·  Esc closes" : "⌘1–⌘9 start, ⌥ goes on  ·  Return starts  ·  Esc closes").font(.system(size: 11.5)).foregroundStyle(Color.faint)
			}
			.padding(.horizontal, 16)
			.frame(height: 34)
		}
		.frame(width: 580)
		.background(Color.card, in: .rect(cornerRadius: 14, style: .continuous))
		.overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.hair, lineWidth: 0.8) }
		.shadow(color: .black.opacity(0.25), radius: 24, y: 10)
		.onAppear(perform: begin)
		.task { if let remote { await recent.load(.recent, from: remote) } }
		.task { if let remote, remote.features.contains("agents") { await offers.load(.agents, from: remote) } }
		.onChange(of: recent.value, initial: true) { starts = recent.value?.starts ?? [] }
		.onChange(of: workspace.quickAsked) {
			guard let asked = workspace.quickAsked else { return }
			workspace.quickAsked = nil
			if starts.indices.contains(asked.number - 1) { go(starts[asked.number - 1], continues: asked.continues) }
		}
		.task(id: isTyped ? path : nil) { await find() }
		.onChange(of: path) { _, now in typedUp(now) }
		.onChange(of: kind) { _, now in lastKind = now }
	}

	// MARK: The parts

	/// The folders used most, three to a line: a click starts a session there, with ⌥ it goes on with the last
	/// conversation there.
	private var quick: some View {
		LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
			ForEach(Array(starts.enumerated()), id: \.element.cwd) { index, start in
				Button { go(start, continues: NSEvent.modifierFlags.contains(.option)) } label: {
					HStack(spacing: 9) {
						SessionSign(label: OmpKit.Title(start.title, name: start.name, folder: start.name), size: 26)
						Text(start.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink).lineLimit(1)
						Spacer(minLength: 0)
						if let starting, starting == start.cwd || starting == start.sessionId { ProgressView().controlSize(.small) } else { Text("⌘\(index + 1)").font(.system(size: 11)).foregroundStyle(Color.faint) }
					}
					.padding(.horizontal, 8)
					.frame(height: 40)
					.background(Color.raised.opacity(0.5), in: .rect(cornerRadius: 9, style: .continuous))
					.contentShape(.rect)
				}
				.buttonStyle(.plain)
				.disabled(starting != nil)
				.help("A session in \(remote?.short(start.cwd) ?? start.cwd); with ⌥ it goes on with \(start.title ?? "the last conversation there")")
				.contextMenu {
					Button("New Session in \(start.name)") { go(start, continues: false) }
					if start.sessionId != nil { Button("Continue \(start.name)") { go(start, continues: true) } }
				}
			}
		}
	}

	/// Session and Terminal, side by side, the one used last first.
	private var choices: some View {
		HStack(spacing: 10) {
			ForEach(lastKind == .terminal ? [NewKind.terminal, .session] : [.session, .terminal], id: \.self) { each in
				choice(each).onTapGesture {
					kind = each
					focus = .folder
				}
			}
		}
		.focusable()
		.focusEffectDisabled()
		.focused($focus, equals: .kind)
		.onKeyPress(.leftArrow) { flip() }
		.onKeyPress(.rightArrow) { flip() }
		.onKeyPress(.downArrow) {
			focus = .folder
			return .handled
		}
		.onKeyPress(.return) {
			start(rows)
			return .handled
		}
		.onKeyPress(.escape) { close() }
		// What is typed here is a folder: it goes on the one shown, or begins anew at / or ~.
		.onKeyPress(phases: .down) { press in
			guard press.modifiers.isDisjoint(with: [.command, .control]), let first = press.characters.unicodeScalars.first,
				!CharacterSet.controlCharacters.contains(first), first.value < 0xF700
			else { return .ignored }
			path = press.characters == "/" || press.characters == "~" ? press.characters : path + press.characters
			focus = .folder
			return .handled
		}
	}

	private func choice(_ each: NewKind) -> some View {
		let isChosen = each == kind
		return HStack(spacing: 12) {
			Image(systemName: each == .session ? "sparkles" : "apple.terminal")
				.font(.system(size: 17, weight: .medium))
				.foregroundStyle(isChosen ? Color.accent : .quiet)
				.frame(width: 26)
			VStack(alignment: .leading, spacing: 2) {
				Text(each == .session ? "Session" : "Terminal").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
				Text(each == .session ? "an agent works in the folder" : "a shell in tmux, in the folder").font(.system(size: 12)).foregroundStyle(Color.quiet)
			}
			Spacer(minLength: 0)
		}
		.padding(.horizontal, 12)
		.frame(maxWidth: .infinity, minHeight: 54)
		.background(isChosen ? Color.accent.opacity(0.12) : Color.raised.opacity(0.5), in: .rect(cornerRadius: 10, style: .continuous))
		.overlay {
			RoundedRectangle(cornerRadius: 10, style: .continuous)
				.strokeBorder(isChosen ? Color.accent.opacity(focus == .kind ? 0.9 : 0.5) : Color.hair, lineWidth: isChosen ? 1.2 : 0.8)
		}
		.contentShape(.rect)
		.accessibilityAddTraits(isChosen ? .isSelected : [])
	}

	private func folder(_ row: String, isChosen: Bool) -> some View {
		HStack(spacing: 10) {
			Text(name(row)).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ink)
			Text(remote?.short(row) ?? row).font(.system(size: 12)).foregroundStyle(Color.faint).lineLimit(1).truncationMode(.head)
			Spacer(minLength: 0)
			if isChosen { Text(isTyped ? "Tab goes in" : "Return starts").font(.system(size: 11)).foregroundStyle(Color.faint) }
		}
		.padding(.horizontal, 10)
		.frame(height: 30)
		.background(isChosen ? Color.accent.opacity(0.14) : .clear, in: .rect(cornerRadius: 7, style: .continuous))
		.contentShape(.rect)
	}

	/// A session's first message, or a conversation of the computer to go on with: behind one quiet line.
	@ViewBuilder private var more: some View {
		if showsMore {
			VStack(alignment: .leading, spacing: 10) {
				TextField("A first message, or leave it empty", text: $message, axis: .vertical)
					.textFieldStyle(.plain)
					.font(.system(size: 14))
					.lineLimit(2...6)
					.focused($focus, equals: .message)
					.padding(10)
					.background(Color.raised.opacity(0.6), in: .rect(cornerRadius: 8, style: .continuous))
				if let sessions = recent.value?.sessions, !sessions.isEmpty {
					Heading("Or go on with")
					ForEach(sessions.prefix(5), id: \.sessionId) { saved in
						Button { resume(saved) } label: {
							HStack(spacing: 10) {
								if let agent = saved.agent { AgentSign(agent: agent, size: 16) }
								Text(saved.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ink).lineLimit(1)
								Text(name(saved.cwd)).font(.system(size: 12)).foregroundStyle(Color.faint)
								Spacer(minLength: 0)
								if starting == saved.sessionId { ProgressView().controlSize(.small) } else { Elapsed(since: saved.at).font(.system(size: 11.5)).foregroundStyle(Color.faint) }
							}
							.frame(height: 26)
							.contentShape(.rect)
						}
						.buttonStyle(.plain)
						.disabled(starting != nil)
					}
				}
			}
			.padding(.horizontal, 16)
			.padding(.bottom, 12)
		} else {
			Button { showsMore = true } label: {
				Label("A first message, or a conversation to go on with", systemImage: "chevron.right")
					.font(.system(size: 12))
					.foregroundStyle(Color.quiet)
			}
			.buttonStyle(.plain)
			.padding(.horizontal, 16)
			.padding(.bottom, 10)
		}
	}

	// MARK: What it does

	private func begin() {
		kind = asked.kind
		path = asked.folder ?? here.map { remote?.short($0) ?? $0 } ?? ""
		// A folder it was asked with is the user's own: the computer's folders for it show.
		isTyped = asked.folder != nil
		focus = .kind
	}

	/// The folder of what is open: its session's, or its terminal's.
	private var here: String? {
		guard let computer, let item = workspace.focused?.item, item.computer == computer.id else { return nil }
		return computer.session(for: item)?.project ?? computer.terminal(for: item)?.cwd
	}

	private func flip() -> KeyPress.Result {
		kind = kind == .session ? .terminal : .session
		return .handled
	}

	private func move(_ step: Int, _ count: Int) -> KeyPress.Result {
		guard count > 0 else { return .ignored }
		chosen = max(0, min(count - 1, (chosen ?? -1) + step))
		return .handled
	}

	/// Into the chosen folder: the field takes it, and the computer lists what is in it.
	private func goIn(_ rows: [String]) -> KeyPress.Result {
		guard let chosen, rows.indices.contains(chosen) else { return .ignored }
		path = (remote?.short(rows[chosen]) ?? rows[chosen]) + "/"
		return .handled
	}

	/// What the user typed: the list follows it, and `..` goes up a folder.
	private func typedUp(_ now: String) {
		if now != (asked.folder ?? here.map { remote?.short($0) ?? $0 } ?? "") { isTyped = true }
		guard now.hasSuffix("/..") else { return }
		let above = now.dropLast(3).split(separator: "/", omittingEmptySubsequences: false).dropLast().joined(separator: "/")
		path = above.isEmpty ? "/" : above + "/"
	}

	private func find() async {
		guard isTyped, findsFolders, let remote else { return }
		do {
			try await Task.sleep(for: .milliseconds(60))
			found = try await remote.ask(.folders(path), for: Folders.self).folders
			chosen = found.isEmpty ? nil : 0
		} catch is CancellationError {
		} catch {
			found = []
			chosen = nil
		}
	}

	/// A typed path as the computer has it: `~` is its home.
	private func whole(_ typed: String) -> String {
		let trimmed = typed.count > 1 && typed.hasSuffix("/") ? String(typed.dropLast()) : typed
		guard trimmed == "~" || trimmed.hasPrefix("~/"), let home = remote?.home else { return trimmed }
		return home + trimmed.dropFirst()
	}

	private func name(_ folder: String) -> String { folder.split(separator: "/").last.map(String.init) ?? folder }

	private func close() -> KeyPress.Result {
		workspace.creating = nil
		return .handled
	}

	/// In the chosen folder, or the one typed.
	private func start(_ rows: [String]) {
		let folder = chosen.flatMap { rows.indices.contains($0) ? rows[$0] : nil } ?? whole(path)
		guard !folder.isEmpty, starting == nil else { return }
		switch kind {
		case .terminal: open { remote in
				let started = try await remote.ask(.startTerminal(in: folder), for: StartedTerminal.self)
				return .terminal(computer: asked.computer, id: started.terminal.id)
			}
		case .session: open { remote in try await session(.start(in: folder, as: agent), in: remote, saying: message) }
		}
	}

	/// A session in a folder used most, or its last conversation there; the message written goes to a new one.
	private func go(_ start: QuickStart, continues: Bool) {
		guard starting == nil else { return }
		if continues {
			guard let id = start.sessionId else {
				problem = "\(start.name) has no conversation to go on with on \(computer?.name ?? "this computer")."
				return
			}
			open(as: id) { remote in try await session(.start(in: start.cwd, resuming: id), in: remote, saying: "") }
		} else {
			open(as: start.cwd) { remote in try await session(.start(in: start.cwd, as: agent), in: remote, saying: message) }
		}
	}

	private func resume(_ saved: RecentWork.Saved) {
		guard starting == nil else { return }
		open(as: saved.sessionId) { remote in try await session(.start(in: saved.cwd, resuming: saved.sessionId), in: remote, saying: "") }
	}

	/// Starts it, and opens it where the panel was asked for, if that part still shows what it showed then. One closed
	/// meanwhile is not opened: it waits in the list.
	private func open(as id: String = "new", _ make: @escaping (Remote) async throws -> Item) {
		guard let computer else { return }
		let (part, shown) = (workspace.focus, workspace.focused?.item)
		starting = id
		problem = nil
		Task {
			defer { starting = nil }
			do {
				let item = try await make(computer.remote)
				guard workspace.creating == asked, desk.computer(asked.computer) === computer else { return }
				workspace.creating = nil
				workspace.open(item, in: part, replacing: shown)
			} catch { problem = error.localizedDescription }
		}
	}

	/// A session shows in the list once it can be opened; its first message goes then.
	private func session(_ request: HubRequest, in remote: Remote, saying first: String) async throws -> Item {
		let pid = try await remote.ask(request, for: Started.self).pid
		for _ in 0..<100 {
			if let row = remote.sessions.first(where: { $0.pid == pid && $0.controllable }) {
				if !first.allSatisfy(\.isWhitespace) { remote.session(pid).send(first) }
				return .session(computer: asked.computer, conversation: row.sessionId, pid: pid)
			}
			try await Task.sleep(for: .milliseconds(200))
		}
		throw LinkError.refused("The session started, but it is not ready yet. Look for it in the list.")
	}
}
