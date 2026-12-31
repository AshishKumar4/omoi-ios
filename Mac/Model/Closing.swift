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

		/// The session in the window, or none: one that began there meanwhile is not closed with it.
		let pid: Int64?
		/// To resume from Open Recent, once it ended.
		let resume: Ended?

		/// It is the same as this, on the same computer: a window by its id, whatever its panes run.
		func isSame(as other: What) -> Bool {
			switch (what, other) {
			case (.session(let pid, let id), .session(let otherPid, let otherId)): pid == otherPid && id == otherId
			case (.terminal(let id, _), .terminal(let other, _)): id == other
			default: false
			}
		}
	}

	/// Exactly what was drawn when it was closed, as the object that draws it tells, never as a list names it: only that
	/// ends, and only while the list says exactly that still lives.
	enum What: Hashable {
		/// The process and the conversation in it, as the `Session` on screen, or the sidebar's row, has them.
		case session(pid: Int, sessionId: String)
		/// The window and the panes its screens draw, each with its process: the computer closes exactly those.
		case terminal(id: String, panes: [Terminal.Pane.Named])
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

	/// A row of the sidebar: what the row itself shows.
	func close(_ entry: Lineup.Entry, undo: UndoManager?) {
		switch entry.kind {
		case .session(let session):
			// Without its conversation, the computer could only be told a process, which can run another by then.
			guard let sessionId = session.sessionId else {
				problem = "\(entry.name) cannot be ended from here yet: it has no conversation. End it in its terminal."
				return
			}
			close(.session(pid: session.pid, sessionId: sessionId), on: entry.computer, undo: undo)
		case .terminal(let terminal):
			close(.terminal(id: terminal.id, panes: terminal.panes.map(\.named)), on: entry.computer, undo: undo)
		}
	}

	/// Takes it off the sidebar now, and ends it on the computer once the time to undo is over: exactly that process and
	/// conversation, or that window with exactly those panes. The list is only asked whether exactly that still lives,
	/// and for its name.
	func close(_ what: What, on computer: Computer, undo: UndoManager?) {
		guard computer.remote.isCurrent else {
			problem = "Nothing was closed: \(computer.name) is not reached now."
			return
		}
		guard let entry = living(what, on: computer) else {
			problem = "It has changed meanwhile and was left running."
			return
		}
		let busy: Bool
		let resume: Ended?
		switch entry.kind {
		case .session(let session):
			busy = session.status == .working
			resume = session.sessionId.map { Ended(computer: computer.id, sessionId: $0, title: session.label.name, cwd: session.project) }
		case .terminal(let terminal):
			busy = terminal.command != nil
			resume = nil
		}
		// Once is enough: a second close of the same would end it twice, and Undo one of them only.
		guard !(pending + ending).contains(where: { $0.computer === computer && $0.isSame(as: what) }) else { return }
		let closed = Pending(
			computer: computer, item: entry.item, name: entry.name, wasBusy: busy, what: what,
			until: .now + .seconds(busy ? Self.seconds.busy : Self.seconds.quiet), connection: computer.remote.connections, undo: undo,
			pid: entry.row.pid, resume: resume)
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

	/// The row of exactly that, as the computer's list has it now; none when the list has something else there.
	private func living(_ what: What, on computer: Computer) -> Lineup.Entry? {
		let remote = computer.remote
		switch what {
		case .session(let pid, let sessionId):
			guard let session = remote.sessions.first(where: { $0.pid == pid && $0.sessionId == sessionId }), let row = remote.row(of: session) else { return nil }
			return Lineup.Entry(computer: computer, kind: .session(session), row: row)
		case .terminal(let id, let panes):
			// Every window has a row: its own, or that of the session in it.
			guard let terminal = remote.terminals.first(where: { $0.id == id && Set($0.panes.map(\.named)) == Set(panes) }), let row = remote.listed.first(where: { $0.window == id }) else { return nil }
			return Lineup.Entry(computer: computer, kind: .terminal(terminal), row: row)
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
		guard remote.isCurrent, remote.connections == closed.connection, let now = living(closed.what, on: closed.computer), now.row.pid == closed.pid else {
			problem = "\(closed.name) has changed meanwhile and was left running."
			return
		}
		do {
			switch closed.what {
			case .session(let pid, let sessionId):
				// The computer checks it too: that process, while it shows that conversation.
				_ = try await remote.ask(.end(pid, showing: sessionId))
			case .terminal(let id, let panes):
				_ = try await remote.ask(.close(id, panes: panes))
			}
			if let resume = closed.resume { ended = [resume] + ended.filter { $0.sessionId != resume.sessionId }.prefix(9) }
		} catch {
			problem = "\(closed.name) was not closed: \(error.localizedDescription)"
		}
	}
}
