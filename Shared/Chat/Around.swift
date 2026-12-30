import OmpKit
import OmpRpc
import SwiftUI

/// What a conversation opens beside itself.
enum ChatPlace: Hashable, Identifiable {
	case controls, question, changes, todos
	/// The question of another session.
	case other(Int)
	case agents(String?)
	var id: Self { self }
}

extension Session {
	/// Sends to the conversation it shows now, and to no other that its terminal may open later.
	var sendsHere: @MainActor (String) async throws -> Void {
		let conversation = sessionId
		return { [self] text in
			guard sessionId == conversation else { throw LinkError.refused("Its terminal shows another conversation now. Your comments are kept with this one.") }
			send(text)
		}
	}
}

/// What is being written or sent, and the hand that feels it.
struct LiveTail: View {
	let session: Session
	let isAtEnd: Bool

	private var said: Int { (session.reply?.blocks.last { $0.kind == .text }?.text.count ?? 0) / 28 }
	/// The model was asked and has not begun to answer.
	private var isWaiting: Bool {
		guard session.status.working == true, session.reply?.blocks.isEmpty != false else { return false }
		return session.turns.last?.steps.last.map { $0.result != nil } ?? true
	}

	var body: some View {
		if let reply = session.reply { LiveReply(reply: reply) }
		if session.status.compacting == true { Shimmer { Label("Compacting the context", systemImage: "arrow.down.right.and.arrow.up.left").font(.text(14, .medium)) } } else if isWaiting {
			Shimmer { Label("Thinking", systemImage: "sparkles").font(.text(14, .medium)).foregroundStyle(Color.of(.magenta2)) }
		}
		ForEach(session.notices.suffix(1)) { notice in
			Label(notice.text, systemImage: notice.isProblem ? "exclamationmark.triangle.fill" : "info.circle.fill").font(.text(13.5)).foregroundStyle(notice.isProblem ? Color.attention : .quiet).lineLimit(3)
		}
		ForEach(session.outbox) { PendingView(message: $0, session: session) }
		Color.clear.frame(height: 0)
			// A tap in the hand with every few words.
			.sensoryFeedback(trigger: said) { before, now in now > before && isAtEnd ? .impact(flexibility: .soft, intensity: 0.35) : nil }
	}
}

/// What goes on beside the conversation, a thumb away: agents, todos, changes, and messages that wait their turn.
struct Dock: View {
	let session: Session
	let show: (ChatPlace) -> Void

	var body: some View {
		let status = session.status
		let all = status.agents ?? []
		let working = all.filter(\.isRunning)
		#if os(macOS)
			let agents = working + all.filter { !$0.isRunning }
		#else
			// While some work, they are in the island.
			let agents = working.isEmpty ? all : []
		#endif
		let tasks = (status.todos ?? []).flatMap(\.tasks)
		let done = tasks.count { $0.status == .completed || $0.status == .abandoned }
		let changes = session.turns.last?.steps.flatMap { $0.facts.changes ?? [] } ?? []
		VStack(spacing: 7) {
			if let retry = status.retry { RetryBanner(retry: retry) }
			// Every message in line once, in order, by its number where it has one: a row and its field stay with their message.
			ForEach(WaitingLine.Line.all(in: status, numbered: session.canEditWaiting || session.canRemoveWaiting)) { WaitingLine(line: $0, session: session) }
			if !agents.isEmpty || done < tasks.count || !changes.isEmpty {
				ScrollView(.horizontal) {
					HStack(spacing: 7) {
						if !agents.isEmpty {
							let done = all.count - working.count
							chip(working.isEmpty ? "\(done) agents finished" : "\(working.count) agents working, \(done) finished") { show(.agents(nil)) } content: {
								HStack(spacing: -7) { ForEach(agents.prefix(5), id: \.id) { Face(name: $0.id, size: 23).background(Color.page, in: .rect(cornerRadius: 8)) } }
								if !working.isEmpty { Text("\(working.count) working").font(.text(13, .semibold)).foregroundStyle(.alive) }
								if done > 0 { Text(working.isEmpty ? "done" : "\(done) done").font(.text(13)).foregroundStyle(Color.quiet) }
							}
						}
						if done < tasks.count {
							chip("\(done) of \(tasks.count) todos done") { show(.todos) } content: {
								Ring(left: Double(done) / Double(tasks.count) * 100, width: 3, isPlain: true).frame(width: 18, height: 18)
								Text("\(done)/\(tasks.count)").font(.mono(12.5, .bold))
								if let now = tasks.first(where: { $0.status == .inProgress })?.content { Text(now).font(.text(13)).foregroundStyle(Color.quiet).frame(maxWidth: 210, alignment: .leading).lineLimit(1) }
							}
						}
						if !changes.isEmpty {
							chip("Changes") { show(.changes) } content: {
								Image(systemName: Step.Kind.edit.icon).font(.system(size: 12, weight: .bold)).foregroundStyle(Step.Kind.edit.color)
								Delta(added: changes.reduce(0) { $0 + $1.added }, removed: changes.reduce(0) { $0 + $1.removed })
							}
						}
					}
					.fixedSize(horizontal: true, vertical: false)
				}
				// No scroller, also where the system shows them always: a trackpad, a wheel or a drag moves the row.
				.scrollIndicators(.never)
				.fadesAtSide()
			}
		}
		.animation(.reveal, value: agents.count)
	}

