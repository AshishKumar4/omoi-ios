import OmpKit
import SwiftUI

/// Find and go to anything: a session, a terminal, earlier work to go on with, or something to do.
struct Palette: View {
	let desk: Desk
	let workspace: Workspace
	@State private var query = ""
	@State private var chosen = 0
	@State private var recent: [String: RecentWork] = [:]
	@FocusState private var hasKeyboard: Bool

	private struct Choice: Identifiable {
		let id: String
		let title: String
		let detail: String
		let icon: Icon
		let run: @MainActor () -> Void

		enum Icon {
			case sign(OmpKit.Title)
			case symbol(String)
		}
	}

	private var choices: [Choice] {
		let words = query.lowercased().split(separator: " ")
		let fits = { (text: String) in words.allSatisfy { text.lowercased().contains($0) } }
		let lineup = Lineup(desk.computers)
		var all: [Choice] = lineup.all.map { entry in
			let detail: String
			let icon: Choice.Icon
			switch entry.kind {
			case .session(let session):
				detail = [session.label.topic ?? session.line, desk.computers.count > 1 ? entry.computer.name : nil].compactMap(\.self).joined(separator: " · ")
				icon = .sign(session.label)
			case .terminal(let terminal):
				detail = [terminal.command ?? terminal.cwd, desk.computers.count > 1 ? entry.computer.name : nil].compactMap(\.self).joined(separator: " · ")
				icon = .sign(OmpKit.Title(nil, name: terminal.title, folder: terminal.folder))
			}
			return Choice(id: "\(entry.item)", title: entry.name, detail: detail, icon: icon) { workspace.open(entry.item) }
		}
		let computer = workspace.focusedComputer(in: desk)
		all += [
			Choice(id: "new", title: "New session", detail: "⌘N", icon: .symbol("plus")) { workspace.asking = .newSession(computer: computer) },
			Choice(id: "terminal", title: "New terminal", detail: "⌘T", icon: .symbol("apple.terminal")) { workspace.asking = .newTerminal(computer: computer) },
			Choice(id: "right", title: "Split to the right", detail: "⌘D", icon: .symbol("rectangle.split.2x1")) { workspace.split(.across) },
			Choice(id: "down", title: "Split down", detail: "⇧⌘D", icon: .symbol("rectangle.split.1x2")) { workspace.split(.down) },
		]
		// Earlier work only for what is typed: the list would be long.
		if !words.isEmpty {
			for computer in desk.computers {
				for saved in recent[computer.id]?.sessions ?? [] where !computer.remote.sessions.contains(where: { $0.sessionId == saved.sessionId }) {
					all.append(Choice(id: "resume-\(saved.sessionId)", title: saved.title, detail: "Go on with it · \(saved.cwd.split(separator: "/").last.map(String.init) ?? saved.cwd)", icon: .symbol("arrow.uturn.forward")) {
						// It opens where it was asked for, if that part still shows what it showed then.
						let (part, shown) = (workspace.focus, workspace.focused?.item)
						Task {
							do {
								let pid = try await computer.remote.ask(.start(in: saved.cwd, resuming: saved.sessionId), for: Started.self).pid
								guard desk.computer(computer.id) === computer else { return }
								workspace.open(.session(computer: computer.id, conversation: saved.sessionId, pid: pid), in: part, replacing: shown)
							} catch {
								desk.closing.problem = "\(saved.title) did not resume: \(error.localizedDescription)"
							}
						}
					})
				}
			}
		}
		return words.isEmpty ? all : all.filter { fits($0.title + " " + $0.detail) }
	}

	var body: some View {
		let choices = choices
		VStack(spacing: 0) {
			HStack(spacing: 10) {
				Image(systemName: "magnifyingglass").foregroundStyle(Color.faint)
				TextField("Find a session or a terminal, or what to do", text: $query)
					.textFieldStyle(.plain)
					.font(.system(size: 16))
					.focused($hasKeyboard)
					.onSubmit { run(choices) }
					.onKeyPress(.downArrow) { move(1, choices.count) }
					.onKeyPress(.upArrow) { move(-1, choices.count) }
					.onKeyPress(.escape) {
						workspace.isFinding = false
						return .handled
					}
			}
			.padding(.horizontal, 16)
			.frame(height: 48)
			if !choices.isEmpty {
				Divider().opacity(0.4)
				ScrollViewReader { reader in
					ScrollView {
						VStack(spacing: 2) {
							ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
								line(choice, isChosen: index == chosen).id(index).onTapGesture {
									chosen = index
									run(choices)
								}
							}
						}
						.padding(6)
					}
					.frame(maxHeight: 380)
					.onChange(of: chosen) { reader.scrollTo(chosen) }
				}
			}
		}
		.frame(width: 580)
		.background(Color.card, in: .rect(cornerRadius: 14, style: .continuous))
		.overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.hair, lineWidth: 0.8) }
		.shadow(color: .black.opacity(0.3), radius: 30, y: 12)
		.onAppear { hasKeyboard = true }
		.onChange(of: query) { chosen = 0 }
		.task {
			for computer in desk.computers where computer.remote.isCurrent {
				recent[computer.id] = try? await computer.remote.ask(.recent, for: RecentWork.self)
			}
		}
		.accessibilityAddTraits(.isModal)
	}

	private func line(_ choice: Choice, isChosen: Bool) -> some View {
		HStack(spacing: 10) {
			switch choice.icon {
			case .sign(let label): SessionSign(label: label, size: 20)
			case .symbol(let name): Image(systemName: name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accent).frame(width: 20)
			}
			Text(choice.title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Color.ink).lineLimit(1)
			Text(choice.detail).font(.system(size: 12)).foregroundStyle(Color.faint).lineLimit(1)
			Spacer(minLength: 0)
		}
		.padding(.horizontal, 10)
		.frame(height: 32)
		.background(isChosen ? Color.accent.opacity(0.18) : .clear, in: .rect(cornerRadius: 8, style: .continuous))
		.contentShape(.rect)
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
	}

	private func move(_ step: Int, _ count: Int) -> KeyPress.Result {
		guard count > 0 else { return .ignored }
		chosen = min(max(chosen + step, 0), count - 1)
		return .handled
	}

	private func run(_ choices: [Choice]) {
		guard choices.indices.contains(chosen) else { return }
		workspace.isFinding = false
		choices[chosen].run()
	}
}
