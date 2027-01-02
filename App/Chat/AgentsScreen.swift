import OmpKit
import OmpRpc
import SwiftUI

/// The agents that work on the PC: those of the session on screen with what each one thinks and does, and which other
/// sessions have some.
struct AgentsScreen: View {
	let remote: Remote
	/// The session on screen.
	let session: Session?
	/// Opens the agents of another session.
	let go: (Int) -> Void
	@State private var path: [String]

	init(remote: Remote, session: Session?, first: String?, go: @escaping (Int) -> Void = { _ in }) {
		self.remote = remote
		self.session = session
		self.go = go
		_path = State(initialValue: first.map { [$0] } ?? [])
	}

	var body: some View {
		let agents = session?.status.agents ?? []
		let others = remote.sessions.filter { $0.pid != session?.pid && $0.runningAgents > 0 }.sorted { $0.runningAgents > $1.runningAgents }
		NavigationStack(path: $path) {
			SheetPage(title: "Agents", note: remote.runningAgents == 0 ? nil : "\(remote.runningAgents) working") {
				if agents.isEmpty, others.isEmpty { ContentUnavailableView("No agents", systemImage: Step.Kind.agent.icon, description: Text("They appear here as your sessions start them.")) }
				if !agents.isEmpty { VStack(spacing: 10) { ForEach(agents, id: \.id) { agent in NavigationLink(value: agent.id) { AgentCard(agent: agent) }.buttonStyle(PressDown()) } } }
				if !others.isEmpty {
					VStack(alignment: .leading, spacing: 10) {
						if session != nil { Heading("In other sessions") }
						ForEach(others) { other in Button { go(other.pid) } label: { SessionAgents(session: other) }.buttonStyle(PressDown()) }
					}
				}
			}
			.ownHead()
			.navigationDestination(for: String.self) { id in if let session { AgentTranscript(session: session, id: id).environment(\.pictures, PictureSource(remote: remote, session: session)) } }
			.animation(.snappy, value: agents)
		}
		.sheetLook()
	}
}

/// A session with agents at work: how many, and their faces.
private struct SessionAgents: View {
	let session: HubSession

	var body: some View {
		HStack(spacing: 12) {
			SessionSign(label: session.label, size: 40, agent: session.agent)
			VStack(alignment: .leading, spacing: 3) {
				Text(session.label.name).font(.text(16, .bold)).foregroundStyle(Color.ink).lineLimit(1)
				Text("\(session.runningAgents) working").font(.text(13.5)).foregroundStyle(Color.quiet)
			}
			Spacer(minLength: 0)
			HStack(spacing: -7) { ForEach((session.agents ?? []).prefix(5), id: \.id) { Face(name: $0.id, size: 24).background(Color.card, in: .rect(cornerRadius: 8)) } }
			Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.faint)
		}
		.padding(13)
		.surface(Color.own(session.label.name), radius: 20)
		.contentShape(.rect)
		.accessibilityElement(children: .combine)
	}
}

private struct AgentCard: View {
	let agent: FollowAgent

	var body: some View {
		let color = Color.own(agent.id)
		HStack(alignment: .top, spacing: 12) {
			Face(name: agent.id, isWorking: agent.isRunning, size: 42)
			VStack(alignment: .leading, spacing: 5) {
				HStack(spacing: 7) {
					Text(agent.id).font(.text(16, .bold)).foregroundStyle(color).lineLimit(1)
					Spacer(minLength: 0)
					if agent.isRunning, let started = agent.startedAt { Elapsed(since: started).font(.mono(12.5, .semibold)).foregroundStyle(color) } else {
						Image(systemName: agent.status == .completed ? "checkmark.circle.fill" : "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(agent.status == .completed ? Color.good : .bad)
						if let seconds = agent.seconds { Text(Clock.span(Int(seconds))).font(.mono(12.5)).foregroundStyle(Color.faint) }
					}
				}
				if let task = agent.task { Text(task).font(.text(14.5)).foregroundStyle(Color.ink).lineLimit(2) }
				if agent.isRunning, let doing = agent.doing {
					HStack(spacing: 7) {
						let kind = Step.Kind(tool: agent.tool ?? "")
						Image(systemName: kind.icon).font(.system(size: 11, weight: .bold)).foregroundStyle(kind.color)
						Shimmer { Text(doing).font(.text(13)).foregroundStyle(Color.ink).lineLimit(1) }
					}
				}
				Flow(spacing: 6) {
					Tag(text: agent.name, color: color)
					if let model = agent.model?.split(separator: "/").last { Tag(text: String(model), icon: "cpu") }
					if let tools = agent.tools { Tag(text: "\(tools)", icon: "hammer.fill") }
					if let used = agent.contextPercent { Tag(text: "\(used)%", icon: "circle.lefthalf.filled", color: used > 80 ? .attention : .quiet) }
					if let cost = agent.cost, cost >= 0.01 { Tag(text: cost.formatted(.currency(code: "USD"))) }
				}
				.padding(.top, 2)
			}
			.multilineTextAlignment(.leading)
		}
		.padding(13)
		.surface(agent.isRunning ? color : nil, radius: 20)
		.accessibilityElement(children: .combine)
	}
}

/// What an agent wrote and did, in the look of the conversation; followed while it runs.
private struct AgentTranscript: View {
	let session: Session
	let id: String
	@State private var rows: [Row] = []
	@State private var entries: [Entry] = []
	@State private var read = 0
	@State private var message = ""
	@State private var isSending = false
	@State private var isAtEnd = true
	@State private var jump = 0
	@State private var problem: String?
	@Environment(\.dismiss) private var dismiss

