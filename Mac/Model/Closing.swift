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
		let mark = Mark()
		/// Where its Undo is registered.
		weak var undo: UndoManager?

		/// It is the same as this, on the same computer.
		func isSame(as other: What) -> Bool {
			switch (what, other) {
			case (.session(let pid, let id, _, _), .session(let otherPid, let otherId, _, _)): pid == otherPid && id == otherId
			case (.terminal(let terminal), .terminal(let other)): terminal.id == other.id
			default: false
			}
		}
	}

	/// Exactly what was on the row when it was closed: only that ends, and only if it is still that when the time is over.
	enum What {
		/// The process and the conversation in it.
		case session(pid: Int, sessionId: String, title: String, cwd: String)
		/// The window with the panes it had, each with its process: the computer closes exactly those.
		case terminal(Terminal)
	}

	/// What Edit > Undo undoes for one close, and only for it: it is let go once that close is undone or over.
	final class Mark {}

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
	/// Sent to the computer and not answered yet: a second close of the same is refused meanwhile too.
	private var ending: [Pending] = []
	private(set) var ended: [Ended] = []
	/// Why the last end, or a resume, did not come about, until it is read.
	var problem: String?
	@ObservationIgnored private var timers: [UUID: Task<Void, Never>] = [:]

	/// Takes it off the sidebar now, and ends it on the computer once the time to undo is over: exactly the process and
	/// conversation, or the window and its panes, that the row showed.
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
			// Without its conversation, the computer could only be told a process, which can run another by then.
			guard let sessionId = session.sessionId else {
				problem = "\(entry.name) cannot be ended from here yet: it has no conversation. End it in its terminal."
				return
			}
			what = .session(pid: session.pid, sessionId: sessionId, title: session.label.name, cwd: session.project)
			busy = session.status == .working
		case .terminal(let terminal):
			what = .terminal(terminal)
			busy = terminal.command != nil
		}
		// Once is enough: a second close of the same would end it twice, and Undo one of them only.
		guard !(pending + ending).contains(where: { $0.computer === computer && $0.isSame(as: what) }) else { return }
		let closed = Pending(
			computer: computer, item: entry.item, name: entry.name, wasBusy: busy, what: what,
			until: .now + .seconds(busy ? Self.seconds.busy : Self.seconds.quiet), connection: computer.remote.connections, undo: undo)
		pending.append(closed)
		computer.hidden.insert(entry.item)
		let id = closed.id
		undo?.registerUndo(withTarget: closed.mark) { [weak self] _ in MainActor.assumeIsolated { self?.undo(id) } }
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
		forget(closed)
	}

	/// Its Undo goes from Edit: ⌘Z then undoes the close before it.
	private func forget(_ closed: Pending) {
		closed.undo?.removeAllActions(withTarget: closed.mark)
	}

	/// The app ends: nothing that could still be undone goes out.
	func cancelAll() {
		for id in pending.map(\.id) { undo(id) }
	}

	func isClosing(_ item: Item) -> Bool { pending.contains { $0.item == item } }

	/// What was closed is still exactly that on the computer, as its list tells it now.
	private func isStill(_ closed: Pending) -> Bool {
		let remote = closed.computer.remote
		switch closed.what {
		case .session(let pid, let sessionId, _, _):
			return remote.sessions.contains { $0.pid == pid && $0.sessionId == sessionId }
		case .terminal(let terminal):
			guard let now = remote.terminals.first(where: { $0.id == terminal.id }) else { return false }
			return Set(now.panes.map(\.named)) == Set(terminal.panes.map(\.named))
		}
	}

	private func end(_ id: UUID) async {
		guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
		let closed = pending.remove(at: index)
		timers[id] = nil
		forget(closed)
		ending.append(closed)
		defer {
			ending.removeAll { $0.id == closed.id }
			closed.computer.hidden.remove(closed.item)
		}
		let remote = closed.computer.remote
		guard remote.isCurrent, remote.connections == closed.connection, isStill(closed) else {
			problem = "\(closed.name) has changed meanwhile and was left running."
			return
		}
		do {
			switch closed.what {
			case .session(let pid, let sessionId, let title, let cwd):
				// The computer checks it too: that process, while it shows that conversation.
				_ = try await remote.ask(.end(pid, showing: sessionId))
				ended = [Ended(computer: closed.computer.id, sessionId: sessionId, title: title, cwd: cwd)] + ended.filter { $0.sessionId != sessionId }.prefix(9)
			case .terminal(let terminal):
				// Only with exactly its panes, each with its process: the computer compares them in the same tmux command.
				_ = try await remote.ask(.close(terminal.id, panes: terminal.panes))
			}
		} catch {
			problem = "\(closed.name) was not closed: \(error.localizedDescription)"
		}
	}
}
