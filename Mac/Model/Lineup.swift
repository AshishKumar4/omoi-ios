import Foundation
import OmpKit

/// What the sidebar lists, in its order: what needs the user, what answered them, what works, what is ready, then the
/// terminals. Keys count through it in the same order.
@MainActor struct Lineup {
	struct Entry: Identifiable {
		enum Kind {
			case session(HubSession)
			case terminal(Terminal)
		}

		let computer: Computer
		let kind: Kind
		/// The row as the shared core made it: its sign, its quiet line, since when.
		let row: Listed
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
	var replied: [Entry] = []
	var working: [Entry] = []
	var ready: [Entry] = []
	var terminals: [Entry] = []

	var all: [Entry] { needsYou + replied + working + ready + terminals }

	/// The core's rows of these computers, by the computers, with the listings they were made of: the lineup is read by
	/// every view that shows or acts on the list, many times for each change of it, and the list changes with every
	/// status of a working session.
	private static var made: [[ObjectIdentifier]: (listings: [Listing], rows: [Listed])] = [:]

	/// The rows and their order are the shared core's, of all computers at once: section by section, computer by
	/// computer, the questions across them by how long they waited; a window with a session in it is that session.
	init(_ computers: [Computer]) {
		let (key, listings) = (computers.map(ObjectIdentifier.init), computers.map(\.remote.listing))
		let rows: [Listed]
		if let made = Self.made[key], made.listings == listings {
			rows = made.rows
		} else {
			rows = try! list(computers: listings)
			Self.made[key] = (listings, rows)
		}
		for row in rows {
			let computer = computers[Int(row.computer)]
			let kind: Entry.Kind? =
				if row.section == .terminals { computer.remote.terminal(of: row).map { .terminal($0) } } else { computer.remote.session(of: row).map { .session($0) } }
			guard let kind else { continue }
			let entry = Entry(computer: computer, kind: kind, row: row)
			switch row.section {
			case .asks: needsYou.append(entry)
			case .replied: replied.append(entry)
			case .working: working.append(entry)
			case .ready: ready.append(entry)
			case .terminals: terminals.append(entry)
			}
		}
		// What was closed and can still be undone is not listed.
		let shown = { (entry: Entry) in !entry.computer.hidden.contains { entry.matches($0) } }
		(needsYou, replied, working, ready, terminals) = (needsYou.filter(shown), replied.filter(shown), working.filter(shown), ready.filter(shown), terminals.filter(shown))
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
		case .terminal, .file, .folder: return nil
		}
	}

	func terminal(for item: Item) -> Terminal? {
		guard case .terminal(_, let id) = item else { return nil }
		return remote.terminals.first { $0.id == id }
	}

	/// The terminal a session runs in: the window with a pane on its terminal.
	func terminal(of session: HubSession) -> (terminal: Terminal, pane: Terminal.Pane)? { remote.terminal(of: session) }
}