	private var agent: FollowAgent? { session.status.agents?.first { $0.id == id } }
	private var isRunning: Bool { agent?.isRunning ?? false }
	/// It can be written to, or stopped.
	private var isSteered: Bool { isRunning && session.status.directsAgents }
	private var isWritten: Bool { isRunning && session.status.answers(.steerAgents) }
	/// The comments on what it wrote go with the next message to it, and, once it reads nothing more, with that to its session.
	private var comments: Comments { Comments.of("\(session.commented)/\(id)") }

	var body: some View {
		GeometryReader { space in
			Timeline(
				rows: rows,
				context: RowContext(whole: { try await session.whole($0) }),
				top: 90, bottom: space.safeAreaInsets.bottom + (isSteered ? 64 : 12), hasMore: false, isAtEnd: $isAtEnd, jump: jump
			) { if isRunning { Shimmer { Text(agent?.doing ?? "Working").font(.text(14)).lineLimit(2) }.padding(.vertical, 6) } }
			.ignoresSafeArea()
			.fadesUnderEars(reach: 34)
		}
		.background { ZStack(alignment: .top) { Color.page; EllipticalGradient(colors: [.own(id).opacity(0.22), .clear], center: .top, endRadiusFraction: 0.9).frame(height: 360) }.ignoresSafeArea() }
		.overlay { if rows.isEmpty { if let problem { Text(problem).foregroundStyle(Color.quiet) } else { ProgressView() } } }
		.overlay(alignment: .top) { head }
		.overlay(alignment: .bottom) { if isSteered { steer } }
		// An agent that has finished reads nothing more; its session does.
		.readsTexts {
			isWritten ? Recipient(conversation: "\(session.commented)/\(id)", source: "your reply", canWrite: true, session: session)
				: Recipient(conversation: session.commented, source: "what \(id) wrote", canWrite: !session.hasEnded, session: session)
		}
		.onChange(of: isWritten, initial: true) { if !isWritten { comments.move(to: .of(session.commented), as: "what \(id) wrote") } }
		.onChange(of: isRunning) { rows = Row.rows(of: entries, isWorking: isRunning) }
		.ownHead()
		.task {
			repeat {
				do {
					let page = try await session.transcript(of: id, from: read)
					if page.reset { entries = [] }
					if page.reset || !page.entries.isEmpty {
						entries += page.entries
						rows = Row.rows(of: entries, isWorking: isRunning)
					}
					read = page.next
					problem = entries.isEmpty ? "Nothing yet" : nil
				} catch { problem = error.localizedDescription }
				try? await Task.sleep(for: .seconds(2))
			} while !Task.isCancelled && isRunning
		}
	}

	private var head: some View {
		HStack(spacing: 11) {
			Button("Back", systemImage: "chevron.left") { dismiss() }.labelStyle(.iconOnly).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.ink).frame(width: 40, height: 40).glassEffect(.regular.interactive(), in: .circle)
			HStack(spacing: 10) {
				Face(name: id, isWorking: isRunning, size: 30)
				VStack(alignment: .leading, spacing: 0) {
					Text(id).font(.text(15, .bold)).foregroundStyle(Color.own(id))
					Text(agent?.task ?? "").font(.text(12)).foregroundStyle(Color.quiet)
				}
				.lineLimit(1)
				Spacer(minLength: 0)
			}
			.padding(.horizontal, 10)
			.frame(height: 46)
			.glassEffect(.regular.tint(.page.opacity(0.6)), in: .capsule)
		}
		.padding(.horizontal, 14)
		.padding(.top, 24)
	}

	private var steer: some View {
		VStack(alignment: .leading, spacing: 4) {
			if !comments.all.isEmpty { CommentChips(comments: comments).padding(.top, 7) }
			line
		}
		.padding(.leading, 16)
		.padding(.trailing, 7)
		.glassEffect(.regular.tint(.page.opacity(0.7)), in: .rect(cornerRadius: 25))
		.padding(.horizontal, 12)
		.padding(.bottom, 6)
	}

	private var line: some View {
		HStack(spacing: 10) {
			if session.status.answers(.steerAgents) { TextField("Message \(id)", text: $message, axis: .vertical).lineLimit(1...4).font(.reading).padding(.vertical, 9) } else { Spacer(minLength: 0) }
			if message.allSatisfy(\.isWhitespace), comments.all.isEmpty {
				if session.status.answers(.stopAgents) { Button("Stop", systemImage: "stop.fill") { run(Wire.Command.CancelSubagent(subagentId: id)) }.labelStyle(.iconOnly).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.bad).frame(width: 36, height: 36).background(Color.bad.opacity(0.17), in: .circle) }
			} else {
				Button("Send", systemImage: "arrow.up", action: send)
				.labelStyle(.iconOnly).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.inverse).frame(width: 36, height: 36).background(Color.own(id), in: .circle)
				.disabled(isSending)
			}
		}
		.buttonStyle(.plain)
	}

	/// The comments stay until the agent has them.
	private func send() {
		let going = comments.all.map(\.id)
		let commented = comments.message(with: message)
		let said = commented ?? message
		message = ""
		jump += 1
		isSending = true
		Task {
			defer { isSending = false }
			do {
				_ = try await session.run(Wire.Command.SteerSubagent(subagentId: id, message: said))
				if commented != nil { comments.remove(going) }
			} catch { problem = error.localizedDescription }
		}
	}

	private func run(_ command: some WireCommand) {
		Task { do { _ = try await session.run(command) } catch { problem = error.localizedDescription } }
	}
}