	private func chip(_ label: String, _ action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
		Button(action: action) { HStack(spacing: 8) { content() }.padding(.horizontal, 12).frame(height: 36).glassEffect(.regular.tint(.page.opacity(0.6)).interactive(), in: .capsule) }
			.buttonStyle(.plain)
			.accessibilityLabel(label)
	}
}

struct RetryBanner: View {
	let retry: Wire.FollowRetry

	var body: some View {
		HStack(spacing: 10) {
			IconTile(icon: "arrow.clockwise", color: .attention, isRunning: true)
			VStack(alignment: .leading, spacing: 1) {
				Ticking { [at = retry.at] now in
					let left = max(0, Int(at / 1000 - now.timeIntervalSince1970))
					return left > 0 ? "Trying again in \(Clock.span(left))" : "Trying again"
				}
				.font(.text(14, .semibold))
				Text(retry.error).font(.text(12.5)).foregroundStyle(Color.quiet).lineLimit(1)
			}
			Spacer(minLength: 0)
			Text("\(retry.attempt)/\(retry.of)").font(.mono(12, .semibold)).foregroundStyle(Color.attention)
		}
		.padding(10)
		.glassEffect(.regular.tint(.page.opacity(0.7)), in: .rect(cornerRadius: 17))
	}
}

/// Every file the loaded part of the conversation changed, the newest first.
struct ChangesSheet: View {
	let session: Session

	var body: some View {
		let changes = Array(session.turns.flatMap(\.steps).flatMap { $0.facts.changes ?? [] }.reversed())
		let files = Set(changes.compactMap(\.path)).count
		SheetPage(title: "Changes", note: "\(files) file\(files == 1 ? "" : "s")") {
			LazyVStack(alignment: .leading, spacing: 22) { ForEach(Array(changes.enumerated()), id: \.offset) { _, change in FileChange(change: change, limit: nil) } }
		}
	}
}

struct TodosSheet: View {
	let session: Session

	var body: some View {
		let phases = session.status.todos ?? []
		let tasks = phases.flatMap(\.tasks)
		let done = tasks.count { $0.status == .completed || $0.status == .abandoned }
		SheetPage(title: "To-dos", note: "\(done) of \(tasks.count) done") {
			TodoBar(done: done, all: tasks.count)
			ForEach(Array(phases.enumerated()), id: \.offset) { _, phase in
				VStack(alignment: .leading, spacing: 12) {
					Heading(phase.name)
					ForEach(Array(phase.tasks.enumerated()), id: \.offset) { _, task in TodoLine(text: task.content, status: task.status) }
				}
			}
		}
	}
}

