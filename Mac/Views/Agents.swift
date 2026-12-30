import OmpKit
import OmpRpc
import SwiftUI

/// An agent in a part, as a session is: its face, name and how it stands, the task it was given, and what it wrote and
/// did. The list of a session's agents stands in the inspector; Back leads to what the part showed before.
struct AgentPane: View {
	let computer: Computer
	let pid: Int
	let agent: String
	@State private var session: Session?

	var body: some View {
		Group {
			if let session { AgentPage(computer: computer, session: session, id: agent) } else { Color.page }
		}
		.onAppear { session = computer.show(pid) }
		.onDisappear { if let session { computer.hide(session) } }
	}
}

private struct AgentPage: View {
	let computer: Computer
	let session: Session
	let id: String
	/// What the status told last: only the last ended agents stay in it, and one that leaves it keeps its page.
	@State private var known: Wire.FollowAgent?

	private var agent: Wire.FollowAgent? { session.status.agents?.first { $0.id == id } ?? known }

	var body: some View {
		VStack(spacing: 0) {
			HStack(alignment: .top, spacing: 10) {
				Face(name: id, isWorking: agent?.isRunning == true, size: 30)
				VStack(alignment: .leading, spacing: 2) {
					HStack(spacing: 8) {
						Text(id).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.own(id)).lineLimit(1).truncationMode(.middle)
						Text(state).font(.system(size: 12)).foregroundStyle(Color.quiet)
					}
					if let task = agent?.task { Text(task).font(.system(size: 12.5)).foregroundStyle(Color.quiet).lineLimit(3) }
				}
				Spacer(minLength: 0)
			}
			.padding(.horizontal, 20)
			.padding(.vertical, 12)
			Divider()
			AgentTranscript(computer: computer.id, session: session, id: id, agent: agent)
		}
		.background(Color.page)
		.onChange(of: session.status.agents?.first { $0.id == id }, initial: true) { _, now in if let now { known = now } }
	}

	private var state: String {
		guard let agent else { return "" }
		if agent.isRunning { return agent.doing ?? "working" }
		return switch agent.status {
		case .completed: "done"
		case .failed: "failed"
		case .aborted: "stopped"
		default: agent.status.rawValue
		}
	}
}

/// What one agent wrote and did, in the rows of a conversation; followed while it runs, and it can be steered.
private struct AgentTranscript: View {
	let computer: String
	let session: Session
	let id: String
	/// As the status told it last.
	let agent: Wire.FollowAgent?
	@State private var entries: [Entry] = []
	@State private var read = 0
	@State private var closed: Set<String> = []
	@State private var message = ""
	@State private var problem: String?
	/// Each ask reads the transcript again.
	@State private var tries = 0
	/// A message to the agent on its way: it stays in the line until the agent has it.
	@State private var steering = false
	/// Why the last message or stop did not arrive; it stays until the next try.
	@State private var refused: String?

	private var isRunning: Bool { agent?.isRunning ?? false }

	var body: some View {
		let turns = Turn.turns(of: entries)
		let rows = Row.rows(of: turns, isWorking: isRunning) { !closed.contains($0.id) }
		let context = RowContext(whole: { [session] in try await session.whole($0) }, toggle: { turn in _ = closed.remove(turn.id) ?? closed.insert(turn.id).memberAfterInsert })
		VStack(spacing: 0) {
			ScrollView {
				VStack(alignment: .leading, spacing: 13) {
					ForEach(rows) { RowView(row: $0, context: context) }
					if isRunning { Shimmer { Text(agent?.doing ?? "Working").font(.system(size: 13)) } }
					if let problem {
						HStack(spacing: 10) {
							Text(entries.isEmpty ? problem : "Not read further: \(problem)").font(.system(size: 13)).foregroundStyle(Color.quiet)
							if !entries.isEmpty || problem != "Nothing yet" { Button("Try Again") { tries += 1 }.buttonStyle(.borderless) }
						}
					}
				}
				.padding(24)
				.frame(maxWidth: .infinity, alignment: .leading)
			}
			.defaultScrollAnchor(.bottom)
			if isRunning || !message.isEmpty {
				VStack(alignment: .leading, spacing: 6) {
					if let refused {
						HStack(spacing: 8) {
							Text("Not sent: \(refused)").foregroundStyle(Color.bad)
							if !message.isEmpty, isRunning { Button("Try Again", action: steer).buttonStyle(.plain).foregroundStyle(Color.accent) }
						}
						.font(.system(size: 12))
					}
					HStack(spacing: 10) {
						TextField("Message \(id)", text: $message).textFieldStyle(.plain).onSubmit(steer).disabled(steering)
						if steering { ProgressView().controlSize(.small) }
						Button("Stop", systemImage: "stop.fill") { run(Wire.Command.CancelSubagent(subagentId: id)) }.labelStyle(.iconOnly).foregroundStyle(Color.bad).buttonStyle(.plain).disabled(!isRunning)
					}
					.font(.system(size: 13.5))
					.padding(12)
					.background(Color.card, in: .rect(cornerRadius: 10))
				}
				.padding(14)
			}
		}
		.readsTexts(in: "\(computer)/\(session.sessionId ?? "pid-\(session.pid)")/\(id)") { Recipient(source: "what \(id) wrote", send: session.sendsHere) }
		// Read from where it was left, every two seconds while it runs, and once more when that changes: the status can
		// come after the page, and the end of the agent after its last read.
		.task(id: "\(isRunning)/\(tries)") {
			repeat {
				do {
					let page = try await session.transcript(of: id, from: read)
					if page.reset { entries = [] }
					entries += page.entries
					read = page.next
					problem = entries.isEmpty ? (isRunning ? nil : "Nothing yet") : nil
				} catch { problem = error.localizedDescription }
				try? await Task.sleep(for: .seconds(2))
			} while !Task.isCancelled && isRunning
		}
	}

	/// The message stays in the line until the agent has it; refused, it stays with the reason, to try again.
	private func steer() {
		let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !text.isEmpty, !steering else { return }
		(steering, refused) = (true, nil)
		Task {
			defer { steering = false }
			do {
				_ = try await session.run(Wire.Command.SteerSubagent(subagentId: id, message: text))
				if message.trimmingCharacters(in: .whitespacesAndNewlines) == text { message = "" }
			} catch { refused = error.localizedDescription }
		}
	}

	private func run(_ command: some WireCommand) {
		Task {
			do {
				_ = try await session.run(command)
				refused = nil
			} catch { refused = error.localizedDescription }
		}
	}
}
