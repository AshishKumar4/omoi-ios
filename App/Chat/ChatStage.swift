import OmpKit
import OmpRpc
import SwiftUI

/// The conversation, from edge to edge. What frames it lives beside the island and above the message bar.
struct ChatStage: View {
	let remote: Remote
	let session: Session
	/// It opens with its agents.
	var startsWithAgents = false
	/// Opens another session in place of this one, or its agents.
	var go: (Int, _ agents: Bool) -> Void = { _, _ in }
	@Environment(\.dismiss) private var dismiss
	@State private var showing: Place?
	@State private var isAtEnd = true
	@State private var jump = 0
	@State private var footerHeight: CGFloat = 110
	@FocusState private var isWriting: Bool
	@State private var problem: String?

	enum Place: Hashable, Identifiable {
		case controls, question, changes, todos
		/// The question of another session.
		case other(Int)
		case agents(String?)
		var id: Self { self }
	}

	private var row: HubSession? { remote.sessions.first { $0.pid == session.pid } }
	private var isWorking: Bool { session.status.working == true }
	private var canWrite: Bool { !session.hasEnded && row?.controllable != false }
	/// What one talks about here: sessions, folders and models.
	private var names: Set<String> { Set(remote.sessions.flatMap { [$0.label.name, $0.folder, $0.model].compactMap(\.self) }) }
	/// The list knows the name of the window; the session knows its newest title first.
	private var label: OmpKit.Title { OmpKit.Title(session.status.title ?? row?.title, name: row?.name, folder: row?.folder ?? "Session") }

