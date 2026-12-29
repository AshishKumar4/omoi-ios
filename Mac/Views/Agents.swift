import OmpKit
import OmpRpc
import SwiftUI

/// The agents of a session: each with its face, task and state at the left, and what the chosen one wrote and did.
struct AgentsSheet: View {
	let session: Session
	@State private var chosen: String?
	@Environment(\.dismiss) private var dismiss

	init(session: Session, first: String?) {
		self.session = session
		_chosen = State(initialValue: first ?? session.status.agents?.first?.id)
	}

	var body: some View {
		let agents = session.status.agents ?? []
		HStack(spacing: 0) {
			ScrollView {
				VStack(alignment: .leading, spacing: 4) {
					ForEach(agents, id: \.id) { agent in
						AgentLine(agent: agent, isChosen: agent.id == chosen).onTapGesture { chosen = agent.id }
					}
				}
				.padding(10)
			}
			.frame(width: 260)
			.background(Color.card)
			Group {
				if let chosen { AgentTranscript(session: session, id: chosen).id(chosen) } else {
					Text("No agents yet. They show here as the session starts them.").font(.system(size: 13)).foregroundStyle(Color.quiet)
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
			.background(Color.page)
		}
		.frame(minWidth: 860, minHeight: 560)
		.overlay(alignment: .topTrailing) {
			Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.faint).padding(12).keyboardShortcut(.cancelAction)
		}
	}
}

private struct AgentLine: View {
	let agent: Wire.FollowAgent
	let isChosen: Bool

	var body: some View {
		let color = Color.own(agent.id)
		HStack(alignment: .top, spacing: 9) {
			Face(name: agent.id, isWorking: agent.isRunning, size: 26)
			VStack(alignment: .leading, spacing: 2) {
				HStack {
					Text(agent.id).font(.system(size: 13, weight: .semibold)).foregroundStyle(color).lineLimit(1)
					Spacer(minLength: 4)
					if agent.isRunning, let started = agent.startedAt { Elapsed(since: started).font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.faint) } else {
						Image(systemName: agent.status == .completed ? "checkmark.circle.fill" : "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(agent.status == .completed ? Color.good : .bad)
					}
				}
				Text(agent.isRunning ? agent.doing ?? agent.task ?? "" : agent.task ?? "").font(.system(size: 12)).foregroundStyle(Color.quiet).lineLimit(2)
			}
		}
		.padding(8)
		.background(isChosen ? color.opacity(0.16) : .clear, in: .rect(cornerRadius: 8, style: .continuous))
		.contentShape(.rect)
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
	}
}

/// What one agent wrote and did, in the rows of a conversation; followed while it runs, and it can be steered.
private struct AgentTranscript: View {
	let session: Session
	let id: String
	@State private var entries: [Entry] = []
	@State private var read = 0
	@State private var closed: Set<String> = []
	@State private var message = ""
	@State private var problem: String?

	private var agent: Wire.FollowAgent? { session.status.agents?.first { $0.id == id } }
	private var isRunning: Bool { agent?.isRunning ?? false }

	var body: some View {
		let turns = Turn.turns(of: entries)
		let rows = Row.rows(of: turns, isWorking: isRunning) { !closed.contains($0.id) }
		let context = RowContext(whole: { [session] in try await session.whole($0) }, toggle: { turn in _ = closed.remove(turn.id) ?? closed.insert(turn.id).memberAfterInsert })
		VStack(spacing: 0) {
			ScrollView {
				VStack(alignment: .leading, spacing: 13) {
					if let task = agent?.task { Text(task).font(.system(size: 13)).foregroundStyle(Color.quiet) }
					ForEach(rows) { RowView(row: $0, context: context) }
					if isRunning { Shimmer { Text(agent?.doing ?? "Working").font(.system(size: 13)) } }
					if let problem, entries.isEmpty { Text(problem).font(.system(size: 13)).foregroundStyle(Color.quiet) }
				}
				.padding(24)
				.frame(maxWidth: .infinity, alignment: .leading)
			}
			.defaultScrollAnchor(.bottom)
			if isRunning {
				HStack(spacing: 10) {
					TextField("Message \(id)", text: $message).textFieldStyle(.plain).onSubmit(steer)
					Button("Stop", systemImage: "stop.fill") { run(Wire.Command.CancelSubagent(subagentId: id)) }.labelStyle(.iconOnly).foregroundStyle(Color.bad).buttonStyle(.plain)
				}
				.font(.system(size: 13.5))
				.padding(12)
				.background(Color.card, in: .rect(cornerRadius: 10))
				.padding(14)
			}
		}
		.readsTexts(in: "\(session.sessionId ?? "\(session.pid)")/\(id)") { Recipient(source: "what \(id) wrote", send: session.sendsHere) }
		.task {
			// Its transcript is read from where it was left, every two seconds while it runs.
			repeat {
				do {
					let page = try await session.transcript(of: id, from: read)
					if page.reset { entries = [] }
					entries += page.entries
					read = page.next
					problem = entries.isEmpty ? "Nothing yet" : nil
				} catch { problem = error.localizedDescription }
				try? await Task.sleep(for: .seconds(2))
			} while !Task.isCancelled && isRunning
		}
	}

	private func steer() {
		let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !text.isEmpty else { return }
		message = ""
		run(Wire.Command.SteerSubagent(subagentId: id, message: text))
	}

	private func run(_ command: some WireCommand) {
		Task { do { _ = try await session.run(command) } catch { problem = error.localizedDescription } }
	}
}
