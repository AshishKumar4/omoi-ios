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

/// What is being written or sent, and the hand that feels it.
struct LiveTail: View {
	let session: Session
	let isAtEnd: Bool
	/// Another one with each change of what it reads: given the same session again, a view is not read anew until the
	/// change is told, and who measures it now would get the height of before.
	var version = 0

	private var said: Int { (session.reply?.blocks.last { $0.kind == .text }?.text.count ?? 0) / 28 }
	/// The model was asked and has not begun to answer.
	private var isWaiting: Bool { Self.isWaiting(in: session) }

	static func isWaiting(in session: Session) -> Bool {
		guard session.status.working == true, session.reply?.blocks.isEmpty != false else { return false }
		return session.turns.last?.awaitsResult != true
	}

	/// Below each of its parts, as between the rows.
	private static let gap: CGFloat = 13

	var body: some View {
		let isCompacting = session.status.compacting == true
		let sweeps = isCompacting || isWaiting
		VStack(alignment: .leading, spacing: 0) {
			Group { if let reply = session.reply { LiveReply(reply: reply) } }.padding(.bottom, Self.gap)
			// There all the while, and without height until it says something: an agent's steps turn it on and off.
			Shimmer(isOn: sweeps) {
				Label(isCompacting ? "Compacting the context" : "Thinking", systemImage: isCompacting ? "arrow.down.right.and.arrow.up.left" : "sparkles")
					.font(.text(14, .medium))
					.foregroundStyle(isCompacting ? AnyShapeStyle(.foreground) : AnyShapeStyle(Color.of(.magenta2)))
			}
			.frame(height: sweeps ? nil : 0, alignment: .top)
			.clipped()
			.padding(.bottom, sweeps ? Self.gap : 0)
			.accessibilityHidden(!sweeps)
			Group {
				ForEach(session.notices.suffix(1)) { notice in
					Label(notice.text, systemImage: notice.isProblem ? "exclamationmark.triangle.fill" : "info.circle.fill").font(.text(13.5)).foregroundStyle(notice.isProblem ? Color.attention : .quiet).lineLimit(3)
				}
				ForEach(session.outbox) { PendingView(message: $0, session: session) }
			}
			.padding(.bottom, Self.gap)
		}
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
		let changes = session.turns.last?.changes ?? []
		VStack(spacing: 7) {
			if let problem = status.problem { StoppedBanner(problem: problem) }
			if let retry = status.retry { RetryBanner(retry: retry) }
			// Every message in line once, in order, by its number where it has one: a row and its field stay with their message.
			// A message of this app's waits in its place in the conversation, where it is changed and taken back, and one the
			// conversation has waits no more; here are the others: another client's, or one typed at the terminal.
			ForEach(WaitingLine.Line.all(in: status, ours: session.shownNumbers)) { WaitingLine(line: $0, session: session) }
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
								Delta(added: changes.reduce(0) { $0 + Int($1.added) }, removed: changes.reduce(0) { $0 + Int($1.removed) })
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

/// Another agent's program does not run now, and why.
struct StoppedBanner: View {
	let problem: String

	var body: some View {
		HStack(alignment: .top, spacing: 10) {
			IconTile(icon: "exclamationmark.triangle.fill", color: .bad)
			VStack(alignment: .leading, spacing: 1) {
				Text("The agent is not running").font(.text(14, .semibold))
				Text(problem).font(.text(12.5)).foregroundStyle(Color.quiet).lineLimit(4).textSelection(.enabled)
			}
			Spacer(minLength: 0)
		}
		.padding(10)
		.glassEffect(.regular.tint(.page.opacity(0.7)), in: .rect(cornerRadius: 17))
		.accessibilityElement(children: .combine)
	}
}

struct RetryBanner: View {
	let retry: FollowRetry

	var body: some View {
		HStack(spacing: 10) {
			IconTile(icon: "arrow.clockwise", color: .attention, isRunning: true)
			VStack(alignment: .leading, spacing: 1) {
				Ticking(of: retry.at) { [at = retry.at] now in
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
		// Whole, with what changed in each: the turns count them only.
		let changes = Array(session.rows.flatMap(\.changes).reversed())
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

/// A message in the PC's line that is not this app's, a thumb away: another client's, or one typed at the terminal. A PC
/// that tells no numbers at all tells its line in whole texts and takes a message back by its whole text: offered where
/// that text stands once in the line. Where the PC tells numbers, nothing goes by text: another device may have changed
/// a message to the words of this one.
struct WaitingLine: View {
	struct Line: Identifiable {
		let id: String
		let text: String
		let queue: Wire.QueuedMessageQueue
		/// The message's whole text, as an older PC tells it; a numbered line has a label of its first line.
		let isWhole: Bool

		var label: String { queue == .steering ? "Next" : "After this" }

		/// The numbered line where the PC tells it, without this app's own (`ours`); else the two lines of whole texts.
		static func all(in status: FollowStatus, ours: Set<String>) -> [Line] {
			if let waiting = status.waiting {
				return waiting.enumerated().compactMap { place, line in
					guard line.submission.map({ !ours.contains($0) }) ?? true else { return nil }
					return Line(id: line.submission ?? "\(place):\(line.text)", text: line.text, queue: line.kind == .steering ? .steering : .followUp, isWhole: false)
				}
			}
			let steering = (status.steering ?? []).enumerated().map { Line(id: "steering \($0):\($1)", text: $1, queue: .steering, isWhole: true) }
			return steering + (status.followUp ?? []).enumerated().map { Line(id: "followUp \($0):\($1)", text: $1, queue: .followUp, isWhole: true) }
		}
	}

	let line: Line
	let session: Session

	private var canTakeBack: Bool {
		let status = session.status
		// A PC that changes or takes back by number tells its line by number, and no line when nothing waits.
		guard line.isWhole, !session.canEditWaiting, !session.canRemoveWaiting else { return false }
		return ((status.steering ?? []) + (status.followUp ?? [])).count { $0 == line.text } == 1
	}

	var body: some View {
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
		.contextMenu { if canTakeBack { Button("Take Back", systemImage: "xmark.circle", action: takeBack) } }
	}

	private func takeBack() { Task { _ = try? await session.run(Wire.Command.RemoveQueuedMessage(message: line.text, queue: line.queue)) } }
}
