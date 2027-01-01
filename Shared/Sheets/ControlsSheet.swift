import OmpKit
import OmpRpc
import SwiftUI

/// How a session runs: its model, how hard it thinks, its context, and what can be done with it.
struct ControlsSheet: View {
	let remote: Remote
	let session: Session
	/// Shows a session that was started from here.
	let opened: (HubSession) -> Void
	@Environment(\.dismiss) private var dismiss
	@State private var busy: String?
	@State private var problem: String?
	@State private var goal = ""
	@State private var asksGoal = false
	@State private var picksModel = false
	@State private var confirming: Confirmation?
	/// The conversation that was on screen when it was asked whether to end it.
	/// The process and conversation on screen when End was asked: only that ends, and only while it shows that.
	@State private var ending: (pid: Int, sessionId: String)?

	private enum Confirmation: String, Identifiable {
		case clear = "Clear the context"
		case end = "End session"
		var id: String { rawValue }
		var detail: String {
			switch self {
			case .clear: "The model forgets the conversation so far. The transcript stays."
			case .end: "The session saves and closes on your PC. You can resume it later."
			}
		}
	}

	private var status: FollowStatus { session.status }

	/// - Parameter picksModel: opens at its list of models.
	init(remote: Remote, session: Session, picksModel: Bool = false, opened: @escaping (HubSession) -> Void) {
		(self.remote, self.session, self.opened) = (remote, session, opened)
		_picksModel = State(initialValue: picksModel)
	}

	var body: some View {
		#if os(macOS)
			// The model list is a level inside the sheet, with its way back.
			if picksModel { ModelPicker(session: session, back: { picksModel = false }) } else { controls }
		#else
			controls.sheet(isPresented: $picksModel) { ModelPicker(session: session) }
		#endif
	}

	@ViewBuilder private var controls: some View {
		let row = remote.sessions.first { $0.pid == session.pid }
		let label = OmpKit.Title(status.title ?? row?.title, name: row?.name, folder: row?.folder ?? "Session")
		SheetPage(title: label.name, note: session.isCurrent ? label.topic : "Connecting…") {
			// Until the session is followed nothing can change; the way out stays.
			Group { settings }.disabled(!session.isCurrent)
		}
		.alert("Goal", isPresented: $asksGoal) {
			TextField("What should be true at the end?", text: $goal)
			Button("Start") {
				session.send("/goal \(goal)")
				dismiss()
			}
			.disabled(goal.allSatisfy(\.isWhitespace))
			Button("Cancel", role: .cancel) {}
		}
		.confirmationDialog(confirming?.rawValue ?? "", isPresented: .constant(confirming != nil), titleVisibility: .visible, presenting: confirming) { choice in
			Button(choice.rawValue, role: .destructive) {
				confirming = nil
				act(choice.id) {
					switch choice {
					case .clear: try await run(Wire.Command.ClearContext())
					case .end: if let ending { _ = try await remote.ask(.end(ending.pid, showing: ending.sessionId)) }
					}
					dismiss()
				}
			}
			Button("Cancel", role: .cancel) { confirming = nil }
		} message: { Text($0.detail) }
	}

