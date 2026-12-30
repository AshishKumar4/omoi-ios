import Foundation
import Observation
import OmpKit

/// Closing a session or a terminal is one act, with Undo in place of a question: the end goes to the computer only once
/// the time to undo is over. Quitting the app, or losing the connection, within that time cancels it; never the other
/// way round.
@MainActor @Observable final class Closing {
	/// What is closed and may still be undone.
	struct Pending: Identifiable {
		let id = UUID()
		let computer: Computer
		let item: Item
		let name: String
		/// The agent worked, or a program ran in the terminal: the bar says so, and stays longer.
		let wasBusy: Bool
		let what: What
		let until: ContinuousClock.Instant
		/// The connection it was closed under: one that broke meanwhile ends nothing.
		let connection: Int
	}

	enum What {
		case session(sessionId: String?, title: String, cwd: String)
		/// The window with the panes it had when it was closed: the computer closes exactly those.
		case terminal(Terminal)
	}

	/// A session ended here, to be resumed from Open Recent.
	struct Ended: Identifiable, Hashable {
		let computer: String
		let sessionId: String
		let title: String
		let cwd: String
		var id: String { "\(computer)/\(sessionId)" }
	}

	/// The time to undo, quiet and busy.
	static var seconds = (quiet: 6.0, busy: 10.0)

	private(set) var pending: [Pending] = []
	private(set) var ended: [Ended] = []
	/// Why the last end, or a resume, did not come about, until it is read.
	var problem: String?
	@ObservationIgnored private var timers: [UUID: Task<Void, Never>] = [:]

	/// Takes it off the sidebar now, and ends it on the computer once the time to undo is over.
	func close(_ entry: Lineup.Entry, undo: UndoManager?) {
		let computer = entry.computer
		guard computer.remote.isCurrent else {
			problem = "\(entry.name) was not closed: \(computer.name) is not reached now."
			return
		}
		let what: What
		let busy: Bool
		switch entry.kind {
		case .session(let session):
			what = .session(sessionId: session.sessionId, title: session.label.name, cwd: session.project)
			busy = session.status == .working
		case .terminal(let terminal):
			what = .terminal(terminal)
			busy = terminal.command != nil
		}
		let closed = Pending(
			computer: computer, item: entry.item, name: entry.name, wasBusy: busy, what: what,
			until: .now + .seconds(busy ? Self.seconds.busy : Self.seconds.quiet), connection: computer.remote.connections)
		pending.append(closed)
		computer.hidden.insert(entry.item)
		let id = closed.id
		undo?.registerUndo(withTarget: self) { closing in MainActor.assumeIsolated { closing.undo(id) } }
		undo?.setActionName("Close \(entry.name)")
		timers[id] = Task { [weak self] in
			try? await Task.sleep(until: closed.until)
			guard !Task.isCancelled else { return }
			await self?.end(id)
		}
	}

	/// It comes back as it was; nothing went to the computer.
	func undo(_ id: UUID) {
		guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
		let closed = pending.remove(at: index)
		timers.removeValue(forKey: id)?.cancel()
		closed.computer.hidden.remove(closed.item)
	}

	/// The app ends: nothing that could still be undone goes out.
	func cancelAll() {
		for id in pending.map(\.id) { undo(id) }
	}

	func isClosing(_ item: Item) -> Bool { pending.contains { $0.item == item } }

	private func end(_ id: UUID) async {
		guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
		let closed = pending.remove(at: index)
		timers[id] = nil
		defer { closed.computer.hidden.remove(closed.item) }
		let remote = closed.computer.remote
		guard remote.isCurrent, remote.connections == closed.connection else {
			problem = "\(closed.name) was not closed: the connection to \(closed.computer.name) broke meanwhile."
			return
		}
		do {
			switch closed.what {
			case .session(let sessionId, let title, let cwd):
				// The session as it is now: it can have moved to another process meanwhile.
				guard let session = closed.computer.session(for: closed.item) else { return }
				_ = try await remote.ask(.end(session.pid, showing: sessionId))
				if let sessionId {
					ended = [Ended(computer: closed.computer.id, sessionId: sessionId, title: title, cwd: cwd)] + ended.filter { $0.sessionId != sessionId }.prefix(9)
				}
			case .terminal(let terminal):
				_ = try await remote.ask(.close(terminal.id, panes: terminal.panes))
			}
		} catch {
			problem = "\(closed.name) was not closed: \(error.localizedDescription)"
		}
	}
}
