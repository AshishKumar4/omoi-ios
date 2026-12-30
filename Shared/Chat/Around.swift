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
	/// The sides where more of the row is out of sight: they fade out.
	@State private var hidden = Sides()

	private struct Sides: Equatable {
		var leading = false
		var trailing = false
	}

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
			ForEach(Array((status.steering ?? []).enumerated()), id: \.offset) { _, text in queued(text, .steering, "Next") }
			ForEach(Array((status.followUp ?? []).enumerated()), id: \.offset) { _, text in queued(text, .followUp, "After this") }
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
				.onScrollGeometryChange(for: Sides.self) { space in
					Sides(leading: space.contentOffset.x > 1, trailing: space.contentOffset.x + space.containerSize.width < space.contentSize.width - 1)
				} action: { _, sides in hidden = sides }
				.mask {
					HStack(spacing: 0) {
						LinearGradient(colors: [hidden.leading ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing).frame(width: 24)
						Color.black
						LinearGradient(colors: [.black, hidden.trailing ? .clear : .black], startPoint: .leading, endPoint: .trailing).frame(width: 24)
					}
				}
			}
		}
		.animation(.reveal, value: agents.count)
	}

	private func chip(_ label: String, _ action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
		Button(action: action) { HStack(spacing: 8) { content() }.padding(.horizontal, 12).frame(height: 36).glassEffect(.regular.tint(.page.opacity(0.6)).interactive(), in: .capsule) }
			.buttonStyle(.plain)
			.accessibilityLabel(label)
	}

	private func queued(_ text: String, _ queue: Wire.QueuedMessageQueue, _ label: String) -> some View {
		HStack(spacing: 9) {
			Tag(text: label, icon: "text.append", color: .accent)
			Text(text).font(.text(14)).lineLimit(1)
			Spacer(minLength: 4)
			Button("Take back", systemImage: "xmark.circle.fill") { Task { _ = try? await session.run(Wire.Command.RemoveQueuedMessage(message: text, queue: queue)) } }
				.labelStyle(.iconOnly).foregroundStyle(Color.faint).buttonStyle(.plain)
		}
		.padding(.horizontal, 12)
		.frame(height: 40)
		.glassEffect(.regular.tint(.page.opacity(0.6)), in: .rect(cornerRadius: 15))
	}
}

struct RetryBanner: View {
	let retry: Wire.FollowRetry

	var body: some View {
		HStack(spacing: 10) {
			IconTile(icon: "arrow.clockwise", color: .attention, isRunning: true)
			VStack(alignment: .leading, spacing: 1) {
				TimelineView(.periodic(from: .now, by: 1)) { context in
					let left = max(0, Int(retry.at / 1000 - context.date.timeIntervalSince1970))
					Text(left > 0 ? "Trying again in \(Clock.span(left))" : "Trying again").font(.text(14, .semibold))
				}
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