	var body: some View {
		GeometryReader { space in
			Conversation(session: session, clear: space.safeAreaInsets.bottom + footerHeight, isAtEnd: $isAtEnd, jump: jump, openAgent: { showing = .agents($0) })
				.readsTexts(in: session.sessionId ?? "\(session.pid)") { Recipient(source: "your reply", send: canWrite ? session.sendsHere : nil) }
				.ignoresSafeArea()
		}
			.background { backdrop }
			.overlay(alignment: .top) { band }
			.overlay(alignment: .top) { IslandWings(remote: remote, current: session.pid) { showing = .agents(nil) } }
			.overlay(alignment: .top) {
				AttentionBanner(remote: remote, current: session.pid) { item in
					switch item {
					case .question(let other): showing = .other(other.pid)
					case .asks(let other, _), .failed(let other, _): go(other.pid, false)
					case .signIn: break
					}
				}
			}
			.overlay { if session.turns.isEmpty { if session.isCurrent { fresh } else { ProgressView() } } }
			.overlay(alignment: .bottom) { footer.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 } }
			.onChange(of: session.outbox.count) { before, now in if now > before { jump += 1 } }
			.ownHead()
			// A conversation has the whole screen; the way back is at its top.
			.toolbarVisibility(.hidden, for: .tabBar)
			.statusBarHidden()
			.persistentSystemOverlays(.hidden)
			.sheet(item: $showing) { place in
				switch place {
				case .controls: ControlsSheet(remote: remote, session: session)
				case .agents(let first): AgentsScreen(remote: remote, session: session, first: first) { showing = nil; go($0, true) }
				case .question: QuestionSheet(remote: remote, pid: session.pid)
				case .other(let pid): QuestionSheet(remote: remote, pid: pid)
				case .changes: ChangesSheet(session: session)
				case .todos: TodosSheet(session: session)
				}
			}
			.task {
				guard startsWithAgents else { return }
				// Once the screen has come in: a sheet during that is lost.
				try? await Task.sleep(for: .seconds(0.45))
				showing = .agents(nil)
			}
			.onChange(of: row?.question?.id, initial: true) { _, question in if question != nil { showing = .question } }
			.alert("That did not work", isPresented: .constant(problem != nil), presenting: problem) { _ in Button("OK") { problem = nil } } message: { Text($0) }
	}

	/// The session's own color falls from the top, brighter while it works.
	private var backdrop: some View {
		ZStack(alignment: .top) {
			Color.page
			EllipticalGradient(colors: [.own(label.name).opacity(isWorking ? 0.3 : 0.15), .clear], center: .top, startRadiusFraction: 0, endRadiusFraction: 0.9).frame(height: 420)
				.animation(.easeInOut(duration: 1.2), value: isWorking)
		}
		.ignoresSafeArea()
	}

	private var fresh: some View {
		VStack(spacing: 14) {
			OmoiMark()
			Text("What should it do?").font(.text(22, .bold))
			Text(row?.folder ?? "").font(.mono(13)).foregroundStyle(Color.faint)
		}
	}

	private var band: some View {
		Ears(isWide: remote.runningAgents > 0) {
				HStack(spacing: 2) {
					EarButton(title: "All sessions", icon: "chevron.left") { dismiss() }.padding(.leading, -12)
					VStack(alignment: .leading, spacing: 0.5) {
						Text(label.name).font(.system(size: 15.5, weight: .bold)).foregroundStyle(Color.own(label.name)).lineLimit(1).minimumScaleFactor(0.75)
						Text(label.topic ?? row?.folder ?? "").font(.system(size: 11.5)).foregroundStyle(Color.quiet).lineLimit(1)
					}
				}
			} right: {
				Button { showing = .controls } label: {
					HStack(spacing: 8) {
						VStack(alignment: .trailing, spacing: 0.5) {
							Text(session.status.model?.name ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
							Text(remote.isLate ? "reconnecting" : session.status.thinkingLevel?.rawValue ?? "").font(.system(size: 11.5, weight: .medium)).foregroundStyle(remote.isLate ? Color.attention : .of(.magenta2))
						}
						let used = session.status.contextPercent ?? 0
						Ring(left: Double(100 - min(used, 100)), width: 3).frame(width: 23, height: 23)
					}
					.foregroundStyle(Color.ink)
					.earTouch(.trailing)
				}
				.buttonStyle(.plain)
				.accessibilityLabel("Session controls. \(100 - (session.status.contextPercent ?? 0)) percent of the context is free")
			}
		.ignoresSafeArea(edges: .top)
	}

	private var footer: some View {
		VStack(spacing: 8) {
			if session.hasEnded {
				Text("Not running on your PC. It goes on here once you resume it.").font(.meta).foregroundStyle(Color.quiet).padding(.bottom, 22)
			} else if row?.controllable == false {
				Dock(session: session) { showing = $0 }
				Label("Read only. Restart omp in this window to write to it from here.", systemImage: "eye").font(.text(13, .medium)).foregroundStyle(Color.quiet).padding(.horizontal, 14).frame(height: 40).glassEffect(.regular.tint(.page.opacity(0.6)), in: .capsule).padding(.bottom, 14)
			} else {
				Dock(session: session) { showing = $0 }
				if row?.question != nil { Button("Answer the question") { showing = .question }.buttonStyle(ProminentButton()) }
				Composer(session: session, names: names.sorted(), isWriting: $isWriting, stop: stop)
			}
		}
		.padding(.horizontal, isWriting ? 10 : 14)
		// The corners of the screen leave room beside the home indicator, which is hidden here.
		.padding(.bottom, isWriting ? 6 : -14)
		.background { BottomFade() }
		// Over the conversation: it must not take room, or it would push the end out of sight that hides it.
		.overlay(alignment: .top) {
			if !isAtEnd {
				Button { jump += 1 } label: {
					HStack(spacing: 7) {
						Image(systemName: "arrow.down").font(.system(size: 14, weight: .bold))
						if isWorking { Text("Live").font(.text(13.5, .bold)) }
					}
					.foregroundStyle(Color.accent).frame(minWidth: 40).padding(.horizontal, isWorking ? 14 : 0).frame(height: 40).glassEffect(.regular.interactive(), in: .capsule)
				}
				.buttonStyle(.plain)
				.accessibilityLabel("To the latest")
					.offset(y: -50)
					.transition(.scale.combined(with: .opacity))
			}
		}
		.animation(.smooth(duration: 0.2), value: isAtEnd)
	}

	private func stop() async {
		do { _ = try await session.run(Wire.Command.Abort()) } catch { problem = error.localizedDescription }
	}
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

/// The rows. Apart from what frames them, so that a new word redraws only the reply.
private struct Conversation: View {
	let session: Session
	/// Under the message bar, the keyboard included.
	let clear: CGFloat
	@Binding var isAtEnd: Bool
	let jump: Int
	let openAgent: (String) -> Void
	/// Turns that show their work when others do not, or the other way round.
	@State private var turned: Set<String> = []
	private let look = Look.shared

	private var isWorking: Bool { session.status.working == true }

	var body: some View {
		let context = RowContext(whole: { try await session.whole($0) }, toggle: { turn in _ = turned.remove(turn.id) ?? turned.insert(turn.id).memberAfterInsert }, openAgent: openAgent)
		Timeline(
			rows: Row.rows(of: session.turns, isWorking: isWorking, foldsAll: look.detail == .answers) { (look.detail == .everything) != turned.contains($0.id) }, context: context, top: Stage.top + 14, bottom: clear + 6, hasMore: session.hasMore,
			loadOlder: { try? await session.loadOlder() }, isAtEnd: $isAtEnd, jump: jump
		) { LiveTail(session: session, isAtEnd: isAtEnd) }
		.fadesUnderEars()
	}
}

/// What is being written or sent, and the hand that feels it.
private struct LiveTail: View {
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
private struct Dock: View {
	let session: Session
	let show: (ChatStage.Place) -> Void

	var body: some View {
		let status = session.status
		// While some work, they are in the island.
		let agents = (status.agents ?? []).contains(where: \.isRunning) ? [] : status.agents ?? []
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
							chip("\(agents.count) agents finished") { show(.agents(nil)) } content: {
								HStack(spacing: -7) { ForEach(agents.prefix(5), id: \.id) { Face(name: $0.id, size: 23).background(Color.page, in: .rect(cornerRadius: 8)) } }
								Text("done").font(.text(13)).foregroundStyle(Color.quiet)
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
				.scrollIndicators(.hidden)
				.scrollClipDisabled()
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

private struct RetryBanner: View {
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
private struct ChangesSheet: View {
	let session: Session

	var body: some View {
		let changes = Array(session.turns.flatMap(\.steps).flatMap { $0.facts.changes ?? [] }.reversed())
		let files = Set(changes.compactMap(\.path)).count
		SheetPage(title: "Changes", note: "\(files) file\(files == 1 ? "" : "s")") {
			LazyVStack(alignment: .leading, spacing: 22) { ForEach(Array(changes.enumerated()), id: \.offset) { _, change in FileChange(change: change, limit: nil) } }
		}
	}
}

private struct TodosSheet: View {
	let session: Session

	var body: some View {
		let phases = session.status.todos ?? []
		let tasks = phases.flatMap(\.tasks)
		let done = tasks.count { $0.status == .completed || $0.status == .abandoned }
		SheetPage(title: "Todos", note: "\(done) of \(tasks.count) done") {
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