	@ViewBuilder private var settings: some View {
			if let problem { Text(problem).font(.meta).foregroundStyle(Color.bad) }
			model
			if let levels = status.thinkingLevels, levels.count > 1 { thinking(levels) }
			context
			if let goal = status.goal {
				VStack(alignment: .leading, spacing: 8) {
					Heading("Goal")
					Text(goal.objective).font(.reading)
					Button("Drop the goal") { session.send("/goal drop") }.font(.meta).foregroundStyle(Color.bad).buttonStyle(.plain)
				}
			}
			// What binds the agent and all its subagents, word for word.
			if !session.pins.isEmpty {
				VStack(alignment: .leading, spacing: 6) {
					Heading("Pinned for the agents")
					PinList(remote: remote, session: session)
				}
			}
			LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
				if status.isOmoiAgent {
					tile("Fast mode", "bolt.fill", .warning, isOn: status.fastMode == true) { try await run(Wire.Command.SetFastMode(enabled: status.fastMode != true)) }
					tile("Plan first", "list.bullet.clipboard.fill", .blue2) {
						session.send("/plan")
						dismiss()
					}
					if status.goal == nil { tile("Set a goal", "flag.fill", .green) { asksGoal = true } }
				} else if let mode = status.mode {
					tile("Plan first", "list.bullet.clipboard.fill", .blue2, isOn: mode.plan) { try await run(SetAgentMode(plan: !mode.plan)) }
					tile("Ask first", "hand.raised.fill", .warning, isOn: mode.approval == .ask) { try await run(SetAgentMode(asks: mode.approval != .ask)) }
				}
				if status.answers(.fork) {
					tile("Fork", "arrow.triangle.branch", .cyan) {
						// Omoi Agent goes on with the copy where it is; another agent's copy is a session beside it.
						if status.isOmoiAgent {
							try await run(Wire.Command.Fork())
							dismiss()
						} else if let folder = session.folder, let sessionId = session.sessionId {
							let copy = try await remote.start(.start(in: folder, forking: sessionId))
							dismiss()
							opened(copy)
						}
					}
				}
				if status.isOmoiAgent {
					tile("Start over", "plus.square.fill", .magenta) {
						try await run(Wire.Command.NewSession())
						dismiss()
					}
				}
				// Without its conversation the computer could only be told a process, which can run another by then.
				if let sessionId = session.sessionId {
					tile("End session", "power", .bad) {
						ending = (session.pid, sessionId)
						confirming = .end
					}
				}
			}
	}

	private var model: some View {
		Button { picksModel = true } label: {
			HStack(spacing: 14) {
				VStack(alignment: .leading, spacing: 3) {
					Heading("Model")
					Text(status.model?.name ?? "None").font(.text(22, .semibold)).lineLimit(1).minimumScaleFactor(0.7)
					if let provider = status.model?.provider { Text(provider).font(.text(13.5)).foregroundStyle(Color.faint) }
				}
				Spacer(minLength: 0)
				Image(systemName: "chevron.up.chevron.down").font(.text(14, .semibold)).foregroundStyle(Color.faint)
			}
			.padding(15)
			.surface(.accent, radius: 22)
		}
		.buttonStyle(PressDown())
	}

	/// A step for each level the model has; more thinking fills more of them.
	private func thinking(_ levels: [ConfiguredThinkingLevel]) -> some View {
		let current = levels.firstIndex { $0 == status.thinkingLevel }
		return VStack(alignment: .leading, spacing: 11) {
			HStack {
				Heading("Thinking")
				Spacer()
				Text(status.thinkingLevel?.wire.rawValue.capitalized ?? "").font(.text(14, .bold)).foregroundStyle(Color.of(.magenta2)).contentTransition(.opacity)
			}
			HStack(spacing: 5) {
				ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
					Button { act("thinking") { try await run(Wire.Command.SetThinkingLevel(level: level.wire)) } } label: {
						RoundedRectangle(cornerRadius: 9, style: .continuous)
							.fill(index <= (current ?? -1) ? AnyShapeStyle(LinearGradient(colors: [.of(.magenta2), .of(.magenta)], startPoint: .top, endPoint: .bottom).opacity(0.35 + 0.65 * Double(index + 1) / Double(levels.count))) : AnyShapeStyle(Color.ink.opacity(0.1)))
							.frame(height: 42)
							.contentShape(.rect)
					}
					.buttonStyle(.plain)
					.accessibilityLabel(level.wire.rawValue)
					.accessibilityAddTraits(index == current ? .isSelected : [])
				}
			}
			.animation(.reveal, value: current)
		}
		.sensoryFeedback(.impact(weight: .light), trigger: current)
	}

	private var context: some View {
		HStack(spacing: 16) {
			let free = Double(100 - min(status.contextPercent ?? 0, 100))
			Ring(left: free, width: 6).frame(width: 58, height: 58).overlay { Text("\(Int(free))").font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit() }
			VStack(alignment: .leading, spacing: 2) {
				Heading("Context left")
				if let window = status.contextWindow { Text("of \(window.formatted(.number.notation(.compactName)))").font(.text(13.5)).foregroundStyle(Color.faint) }
			}
			Spacer(minLength: 0)
			if status.answers(.compact) { pill("Compact") { try await run(Wire.Command.Compact()) } }
			if status.isOmoiAgent { pill("Clear") { confirming = .clear } }
		}
	}

	private func pill(_ title: String, _ work: @escaping () async throws -> Void) -> some View {
		Button { act(title, work) } label: {
			Group { if busy == title { ProgressView() } else { Text(title) } }.font(.text(14.5, .semibold)).frame(minWidth: 62).padding(.horizontal, 12).frame(height: 38).background(Color.raised, in: .capsule)
		}
		.buttonStyle(PressDown())
	}

	private func tile(_ title: String, _ icon: String, _ tint: Tint, isOn: Bool = false, _ work: @escaping () async throws -> Void) -> some View {
		Button { act(title, work) } label: {
			VStack(alignment: .leading, spacing: 14) {
				Group { if busy == title { ProgressView() } else { IconTile(icon: icon, color: isOn ? .page : .of(tint), size: 32) } }.frame(height: 32)
				Text(title).font(.text(15.5, .semibold))
			}
			.foregroundStyle(isOn ? Color.inverse : .ink)
			.frame(maxWidth: .infinity, alignment: .leading)
			.padding(14)
			.background(isOn ? Color.of(tint) : .card, in: .rect(cornerRadius: 22, style: .continuous))
			.overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.hair, lineWidth: 0.8) }
		}
		.buttonStyle(PressDown())
		.accessibilityAddTraits(isOn ? .isSelected : [])
	}

	private func run(_ command: some WireCommand) async throws { _ = try await session.run(command) }

	private func act(_ name: String, _ work: @escaping () async throws -> Void) {
		guard busy == nil else { return }
		busy = name
		problem = nil
		Task {
			defer { busy = nil }
			do { try await work() } catch { problem = error.localizedDescription }
		}
	}
}

