import OmpKit
import OmpRpc
import SwiftUI

/// A session's facts, whole, at the right of the window (⌥⌘I), for the part with the keyboard: its model, the context
/// it uses and what it cost, every agent it started, its to-dos and the files it changed. It can stay open.
struct SessionInspector: View {
	let desk: Desk
	let workspace: Workspace

	var body: some View {
		let focus = Focus(desk: desk, workspace: workspace)
		Group {
			if let computer = focus.computer, let row = focus.session {
				Facts(computer: computer, pid: row.pid, workspace: workspace).id("\(computer.id)/\(row.pid)")
			} else {
				Text("The facts of a session show here once one has the keyboard.")
					.font(.system(size: 12.5)).foregroundStyle(Color.quiet).multilineTextAlignment(.center).padding(24)
					.frame(maxWidth: .infinity, maxHeight: .infinity)
			}
		}
		.background(Color.card)
		.inspectorColumnWidth(min: 240, ideal: 290, max: 420)
	}
}

/// Holds the session followed while its facts show.
private struct Facts: View {
	let computer: Computer
	let pid: Int
	let workspace: Workspace
	@State private var session: Session?

	var body: some View {
		Group {
			if let session { FactList(computer: computer, session: session, workspace: workspace) } else { Color.clear }
		}
		.onAppear { session = computer.show(pid) }
		.onDisappear { if let session { computer.hide(session) } }
	}
}

private struct FactList: View {
	let computer: Computer
	let session: Session
	let workspace: Workspace

	private var status: FollowStatus { session.status }

	var body: some View {
		let agents = status.agents ?? []
		let tasks = (status.todos ?? []).flatMap(\.tasks)
		let done = tasks.count { $0.status == .completed || $0.status == .abandoned }
		let files = Set(session.turns.flatMap(\.changes).compactMap(\.path))
		ScrollView {
			VStack(alignment: .leading, spacing: 18) {
				section("Model") {
					fact(status.model?.name ?? "–", detail: status.thinkingLevel.map { "thinks \($0.wire.rawValue)" })
					if let percent = status.contextPercent { gauge("Context", Int(percent), detail: status.contextWindow.map { "of \($0.formatted(.number.notation(.compactName)))" }) }
					if let cost = status.cost { fact(cost.formatted(.currency(code: "USD").precision(.fractionLength(2))), detail: "so far") }
					// As the terminal's status line tells it.
					if let cache = status.cacheHitPercent { fact("\(cache.formatted(.number.precision(.fractionLength(0...1))))%", detail: "of the prompt from the cache") }
					if session.isAsking { quiet("Asking the session; this is its file until it answers.") }
					Button("Controls…") { workspace.asking = .controls(computer: computer.id, pid: session.pid) }.controlSize(.small)
				}
				// What binds the agent and all its subagents, word for word; where the session pins, how to.
				if !session.pins.isEmpty || session.canPin {
					section("Pinned", count: session.pins.isEmpty ? nil : "\(session.pins.count)") {
						if session.pins.isEmpty { quiet("Nothing. Select text and choose Pin for the Agents: it stays word for word before every agent.") }
						PinList(remote: computer.remote, session: session)
					}
				}
				section("Agents", count: agents.isEmpty ? nil : "\(agents.count { $0.isRunning }) of \(agents.count) working") {
					if agents.isEmpty { quiet("None yet.") }
					// Working ones first, the newest first among each.
					ForEach(agents.sorted { ($0.isRunning ? 0 : 1, -($0.startedAt ?? 0)) < ($1.isRunning ? 0 : 1, -($1.startedAt ?? 0)) }, id: \.id) { agent in
						Button { workspace.open(.agent(computer: computer.id, conversation: session.sessionId, pid: session.pid, agent: agent.id)) } label: {
							AgentFact(agent: agent, isShown: workspace.focused?.item?.agent == agent.id)
						}
						.buttonStyle(.plain)
						.help("Show what \(agent.id) wrote and did, here; Back returns")
					}
				}
				section("To-dos", count: tasks.isEmpty ? nil : "\(done) of \(tasks.count) done") {
					if tasks.isEmpty { quiet("None.") } else {
						ForEach(Array(tasks.prefix(8).enumerated()), id: \.offset) { _, task in
							Label(task.content, systemImage: task.status == .completed ? "checkmark.circle.fill" : task.status == .inProgress ? "circle.dotted" : "circle")
								.font(.system(size: 12)).foregroundStyle(task.status == .completed ? Color.quiet : .ink).lineLimit(2)
						}
						Button("All To-dos…") { workspace.asking = .todos(computer: computer.id, pid: session.pid) }.controlSize(.small)
					}
				}
				section("Changes", count: files.isEmpty ? nil : "\(files.count) file\(files.count == 1 ? "" : "s")") {
					if files.isEmpty { quiet("No file changed in what is loaded.") } else {
						ForEach(files.sorted().prefix(8), id: \.self) { path in
							Text(computer.remote.short(path)).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.head)
						}
						Button("All Changes…") { workspace.asking = .changes(computer: computer.id, pid: session.pid) }.controlSize(.small)
					}
				}
			}
			.padding(16)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
	}

	private func section(_ title: String, count: String? = nil, @ViewBuilder _ content: () -> some View) -> some View {
		VStack(alignment: .leading, spacing: 8) {
			HStack {
				Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.quiet)
				Spacer(minLength: 0)
				if let count { Text(count).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Color.faint) }
			}
			content()
		}
	}

	private func fact(_ text: String, detail: String? = nil) -> some View {
		HStack(alignment: .firstTextBaseline, spacing: 6) {
			Text(text).font(.system(size: 13, weight: .medium))
			if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(Color.faint) }
		}
	}

	private func gauge(_ title: String, _ percent: Int, detail: String?) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			HStack {
				Text("\(title) \(percent)%").font(.system(size: 12.5).monospacedDigit())
				Spacer(minLength: 0)
				if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(Color.faint) }
			}
			Bar(left: Double(100 - percent)).frame(height: 4)
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel("\(title): \(percent) percent used")
	}

	private func quiet(_ text: String) -> some View { Text(text).font(.system(size: 12)).foregroundStyle(Color.faint) }
}

private struct AgentFact: View {
	let agent: FollowAgent
	var isShown = false

	var body: some View {
		HStack(alignment: .top, spacing: 8) {
			Face(name: agent.id, isWorking: agent.isRunning, size: 22)
			VStack(alignment: .leading, spacing: 1) {
				HStack {
					Text(agent.id).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.own(agent.id)).lineLimit(1)
					Spacer(minLength: 4)
					if !agent.isRunning {
						Image(systemName: agent.status == .completed ? "checkmark.circle.fill" : "xmark.circle.fill").font(.system(size: 10.5)).foregroundStyle(agent.status == .completed ? Color.good : .bad)
					}
				}
				Text(agent.isRunning ? agent.doing ?? agent.task ?? "" : agent.task ?? "").font(.system(size: 11.5)).foregroundStyle(Color.quiet).lineLimit(2)
			}
		}
		.padding(6)
		.background(isShown ? Color.own(agent.id).opacity(0.16) : .clear, in: .rect(cornerRadius: 7, style: .continuous))
		.contentShape(.rect)
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
	}
}
