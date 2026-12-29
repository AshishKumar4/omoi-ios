import AppKit
import OmpKit
import OmpRpc
import SwiftUI

/// Every action of the app, with its key, in the menu bar. They act on the window that has the keyboard.
struct DeskCommands: Commands {
	let desk: Desk
	@FocusedValue(\.workspace) private var workspace
	@Environment(\.openWindow) private var openWindow

	var body: some Commands {
		CommandGroup(replacing: .newItem) {
			Button("New Session…") { ask(.newSession) }.keyboardShortcut("n")
			Button("New Terminal…") { ask(.newTerminal) }.keyboardShortcut("t")
			Button("New Window") { openWindow(id: "desk") }.keyboardShortcut("n", modifiers: [.command, .option])
		}
		CommandGroup(replacing: .saveItem) {
			// The part with the keyboard; the window with its last part.
			Button("Close") { if workspace?.closePart() != true { NSApp.keyWindow?.performClose(nil) } }.keyboardShortcut("w")
		}
		CommandGroup(after: .pasteboard) {
			Divider()
			Button("Find in Terminal…") { workspace?.findsInTerminal += 1 }.keyboardShortcut("f").disabled(workspace?.focused.map(showsATerminal) != true)
		}
		CommandGroup(replacing: .sidebar) {
			Button(workspace?.sidebar == .hidden ? "Show Sidebar" : "Hide Sidebar") { workspace?.toggleSidebar() }.keyboardShortcut("b")
			Button(workspace?.sidebar == .slim ? "Wide Sidebar" : "Slim Sidebar") { workspace?.toggleSlimSidebar() }.keyboardShortcut("b", modifiers: [.command, .option])
			Divider()
			Button(showsTerminal ? "Show Conversation" : "Show Terminal") { workspace?.toggleTerminal() }.keyboardShortcut("j").disabled(!canShowTerminal)
			Button(workspace?.zoomed == nil ? "Only This Part" : "All Parts") { workspace?.toggleZoom() }.keyboardShortcut(.return, modifiers: [.command, .shift])
			Button("Split Right") { workspace?.split(.across) }.keyboardShortcut("d")
			Button("Split Down") { workspace?.split(.down) }.keyboardShortcut("d", modifiers: [.command, .shift])
			Divider()
			Button("Bigger Text") { Look.shared.size = min(Look.shared.size + 0.05, 1.4) }.keyboardShortcut("+")
			Button("Smaller Text") { Look.shared.size = max(Look.shared.size - 0.05, 0.75) }.keyboardShortcut("-")
			Button("Actual Size") { Look.shared.size = 1 }.keyboardShortcut("0")
			Divider()
		}
		CommandMenu("Go") {
			Button("Find and Go to Anything…") { workspace?.isFinding.toggle() }.keyboardShortcut("k")
			Button("Next That Needs You") { nextNeedingYou() }.keyboardShortcut("u", modifiers: [.command, .shift])
			Divider()
			Button("Next") { workspace?.step(1, in: lineup) }.keyboardShortcut("]", modifiers: [.command, .shift])
			Button("Previous") { workspace?.step(-1, in: lineup) }.keyboardShortcut("[", modifiers: [.command, .shift])
			ForEach(1...9, id: \.self) { number in
				Button("Entry \(number)") { entry(number) }.keyboardShortcut(KeyEquivalent(Character("\(number)")))
			}
			Divider()
			Button("Part on the Left") { workspace?.go(.left) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
			Button("Part on the Right") { workspace?.go(.right) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
			Button("Part Above") { workspace?.go(.up) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
			Button("Part Below") { workspace?.go(.down) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
		}
		CommandMenu("Session") {
			Button("Stop") { stop() }.keyboardShortcut(".").disabled(focusedSession?.0.status != .working)
			Button("Controls…") {
				guard case let (session, computer)? = focusedSession else { return }
				workspace?.asking = .controls(computer: computer.id, pid: session.pid)
			}
			.keyboardShortcut("i")
			.disabled(focusedSession == nil)
		}
	}

	private var focusedSession: (HubSession, Computer)? {
		guard let item = workspace?.focused?.item, let computer = desk.computer(item.computer), let session = computer.session(for: item) else { return nil }
		return (session, computer)
	}

	private var showsTerminal: Bool { workspace?.focused?.showsTerminal == true }

	private func showsATerminal(_ part: Part) -> Bool {
		if case .terminal = part.item { return true }
		return part.showsTerminal
	}

	private var canShowTerminal: Bool {
		guard case let (session, computer)? = focusedSession else { return false }
		return computer.terminal(of: session) != nil
	}

	private enum Asks { case newSession, newTerminal }

	private func ask(_ what: Asks) {
		guard let workspace else { return }
		let computer = workspace.focusedComputer(in: desk)
		workspace.asking = what == .newSession ? .newSession(computer: computer) : .newTerminal(computer: computer)
	}

	private func stop() {
		guard case let (session, computer)? = focusedSession else { return }
		Task { try? await computer.remote.interrupt(session.pid) }
	}

	private var lineup: [Lineup.Entry] { Lineup(desk.computers).all }

	private func entry(_ number: Int) {
		let all = lineup
		guard all.indices.contains(number - 1) else { return }
		workspace?.open(all[number - 1].item)
	}

	private func nextNeedingYou() {
		let needs = Lineup(desk.computers).needsYou
		guard !needs.isEmpty, let workspace else { return }
		let here = workspace.focused?.item.flatMap { item in needs.firstIndex { $0.matches(item) } }
		workspace.open(needs[here.map { ($0 + 1) % needs.count } ?? 0].item)
	}
}