/// A message in the PC's line, a thumb away. One this app sent can be changed in its place before the agent reads it
/// (CONTRACT 3e): a double click or Edit in its menu make it a field with its whole text, which the app has by its number.
/// Another client's, or one typed at the terminal, shows by its label only.
struct WaitingLine: View {
	/// A line as the PC tells it: `waiting` with numbers, or an older PC's two lines of whole texts.
	struct Line: Identifiable {
		let id: String
		/// The whole text in an older PC's lines, a label of the first line where it tells `waiting`.
		let text: String
		let queue: Wire.QueuedMessageQueue
		/// Its number, where it has one.
		let submission: String?

		var label: String { queue == .steering ? "Next" : "After this" }

		/// The numbered line where the session can change a message in it; else the two lines of whole texts, as an older
		/// PC tells them.
		static func all(in status: Wire.FollowStatus, numbered: Bool) -> [Line] {
			if numbered, let waiting = status.waiting {
				return waiting.enumerated().map { place, line in
					Line(id: line.submission ?? "\(place):\(line.text)", text: line.text, queue: line.kind == .steering ? .steering : .followUp, submission: line.submission)
				}
			}
			let steering = (status.steering ?? []).enumerated().map { Line(id: "steering \($0):\($1)", text: $1, queue: .steering, submission: nil) }
			return steering + (status.followUp ?? []).enumerated().map { Line(id: "followUp \($0):\($1)", text: $1, queue: .followUp, submission: nil) }
		}
	}

	let line: Line
	let session: Session
	@State private var edit = WaitingEdit()
	@Environment(\.keepsInField) private var keepsInField

	/// This app's, by its number.
	private var own: Pending? { line.submission.flatMap { number in session.outbox.first { $0.submission == number } } }
	private var canChange: Bool { line.submission.map { session.canEdit($0) } == true }
	/// A session that takes a message back by its number does so for one of this app's; an older one by its whole text,
	/// which a line of whole texts has, offered only where that text stands once in the line.
	private var whole: String? { line.submission == nil ? line.text : own?.text }
	private var canTakeBack: Bool {
		if session.canRemoveWaiting { return line.submission.map { session.canTakeBack($0) } == true }
		guard let whole else { return false }
		return ((session.status.steering ?? []) + (session.status.followUp ?? [])).count { $0 == whole } == 1
	}
	@State private var takenBack: String?

	var body: some View {
		VStack(alignment: .trailing, spacing: 6) {
			if edit.text != nil, let own {
				WaitingField(edit: edit) { edit.save(own.submission, from: own.text, in: session) }
			} else {
				HStack(spacing: 9) {
					Tag(text: line.label, icon: "text.append", color: .accent)
					Text(line.text).font(.text(14)).lineLimit(1)
					Spacer(minLength: 4)
					if canTakeBack {
						Button("Take back", systemImage: "xmark.circle.fill", action: takeBack).labelStyle(.iconOnly).foregroundStyle(Color.faint).buttonStyle(.plain)
					}
				}
				.padding(.horizontal, 12)
				.frame(height: 40)
				.glassEffect(.regular.tint(.page.opacity(0.6)), in: .rect(cornerRadius: 15))
				.contentShape(.rect)
				.onTapGesture(count: 2) { if canChange { change() } }
				.contextMenu {
					if canChange { Button("Edit", systemImage: "pencil", action: change) }
					if canTakeBack { Button("Take Back", systemImage: "xmark.circle", action: takeBack) }
				}
			}
			if let outcome = edit.outcome ?? takenBack { Text(outcome).font(.meta).foregroundStyle(Color.quiet) }
		}
		// The agent took it, or it went otherwise: a change not sent goes back to its message field.
		.onChange(of: canChange) { if !canChange { edit.left() } }
		.onDisappear { edit.left() }
	}

	private func change() {
		guard let own else { return }
		edit.begin(own.text, keep: keepsInField?())
	}

	/// By its number, its words come back to the field as a change that did not take (editsNotTaken); by its text, as
	/// before.
	private func takeBack() {
		if session.canRemoveWaiting, let submission = line.submission {
			Task {
				do {
					if try await !session.takeBack(submission) { takenBack = "The agent has it already." }
				} catch {
					takenBack = "Not taken back: \(error.localizedDescription)"
				}
			}
			return
		}
		guard let whole else { return }
		Task { _ = try? await session.run(Wire.Command.RemoveQueuedMessage(message: whole, queue: line.queue)) }
	}

}