private struct ModelPicker: View {
	let session: Session
	/// Inside the Controls sheet: back there, in place of closing.
	var back: (() -> Void)?
	@Environment(\.dismiss) private var dismiss
	@State private var rows: [Wire.ModelPickerRow] = []
	@State private var search = ""
	@State private var choosing: String?
	@State private var problem: String?

	var body: some View {
		SheetPage(title: "Model", back: back.map { back in ("Controls", back) }) {
			HStack(spacing: 10) {
				Image(systemName: "magnifyingglass").foregroundStyle(Color.faint)
				TextField("Any model you have", text: $search).plainInput()
			}
			.font(.reading).padding(.horizontal, 16).frame(height: 46).background(Color.card, in: .capsule)
			if let problem { Text(problem).font(.meta).foregroundStyle(Color.bad) }
			if rows.isEmpty, problem == nil { ProgressView().frame(maxWidth: .infinity) }
			LazyVStack(alignment: .leading, spacing: 0) {
				ForEach(rows, id: \.self) { row in
					Button { Task { await choose(row) } } label: {
						HStack(spacing: 12) {
							VStack(alignment: .leading, spacing: 3) {
								Text(row.name).font(.system(size: 17, weight: row.current == true ? .semibold : .medium))
								Text(([row.provider] + (row.roles ?? []).map(\.label)).joined(separator: " · ")).font(.text(13.5)).foregroundStyle(Color.faint).lineLimit(1)
							}
							Spacer(minLength: 0)
							if choosing == row.provider + row.id { ProgressView() } else if row.current == true { Circle().fill(.alive).frame(width: 9, height: 9) }
						}
						.padding(.vertical, 10)
						.contentShape(.rect)
						.opacity(row.overContext == true ? 0.4 : 1)
					}
					.buttonStyle(PressDown())
					.disabled(choosing != nil || row.overContext == true)
				}
			}
		}
		.task(id: search) {
			do {
				if !search.isEmpty { try await Task.sleep(for: .milliseconds(200)) }
				rows = try await session.run(Wire.Command.GetModelPicker(query: search.isEmpty ? nil : search, limit: 60)).rows
				problem = nil
			} catch is CancellationError {
			} catch { problem = error.localizedDescription }
		}
	}

	private func choose(_ row: Wire.ModelPickerRow) async {
		choosing = row.provider + row.id
		defer { choosing = nil }
		do {
			_ = try await session.run(Wire.Command.SetModel(provider: row.provider, modelId: row.id))
			if let back { back() } else { dismiss() }
		} catch { problem = error.localizedDescription }
	}
}
