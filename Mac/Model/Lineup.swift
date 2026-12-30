import Foundation
import OmpKit

/// What the sidebar lists, in its order: what needs the user, what works, what is ready, then the terminals. Keys
/// count through it in the same order.
@MainActor struct Lineup {
	struct Entry: Identifiable {
		enum Kind {
			case session(HubSession)
			case terminal(Terminal)
		}

		let computer: Computer
		let kind: Kind
		var item: Item {
			switch kind {
			case .session(let session): .session(computer: computer.id, conversation: session.sessionId, pid: session.pid)
			case .terminal(let terminal): .terminal(computer: computer.id, id: terminal.id)
			}
		}

		var id: Item { item }

		/// What the tile, the color and the row call it.
		var name: String {
			switch kind {
			case .session(let session): session.label.name
			case .terminal(let terminal): terminal.title
			}
		}
	}

	var needsYou: [Entry] = []
	var working: [Entry] = []
	var ready: [Entry] = []
	var terminals: [Entry] = []

	var all: [Entry] { needsYou + working + ready + terminals }

	init(_ computers: [Computer]) {
		for computer in computers {
			let remote = computer.remote
			let sessions = remote.sessions
			let entry = { (session: HubSession) in Entry(computer: computer, kind: .session(session)) }
			needsYou += sessions.filter { $0.status == .asking }.sorted { $0.since < $1.since }.map(entry)
			needsYou += sessions.filter { $0.status != .asking && $0.problem != nil }.map(entry)
			working += sessions.filter { $0.status == .working && $0.problem == nil }.map(entry)
			ready += sessions.filter { $0.status == .idle && $0.problem == nil }
				.sorted { (remote.isNew($0) ? 0 : 1, -$0.since) < (remote.isNew($1) ? 0 : 1, -$1.since) }.map(entry)
			// A window with a session in it is listed as that session.
			let ttys = Set(sessions.compactMap(\.tty))
			terminals += remote.terminals.filter { !$0.panes.contains { ttys.contains($0.tty) } }.map { Entry(computer: computer, kind: .terminal($0)) }
		}
		// What was closed and can still be undone is not listed.
		let shown = { (entry: Entry) in !entry.computer.hidden.contains { entry.matches($0) } }
		(needsYou, working, ready, terminals) = (needsYou.filter(shown), working.filter(shown), ready.filter(shown), terminals.filter(shown))
	}

	/// The entry that shows in the sidebar as this item, also after its session moved to another process.
	func entry(for item: Item) -> Entry? { all.first { $0.matches(item) } }
}

extension Lineup.Entry {
	func matches(_ item: Item) -> Bool {
		switch (kind, item) {
		// A session with a conversation is that conversation, in whatever process it runs now: another conversation in its
		// old process is another session. One without is its process.
		case (.session(let session), .session(let id, let conversation, let pid)):
			guard id == computer.id else { return false }
			if let conversation { return session.sessionId == conversation }
			return session.pid == pid
		case (.terminal(let terminal), .terminal(let id, let terminalID)): return id == computer.id && terminal.id == terminalID
		default: return false
		}
	}
}

extension Computer {
	/// The session an item stands for now: the one with its conversation, or else the one in its process.
	/// Of an agent, the session it works for.
	func session(for item: Item) -> HubSession? {
		switch item {
		case .session(_, let conversation, let pid), .agent(_, let conversation, let pid, _):
			return remote.sessions.first { conversation != nil && $0.sessionId == conversation } ?? remote.sessions.first { $0.pid == pid }
		case .terminal: return nil
		}
	}

	func terminal(for item: Item) -> Terminal? {
		guard case .terminal(_, let id) = item else { return nil }
		return remote.terminals.first { $0.id == id }
	}

	/// The terminal a session runs in: the window with a pane on its terminal.
	func terminal(of session: HubSession) -> (terminal: Terminal, pane: Terminal.Pane)? { remote.terminal(of: session) }
}
