import AppKit
import OmpKit
import OmpRpc
import SwiftUI

/// Every action of the app, with its key, in the menu bar, each one off while it cannot act. They act on the window that
/// has the keyboard.
struct DeskCommands: Commands {
	let desk: Desk
	@FocusedValue(\.workspace) private var workspace
	@Environment(\.openWindow) private var openWindow
	@Environment(\.openURL) private var openURL

	var body: some Commands {
		CommandGroup(replacing: .newItem) {
			Button("New…") { ask(nil) }.keyboardShortcut("n").disabled(workspace == nil || !hasLive)
			Button("New Terminal…") { ask(.terminal) }.keyboardShortcut("t").disabled(workspace == nil || !hasTerminals)
			Button("New Window") { openWindow(id: "desk") }.keyboardShortcut("n", modifiers: [.command, .option])
			Divider()
			Button("Go to…") { workspace?.isFinding = true }.keyboardShortcut("o").disabled(workspace == nil || desk.computers.isEmpty)
			Menu("Open Recent") {
				ForEach(recent) { entry in Button(entry.name) { workspace?.open(entry.item) } }
				if !desk.closing.ended.isEmpty {
					Divider()
					ForEach(desk.closing.ended) { ended in Button("Resume \(ended.title)") { resume(ended) } }
				}
			}
			.disabled(recent.isEmpty && desk.closing.ended.isEmpty)
			Divider()
			Button("Add Computer…") { workspace?.asking = .addComputer }.disabled(workspace == nil || desk.computers.isEmpty)
		}
		CommandGroup(replacing: .saveItem) {
			// A sheet first, then the palette, then the part with the keyboard; the window with its last part.
			Button(workspace?.asking != nil ? "Close Sheet" : "Close Part") { close() }.keyboardShortcut("w")
			Button("Close Window") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w", modifiers: [.command, .shift])
			Button("Reopen Closed Part") { workspace?.reopenClosed() }.keyboardShortcut("t", modifiers: [.command, .shift]).disabled(workspace?.canReopen != true)
			Divider()
			// What a file part shows: a copy of it, its path, the system's ways to open it elsewhere.
			Button("Save a Copy…") { if let read = focus?.file { FileActions.save(read) } }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(focus?.file?.url == nil)
			Button("Copy Path") { copy(focus?.file?.path ?? focus?.item?.path) }.disabled(focus?.item?.path == nil)
			Menu("Open With") {
				if let read = focus?.file, let url = read.url {
					ForEach(FileActions.apps(for: url), id: \.self) { app in
						Button(FileManager.default.displayName(atPath: app.path)) { FileActions.open(read, with: app) }
					}
				}
			}
			.disabled(focus?.file?.url == nil)
			Divider()
			// What the part with the keyboard shows ends on the computer, with Undo for a while.
			Button(focus?.terminal != nil ? "Close Terminal" : "End Session") { closeShown() }.disabled(focus?.drawn == nil)
		}
		CommandGroup(after: .pasteboard) {
			Divider()
			Button("Find…") { workspace?.ask(.open) }.keyboardShortcut("f").disabled(workspace?.showing?.item == nil)
			Button("Find Next") { workspace?.ask(.next) }.keyboardShortcut("g").disabled(workspace?.showing?.item == nil)
			Button("Find Previous") { workspace?.ask(.previous) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(workspace?.showing?.item == nil)
		}
		CommandGroup(replacing: .sidebar) {
			Button(workspace?.sidebar == .hidden ? "Show Sidebar" : "Hide Sidebar") { workspace?.toggleSidebar() }.keyboardShortcut("b").disabled(workspace == nil)
			Button(workspace?.sidebar == .slim ? "Wide Sidebar" : "Slim Sidebar") { workspace?.toggleSlimSidebar() }.keyboardShortcut("b", modifiers: [.command, .option]).disabled(workspace == nil)
			Button(workspace?.inspects == true ? "Hide Inspector" : "Show Inspector") { workspace?.inspects.toggle() }.keyboardShortcut("i", modifiers: [.command, .option]).disabled(workspace == nil)
			Divider()
			Button(showsTerminal ? "Show Conversation" : "Show Terminal") { workspace?.toggleTerminal() }.keyboardShortcut("j").disabled(!canShowTerminal)
			Button(workspace?.zoomed == nil ? "Only This Part" : "All Parts") { workspace?.toggleZoom() }.keyboardShortcut(.return, modifiers: [.command, .shift]).disabled((workspace?.parts.count ?? 0) < 2)
			Button("Split Right") { workspace?.split(.across) }.keyboardShortcut("d").disabled(workspace == nil)
			Button("Split Down") { workspace?.split(.down) }.keyboardShortcut("d", modifiers: [.command, .shift]).disabled(workspace == nil)
			Divider()
			// The computer the sidebar shows.
			Button("All Computers") { workspace?.sidebarComputer = nil }.keyboardShortcut("0", modifiers: .control).disabled(workspace == nil || desk.computers.count < 2)
			ForEach(Array(desk.computers.prefix(9).enumerated()), id: \.element.id) { index, computer in
				Button("Show \(computer.name)") { workspace?.sidebarComputer = computer.id }
					.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .control)
					.disabled(workspace == nil)
			}
			Divider()
			Menu("Layout") {
				ForEach(Workspace.Shape.allCases, id: \.self) { shape in
					Button { workspace?.arrange(shape) } label: { Label(shape.name, systemImage: shape.symbol) }
				}
			}
			.disabled(workspace == nil)
			Divider()
			Button("Bigger Text") { Look.shared.size = min(Look.shared.size + 0.05, 1.4) }.keyboardShortcut("+")
			Button("Smaller Text") { Look.shared.size = max(Look.shared.size - 0.05, 0.75) }.keyboardShortcut("-")
			Button("Actual Size") { Look.shared.size = 1 }.keyboardShortcut("0")
			Divider()
		}
		CommandMenu("Session") {
			Button("Stop") { focus?.stop() }.keyboardShortcut(".").disabled(focus?.session?.status != .working)
			Divider()
			Button("Controls…") { sheet { .controls(computer: $0, pid: $1) } }.keyboardShortcut("i").disabled(focus?.session == nil)
			Button("Model…") { sheet { .model(computer: $0, pid: $1) } }.disabled(focus?.session == nil)
			Button("Changes…") { sheet { .changes(computer: $0, pid: $1) } }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(focus?.session == nil)
			Button("To-dos…") { sheet { .todos(computer: $0, pid: $1) } }.keyboardShortcut("t", modifiers: [.command, .option]).disabled(focus?.session == nil)
			// The agents stand in the inspector; one opens in the part, as a session does.
			Button("Agents") { workspace?.inspects = true }.keyboardShortcut("a", modifiers: [.command, .option]).disabled(focus?.session == nil)
			Divider()
			Button("Copy Session ID") { copy(focus?.session?.sessionId) }.disabled(focus?.session?.sessionId == nil)
			Button("Copy Folder") { copy(focus?.session?.project ?? focus?.terminal?.cwd) }.disabled(focus?.session == nil && focus?.terminal == nil)
			Divider()
			Button("Files of This Folder") { focus?.openFolder() }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(focus?.folder == nil)
		}
		CommandMenu("Go") {
			Button("Back") { workspace?.back() }.keyboardShortcut("[").disabled(workspace?.canGoBack != true)
			Button("Forward") { workspace?.forward() }.keyboardShortcut("]").disabled(workspace?.canGoForward != true)
			Divider()
			Button("Find and Go to Anything…") { workspace?.isFinding.toggle() }.keyboardShortcut("k").disabled(workspace == nil || desk.computers.isEmpty)
			Button("Next That Needs You") { nextNeedingYou() }.keyboardShortcut("u", modifiers: [.command, .shift]).disabled(Lineup(desk.computers).needsYou.isEmpty)
			Divider()
			Button("Next") { workspace?.step(1, in: lineup) }.keyboardShortcut("]", modifiers: [.command, .shift]).disabled(lineup.isEmpty)
			Button("Previous") { workspace?.step(-1, in: lineup) }.keyboardShortcut("[", modifiers: [.command, .shift]).disabled(lineup.isEmpty)
			// While the New panel shows, they start in the folders it shows first.
			if workspace?.creating != nil {
				ForEach(1...9, id: \.self) { number in
					Button("Start in Folder \(number)") { workspace?.quickAsked = .init(number: number, continues: false) }
						.keyboardShortcut(KeyEquivalent(Character("\(number)")))
					Button("Continue in Folder \(number)") { workspace?.quickAsked = .init(number: number, continues: true) }
						.keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [.command, .option])
				}
			} else {
				ForEach(1...9, id: \.self) { number in
					Button(lineup.indices.contains(number - 1) ? lineup[number - 1].name : "Entry \(number)") { entry(number) }
						.keyboardShortcut(KeyEquivalent(Character("\(number)")))
						.disabled(!lineup.indices.contains(number - 1))
				}
			}
			Divider()
			Button("Part on the Left") { workspace?.go(.left) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled((workspace?.parts.count ?? 0) < 2)
			Button("Part on the Right") { workspace?.go(.right) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled((workspace?.parts.count ?? 0) < 2)
			Button("Part Above") { workspace?.go(.up) }.keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled((workspace?.parts.count ?? 0) < 2)
			Button("Part Below") { workspace?.go(.down) }.keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled((workspace?.parts.count ?? 0) < 2)
		}
		CommandGroup(replacing: .help) {
			Button("Keyboard Shortcuts") { openWindow(id: "shortcuts") }.keyboardShortcut("/")
			Button("Omoi Help") { if let url = URL(string: "https://github.com/AshishKumar4/omoi-ios#readme") { openURL(url) } }
			Button("omp remote") { if let url = URL(string: "https://github.com/AshishKumar4/omoi/blob/main/docs/remote.md") { openURL(url) } }
		}
	}

	private var focus: Focus? { workspace.map { Focus(desk: desk, workspace: $0) } }

	private func closeShown() {
		guard let focus, let computer = focus.computer, let drawn = focus.drawn else { return }
		desk.closing.close(drawn, on: computer, undo: NSApp.keyWindow?.undoManager)
	}

	/// A session ended here goes on, in a new process, where the part with the keyboard is.
	private func resume(_ ended: Closing.Ended) {
		guard let workspace, let computer = desk.computer(ended.computer) else { return }
		let (part, shown) = (workspace.focus, workspace.focused?.item)
		Task {
			do {
				let pid = try await computer.remote.ask(.start(in: ended.cwd, resuming: ended.sessionId), for: Started.self).pid
				workspace.open(.session(computer: computer.id, conversation: ended.sessionId, pid: pid), in: part, replacing: shown)
			} catch {
				desk.closing.problem = "\(ended.title) did not resume: \(error.localizedDescription)"
			}
		}
	}

	/// A computer is reached that can start what is asked for.
	private var hasLive: Bool { desk.computers.contains { $0.remote.isCurrent } }
	private var hasTerminals: Bool { desk.computers.contains { $0.remote.isCurrent && $0.remote.features.contains("terminals") } }

	private var showsTerminal: Bool { workspace?.showing?.showsTerminal == true }

	private var canShowTerminal: Bool {
		guard let focus, let session = focus.session else { return false }
		return focus.computer?.terminal(of: session) != nil
	}

	private struct Recent: Identifiable {
		let item: Item
		let name: String
		var id: Item { item }
	}

	/// What was shown last and is there still, by its name.
	private var recent: [Recent] {
		(workspace?.recent ?? []).compactMap { item in
			guard let computer = desk.computer(item.computer), var name = computer.session(for: item)?.label.name ?? computer.terminal(for: item)?.title else { return nil }
			if let agent = item.agent { name = "\(agent) · agent of \(name)" }
			return Recent(item: item, name: desk.computers.count > 1 ? "\(name) · \(computer.name)" : name)
		}
	}

	/// The panel for what is new, on the kind used last unless one is asked for.
	private func ask(_ kind: NewKind?) {
		workspace?.startNew(in: desk, kind: kind)
	}

	/// A sheet of the session with the keyboard.
	private func sheet(_ make: (String, Int) -> Workspace.Asking) {
		guard let focus, let computer = focus.computer, let session = focus.session else { return }
		workspace?.asking = make(computer.id, session.pid)
	}

	private func close() {
		if let workspace, workspace.asking != nil {
			workspace.asking = nil
		} else if let workspace, workspace.creating != nil {
			workspace.creating = nil
		} else if let workspace, workspace.isFinding {
			workspace.isFinding = false
		} else if workspace?.closePart() != true {
			NSApp.keyWindow?.performClose(nil)
		}
	}

	private func copy(_ text: String?) {
		guard let text else { return }
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(text, forType: .string)
	}

	/// What the sidebar of the window lists, in its order.
	private var lineup: [Lineup.Entry] { Lineup(workspace?.computers(in: desk) ?? desk.computers).all }

	private func entry(_ number: Int) {
		let all = lineup
		guard all.indices.contains(number - 1) else { return }
		workspace?.open(all[number - 1].item)
	}

	private func nextNeedingYou() {
		let needs = Lineup(desk.computers).needsYou
		guard !needs.isEmpty, let workspace else { return }
		let here = workspace.showing?.item.flatMap { item in needs.firstIndex { $0.matches(item) } }
		workspace.open(needs[here.map { ($0 + 1) % needs.count } ?? 0].item)
	}
}

/// Every key of the app, in a window of its own (Help > Keyboard Shortcuts).
struct ShortcutsView: View {
	private static let groups: [(String, [(String, String)])] = [
		("Sessions and terminals", [("⌘N", "New session"), ("⌘T", "New terminal"), ("⌘O, ⌘K", "Find and go to anything"), ("⇧⌘U", "Next that needs you"), ("⇧⌘] ⇧⌘[", "Next, previous in the sidebar"), ("⌘1 … ⌘9", "Entry 1 to 9")]),
		("Back and forward", [("⌘[ ⌘]", "Back, forward in the part"), ("Two fingers sideways", "Back, forward"), ("Mouse buttons 4 and 5", "Back, forward")]),
		("Parts", [("⌘D, ⇧⌘D", "Split right, down"), ("⌥⌘ arrows", "Go to a part"), ("⇧⌘↩", "Only this part"), ("⌘W", "Close the sheet, or the part"), ("⇧⌘T", "Reopen the closed part"), ("⇧⌘W", "Close the window")]),
		("A session", [("⌘J", "Conversation or terminal"), ("⌘.", "Stop"), ("⌘I", "Controls"), ("⌥⌘I", "Inspector"), ("⌥⌘A, ⌥⌘T, ⌥⌘C", "Agents, to-dos, changes")]),
		("Files", [("⇧⌘O", "The files of its folder, beside it"), ("⌘↑", "The enclosing folder"), ("⇧⌘.", "Hidden files"), ("⇧⌘S", "Save a copy"), ("↩, two clicks", "Open")]),
		("Find and look", [("⌘F, ⌘G, ⇧⌘G", "Find, next, previous"), ("⌘B, ⌥⌘B", "Sidebar, slim sidebar"), ("⌘+ ⌘- ⌘0", "Text size")]),
		("In a terminal", [("Your tmux prefix", "Your tmux keys, as in Home"), ("Any other key", "Goes to the program; ⌘ keys stay the app's")]),
	]

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 18) {
				ForEach(Self.groups, id: \.0) { group in
					VStack(alignment: .leading, spacing: 6) {
						Text(group.0).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.quiet)
						Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
							ForEach(group.1, id: \.0) { key in
								GridRow {
									Text(key.0).font(.system(size: 12.5, weight: .medium, design: .rounded)).gridColumnAlignment(.trailing)
									Text(key.1).font(.system(size: 12.5)).foregroundStyle(Color.ink)
								}
							}
						}
					}
				}
			}
			.padding(24)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.frame(minWidth: 440, minHeight: 520)
		.background(Color.page)
	}
}
