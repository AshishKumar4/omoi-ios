import AppKit
import OmpKit
import SwiftUI

/// Always at the left, on a ground of its own: the computers when there are several, then what needs the user, what
/// works, what is ready, and the terminals.
struct Sidebar: View {
	let desk: Desk
	let workspace: Workspace
	/// Tiles only.
	let isSlim: Bool
	@State private var hasScrolledPastNeeds = false
	@State private var position = ScrollPosition(edge: .top)
	@FocusState private var hasKeyboard: Bool
	/// The row the keys move over while the sidebar has them.
	@State private var cursor: Item?
	/// The row named anew in place, as it was when asked, and the name typed.
	@State private var namingEntry: Lineup.Entry?
	@State private var typedName = ""
	@Environment(\.undoManager) private var undoManager
	@Environment(\.accessibilityReduceMotion) private var still

	var body: some View {
		let lineup = Lineup(workspace.computers(in: desk))
		VStack(spacing: 0) {
			ComputerMenu(desk: desk, workspace: workspace, isSlim: isSlim)
			ScrollView {
				VStack(alignment: .leading, spacing: 2) {
					if !isSlim {
						newSession.padding(.bottom, 6)
						ForEach(desk.computers) { computer in
							StartingDrafts(remote: computer.remote) { pid in workspace.open(.session(computer: computer.id, conversation: nil, pid: pid)) }
						}
					}
					if desk.computers.count > 1, workspace.sidebarComputer == nil { computers }
					section("Needs you", .attention, lineup.needsYou).id("needs")
						.onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).maxY } action: { hasScrolledPastNeeds = !lineup.needsYou.isEmpty && $0 < 8 }
					section("Replied", .accent, lineup.replied)
					section("Working", .accent, lineup.working)
					section("Ready", .quiet, lineup.ready)
					section("Terminals", .quiet, lineup.terminals)
				}
				.padding(.horizontal, isSlim ? 8 : 10)
				.padding(.bottom, 16)
			}
			.scrollPosition($position)
			.scrollIndicators(.never)
			// What needs the user is never out of sight without a word.
			.overlay(alignment: .top) { if hasScrolledPastNeeds { needsMore(lineup.needsYou.count) } }
			.focusable()
			.focused($hasKeyboard)
			.focusEffectDisabled()
			.onKeyPress(.downArrow) { move(1, in: lineup) }
			.onKeyPress(.upArrow) { move(-1, in: lineup) }
			.onKeyPress(.return) { enter() }
			// F2 names the chosen row anew, in place.
			.onKeyPress(KeyEquivalent(Character(UnicodeScalar(NSF2FunctionKey)!))) { cursor.flatMap(lineup.entry(for:)).map(rename) ?? .ignored }
			// Delete closes the chosen row, with Undo.
			// Pressed, not held: a held key does not close one row after another.
			.onKeyPress(.delete, phases: .down) { _ in closeCursor(in: lineup) }
			.onKeyPress(.deleteForward, phases: .down) { _ in closeCursor(in: lineup) }
			.onChange(of: hasKeyboard) {
				if hasKeyboard, cursor == nil { cursor = workspace.showing?.item ?? lineup.all.first?.item }
				if !hasKeyboard { workspace.preview = nil }
			}
			.onChange(of: workspace.sidebarAsked) { hasKeyboard = true }
			.onChange(of: workspace.naming, initial: true) { beginNaming(in: lineup) }
			.onAppear { workspace.closesRow = { item in if let entry = Lineup(workspace.computers(in: desk)).entry(for: item) { close(entry) } } }
			if !isSlim, let computer = desk.computer(workspace.focusedComputer(in: desk)) ?? desk.computers.first {
				// All of the accounts, a click away.
				UsageFooter(computer: computer).contentShape(.rect).onTapGesture { workspace.asking = .usage(computer: computer.id) }
			}
		}
		.frame(maxHeight: .infinity, alignment: .top)
		.background(Color.card)
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Sidebar")
	}

	// MARK: Parts

	private var newSession: some View {
		Button { workspace.startNew(in: desk) } label: {
			HStack(spacing: 8) {
				Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.accent).frame(width: 22)
				Text("New").font(.system(size: 13)).foregroundStyle(Color.ink)
				Spacer(minLength: 0)
				Text("⌘N").font(.system(size: 11)).foregroundStyle(Color.faint)
			}
			.padding(.horizontal, 8)
			.frame(height: 30)
			.background(Color.raised.opacity(0.7), in: .rect(cornerRadius: 8, style: .continuous))
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.disabled(desk.computers.allSatisfy { !$0.remote.isCurrent })
	}

	private var computers: some View {
		VStack(alignment: .leading, spacing: 2) {
			if !isSlim { title("Computers", nil, .quiet) }
			ForEach(desk.computers) { ComputerRow(computer: $0, isSlim: isSlim) }
		}
	}

	@ViewBuilder private func section(_ name: String, _ color: Color, _ entries: [Lineup.Entry]) -> some View {
		if !entries.isEmpty {
			VStack(alignment: .leading, spacing: 2) {
				if isSlim { Spacer().frame(height: 10) } else { title(name, entries.count, color) }
				ForEach(entries) { entry in
					EntryRow(
						entry: entry, place: place(of: entry), hasCursor: hasKeyboard && cursor.map(entry.matches) == true, isSlim: isSlim, showsComputer: entry.computer !== desk.computers.first,
						naming: workspace.naming.map(entry.matches) == true ? EntryRow.Naming(name: $typedName, done: { give(namingEntry ?? entry, $0) }) : nil
					) {
						close(entry)
					}
						.swipedAway(workspace.swiped.flatMap { $0.item == entry.item ? $0.amount : nil } ?? 0, what: closeTitle(entry))
						.modifier(ShownRow(item: entry.item, workspace: workspace))
						.onTapGesture { workspace.open(entry.item) }
						.contextMenu { menu(for: entry) }
						// Dropped on a part's edge, it opens beside it there.
						.onDrag {
							let token = "\(entry.name) (Omoi \(UUID().uuidString))"
							desk.dragged = Dragged(token: token, visit: Visit(item: entry.item), part: nil)
							return NSItemProvider(object: token as NSString)
						} preview: {
							EntryRow(entry: entry, place: .closed, isSlim: isSlim).frame(width: 240)
						}
				}
			}
		}
	}

	private func title(_ name: String, _ count: Int?, _ color: Color) -> some View {
		HStack(spacing: 6) {
			Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.quiet)
			if let count { Text("\(count)").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(color) }
		}
		.padding(.horizontal, 8)
		.padding(.top, 14)
		.padding(.bottom, 3)
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(.isHeader)
	}

	private func needsMore(_ count: Int) -> some View {
		Button {
			withAnimation(still ? nil : .smooth(duration: 0.3)) { position.scrollTo(edge: .top) }
		} label: {
			Label(count == 1 ? "1 needs you" : "\(count) need you", systemImage: "arrow.up")
				.font(.system(size: 11.5, weight: .semibold))
				.foregroundStyle(Color.inverse)
				.padding(.horizontal, 10)
				.frame(height: 22)
				.background(Color.attention, in: .capsule)
		}
		.buttonStyle(.plain)
		.padding(.top, 4)
	}

	@ViewBuilder private func menu(for entry: Lineup.Entry) -> some View {
		Button("Open") { workspace.open(entry.item) }
		Button("Open Beside") { workspace.openBeside(entry.item) }
		Button("Open Below") {
			workspace.split(.down)
			workspace.open(entry.item)
		}
		if !isSlim { Button("Rename…") { _ = rename(entry) } }
		if case .session(let session) = entry.kind {
			if entry.computer.terminal(of: session) != nil { Button("Show Its Terminal") { workspace.open(entry.item, terminal: true) } }
			if session.status == .working, session.controllable {
				Button("Stop") { Task { try? await entry.computer.remote.interrupt(session.pid) } }
			}
			if entry.computer.remote.isNew(session) { Button("Mark as Seen") { entry.computer.remote.look(at: session.pid) } }
			SupervisorMenu(session: session, remote: entry.computer.remote) { desk.closing.problem = $0 }
		}
		Divider()
		Button(closeTitle(entry)) { close(entry) }
	}

	/// Names a row anew in place: Return names it, an empty name gives it back its own, Esc leaves it.
	private func rename(_ entry: Lineup.Entry) -> KeyPress.Result {
		guard !isSlim else { return .ignored }
		workspace.naming = entry.item
		return .handled
	}

	/// The row as it was when naming it began, and its name in the field.
	private func beginNaming(in lineup: Lineup) {
		namingEntry = workspace.naming.flatMap(lineup.entry(for:))
		if let namingEntry { typedName = namingEntry.name }
	}

	/// A session by its window and, where it can, itself; a terminal by its window.
	private func give(_ entry: Lineup.Entry, _ named: String?) {
		workspace.naming = nil
		namingEntry = nil
		guard let named, named != entry.name else { return }
		let remote = entry.computer.remote
		Task {
			do {
				switch entry.kind {
				case .session(let session): try await remote.name(session, named)
				case .terminal(let terminal): _ = try await remote.ask(.rename(terminal.id, to: named.trimmingCharacters(in: .whitespacesAndNewlines)))
				}
			} catch { desk.closing.problem = "\(entry.name) was not renamed: \(error.localizedDescription)" }
		}
	}

	private func closeTitle(_ entry: Lineup.Entry) -> String {
		if case .terminal = entry.kind { "Close Terminal" } else { "End Session" }
	}

	/// One act, with Undo for a while: nothing is asked. Also by a swipe to the left over the row.
	private func close(_ entry: Lineup.Entry) {
		desk.closing.close(entry, undo: undoManager)
		if cursor.map(entry.matches) == true { cursor = nil }
	}

	private func closeCursor(in lineup: Lineup) -> KeyPress.Result {
		guard let cursor, let entry = lineup.entry(for: cursor) else { return .ignored }
		let all = lineup.all
		// The cursor goes on to the next row.
		let next = all.firstIndex { $0.matches(cursor) }.flatMap { index in all.indices.contains(index + 1) ? all[index + 1].item : index > 0 ? all[index - 1].item : nil }
		close(entry)
		self.cursor = next
		workspace.preview = next
		return .handled
	}

	/// Where the row's item is open: in the part with the keyboard, in another part, or nowhere.
	private func place(of entry: Lineup.Entry) -> EntryRow.Place {
		let parts = workspace.parts.filter { workspace.showing($0).item.map(entry.matches) == true }
		if parts.contains(where: { $0.id == workspace.focus }) { return .focused }
		return parts.isEmpty ? .closed : .open
	}

	// MARK: Keys

	private func move(_ step: Int, in lineup: Lineup) -> KeyPress.Result {
		let all = lineup.all
		guard !all.isEmpty else { return .ignored }
		let index = cursor.flatMap { item in all.firstIndex { $0.matches(item) } }
		let next = index.map { min(max($0 + step, 0), all.count - 1) } ?? 0
		cursor = all[next].item
		workspace.preview = cursor
		return .handled
	}

	private func enter() -> KeyPress.Result {
		guard let cursor else { return .ignored }
		workspace.open(cursor)
		hasKeyboard = false
		workspace.giveKeyboard()
		return .handled
	}
}

extension View {
	/// A row a swipe to the left moves: what closing it does shows behind it, in red, as Mail's rows do.
	func swipedAway(_ amount: Double, what: String) -> some View {
		modifier(SwipedAway(amount: amount, what: what))
	}
}

private struct SwipedAway: ViewModifier {
	let amount: Double
	let what: String
	@State private var width = 0.0

	func body(content: Content) -> some View {
		content
			.offset(x: -amount * width)
			.background(alignment: .trailing) {
				if amount > 0 {
					Text(what)
						.font(.system(size: 12, weight: .semibold))
						.foregroundStyle(Color.inverse)
						.padding(.horizontal, 12)
						.frame(width: max(amount * width, 0), alignment: .center)
						.frame(maxHeight: .infinity)
						.background(Color.bad, in: .rect(cornerRadius: 8, style: .continuous))
						.lineLimit(1)
				}
			}
			.onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
	}
}

/// The computer the sidebar shows, as a menu at its top: each computer with its state and what waits there, all of
/// them, and the ways to add, rename, try again and manage. The others stay connected; a sign says when one of them
/// needs the owner.
private struct ComputerMenu: View {
	let desk: Desk
	let workspace: Workspace
	let isSlim: Bool
	@State private var renaming: Computer?
	@State private var newName = ""
	@Environment(\.openSettings) private var openSettings

	private var current: Computer? { workspace.sidebarComputer.flatMap { desk.computer($0) } ?? (desk.computers.count == 1 ? desk.computers.first : nil) }

	/// Of the computers not shown, one has something that needs the owner.
	private var othersNeed: Bool {
		guard let current else { return false }
		return desk.computers.contains { $0 !== current && !Lineup([$0]).needsYou.isEmpty }
	}

	var body: some View {
		Menu {
			// ⌃1 to ⌃9 choose them from the View menu.
			ForEach(desk.computers, id: \.id) { computer in
				Toggle(isOn: Binding(get: { current === computer }, set: { if $0 { workspace.sidebarComputer = computer.id } })) {
					Text(line(computer))
				}
			}
			if desk.computers.count > 1 {
				Toggle("All Computers", isOn: Binding(get: { current == nil }, set: { if $0 { workspace.sidebarComputer = nil } }))
			}
			Divider()
			Button("Add Computer…") { workspace.asking = .addComputer }
			if let current {
				Button("Rename \(current.name)…") {
					newName = current.name
					renaming = current
				}
				if case .away = current.condition { Button("Try Again") { Task { await current.retry() } } }
			}
			Button("Manage Computers…") { openSettings() }
		} label: {
			HStack(spacing: 6) {
				if !isSlim {
					Text(current?.name ?? "All Computers").font(.system(size: 13, weight: .semibold)).lineLimit(1)
				}
				if let current { ConditionDot(condition: current.condition) }
				if othersNeed { Circle().fill(Color.attention).frame(width: 7, height: 7).help("Another computer needs you") }
				Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.quiet)
			}
		}
		.menuStyle(.borderlessButton)
		.menuIndicator(.hidden)
		.fixedSize()
		.frame(maxWidth: .infinity, alignment: isSlim ? .center : .leading)
		.padding(.horizontal, isSlim ? 6 : 16)
		.padding(.vertical, 8)
		.help("Choose the computer, or add one")
		.alert("Rename \(renaming?.name ?? "")", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
			TextField("Name", text: $newName)
			Button("Rename") { if let renaming { desk.rename(renaming, to: newName) } }
			Button("Cancel", role: .cancel) {}
		} message: {
			Text("An empty name gives it back its own.")
		}
	}

	/// Its name, how it stands, and what waits there.
	private func line(_ computer: Computer) -> String {
		let state = switch computer.condition {
		case .live: "live"
		case .reconnecting: "connecting"
		case .away: "away"
		}
		let needs = Lineup([computer]).needsYou.count
		return needs == 0 ? "\(computer.name) · \(state)" : "\(computer.name) · \(state) · \(needs) need\(needs == 1 ? "s" : "") you"
	}
}

/// Live, reconnecting, or away.
struct ConditionDot: View {
	let condition: Computer.Condition

	var body: some View {
		Circle()
			.fill(color)
			.frame(width: 7, height: 7)
			.accessibilityLabel(label)
			.help(label)
	}

	private var color: Color {
		switch condition {
		case .live: .good
		case .reconnecting: .attention
		case .away: .bad
		}
	}

	private var label: String {
		switch condition {
		case .live: "Live"
		case .reconnecting: "Reconnecting"
		case .away(let reason): reason.map { "Away: \($0)" } ?? "Away"
		}
	}
}

private struct ComputerRow: View {
	let computer: Computer
	let isSlim: Bool

	var body: some View {
		HStack(spacing: 8) {
			Image(systemName: computer.place == .here ? "laptopcomputer" : "server.rack").font(.system(size: 12)).foregroundStyle(Color.quiet).frame(width: 22)
			if !isSlim {
				VStack(alignment: .leading, spacing: 1) {
					Text(computer.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.ink)
					if case .away(let reason) = computer.condition {
						Text(reason ?? "Away").font(.system(size: 11.5)).foregroundStyle(Color.quiet).lineLimit(2)
						Button("Try again") { Task { await computer.retry() } }.font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.accent).buttonStyle(.plain)
					}
				}
				Spacer(minLength: 0)
			}
			ConditionDot(condition: computer.condition)
		}
		.padding(.horizontal, 8)
		.padding(.vertical, 5)
		.accessibilityElement(children: .combine)
	}
}

/// A row: a tile with the first letter in its color, the name, a sign, its age, and one quiet line below.
/// Where a row of the list shows, for the hand that swipes: only what shows of it, inside the list's own room, not under
/// its head or foot. A row that moves to another section shows there before it goes here: it takes back only what it
/// told itself, else the row of the other section would not show.
private struct ShownRow: ViewModifier {
	let item: Item
	let workspace: Workspace
	@State private var told: CGRect?

	func body(content: Content) -> some View {
		content
			.onGeometryChange(for: CGRect?.self) { proxy in
				let own = CGRect(origin: .zero, size: proxy.size)
				guard let room = proxy.bounds(of: .scrollView), case let seen = own.intersection(room), !seen.isNull, seen.height > 0 else { return nil }
				let global = proxy.frame(in: .global)
				return seen.offsetBy(dx: global.minX, dy: global.minY)
			} action: { rect in
				told = rect
				workspace.rows[item] = rect
			}
			.onDisappear { if workspace.rows[item] == told { workspace.rows[item] = nil } }
	}
}

struct EntryRow: View {
	enum Place { case closed, open, focused }

	let entry: Lineup.Entry
	let place: Place
	var hasCursor = false
	var isSlim = false
	var showsComputer = false
	/// Named anew in place.
	var naming: Naming?
	/// Closes it, with Undo: the × that the pointer shows.
	var close: (() -> Void)?
	@State private var isHovered = false
	@FocusState private var isNaming: Bool

	/// The name typed in place of its name, and what is done with it: the name on Return, nothing on Esc.
	struct Naming {
		var name: Binding<String>
		var done: (String?) -> Void
	}

	var body: some View {
		let color = Color.own(entry.name)
		Group {
			if isSlim { tile.overlay(alignment: .topTrailing) { sign.offset(x: 5, y: -4) } } else { full }
		}
		.padding(.horizontal, isSlim ? 6 : 8)
		.padding(.vertical, isSlim ? 5 : 6)
		.background(ground(color), in: .rect(cornerRadius: 8, style: .continuous))
		.overlay { if hasCursor { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accent, lineWidth: 1.2) } }
		.contentShape(.rect)
		.onHover { isHovered = $0 }
		.help(isSlim ? "\(entry.name): \(line)" : "")
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(accessibilityText)
		.accessibilityAddTraits(.isButton)
		.accessibilityAddTraits(place == .focused ? .isSelected : [])
		.accessibilityAction(named: isTerminal ? "Close" : "End") { close?() }
	}

	private var full: some View {
		HStack(alignment: .top, spacing: 9) {
			tile
			VStack(alignment: .leading, spacing: 2) {
				HStack(alignment: .firstTextBaseline, spacing: 5) {
					if let naming {
						TextField("Its own name", text: naming.name)
							.textFieldStyle(.plain)
							.font(.system(size: 13, weight: .semibold))
							.focused($isNaming)
							.onAppear { isNaming = true }
							.onSubmit { naming.done(naming.name.wrappedValue) }
							.onKeyPress(.escape) {
								naming.done(nil)
								return .handled
							}
							// Clicked away, it stays as it was.
							.onChange(of: isNaming) { if !isNaming { naming.done(nil) } }
							.help("Return names it; an empty name gives it back its own. Esc leaves it.")
					} else {
						Text(entry.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(isAsking ? Color.attention : .ink).lineLimit(1)
					}
					// The rows of the first computer have no tag; those of the others a small one with its name.
					if showsComputer {
						Text(entry.computer.name)
							.font(.system(size: 10.5, weight: .medium))
							.foregroundStyle(Color.quiet)
							.lineLimit(1)
							.padding(.horizontal, 5)
							.frame(height: 16)
							.background(Color.raised, in: .capsule)
							.layoutPriority(-1)
					}
					if case .terminal(let terminal) = entry.kind, let command = terminal.command, command != entry.name {
						Text(command).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.faint).lineLimit(1)
					}
					sign
					if case .session(let session) = entry.kind, let supervisor = entry.computer.remote.supervisor(of: session) { SupervisedMark(name: supervisor) }
					Spacer(minLength: 4)
					if isHovered, let close {
						Button(action: close) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 16).contentShape(.rect) }
							.buttonStyle(.plain)
							.foregroundStyle(Color.quiet)
							.help(isTerminal ? "Close this terminal on \(entry.computer.name) (Delete). Undo for a few seconds." : "End this session on \(entry.computer.name) (Delete); it can be resumed. Undo for a few seconds.")
							.accessibilityLabel(isTerminal ? "Close" : "End")
					} else {
						Elapsed(since: entry.row.since).font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.faint)
					}
				}
				if case .session = entry.kind {
					Text(line).font(.system(size: 12)).foregroundStyle(isAsking ? Color.attention.opacity(0.9) : isNew ? .ink : .quiet).lineLimit(1)
				}
			}
		}
	}

	private var isTerminal: Bool { if case .terminal = entry.kind { true } else { false } }

	private var tile: some View {
		switch entry.kind {
		case .session(let session): SessionSign(label: session.label, size: 22, agent: session.agent)
		case .terminal(let terminal): SessionSign(label: OmpKit.Title(nil, name: terminal.title, folder: terminal.folder), size: 22)
		}
	}

	@ViewBuilder private var sign: some View {
		switch entry.row.sign {
		case .asks: Text("?").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.attention)
		case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Color.bad)
		case .works: Pulse(size: 6)
		case .new: Circle().fill(Color.accent).frame(width: 7, height: 7)
		case .nothing: EmptyView()
		}
	}

	private var isAsking: Bool { entry.row.sign == .asks }
	private var isNew: Bool { entry.row.sign == .new }
	private var hasReplied: Bool { entry.row.section == .replied }

	/// The question, the answer, what it does now, or what it is about.
	private var line: String { entry.row.quiet.isEmpty ? entry.row.place : entry.row.quiet }

	private func ground(_ color: Color) -> Color {
		if isAsking { return Color.attention.opacity(place == .focused ? 0.26 : 0.13) }
		if hasReplied, place == .closed { return Color.accent.opacity(isHovered ? 0.16 : 0.1) }
		switch place {
		case .focused: return color.opacity(0.2)
		case .open: return color.opacity(0.1)
		case .closed: return isHovered ? Color.ink.opacity(0.05) : .clear
		}
	}

	private var accessibilityText: String {
		let state =
			switch entry.row.sign {
			case .asks: "asks"
			case .failed: "stopped"
			case .works: "working"
			case .new: hasReplied ? "replied" : "finished, new"
			case .nothing: isTerminal ? "terminal" : "ready"
			}
		var parts = [entry.name, state]
		if !line.isEmpty { parts.append(line) }
		return parts.joined(separator: ", ")
	}
}

/// What is left of the account the sessions use, as two short bars.
private struct UsageFooter: View {
	let computer: Computer?

	var body: some View {
		let lines = providers
		VStack(spacing: 6) {
			ForEach(lines, id: \.provider) { line in
				HStack(spacing: 8) {
					Text(line.name).lineLimit(1).frame(width: 64, alignment: .leading)
					Bar(left: line.limit.left ?? 0).frame(height: 4)
					Text("\(Int(line.limit.left ?? 0))%").frame(width: 32, alignment: .trailing)
					if let resets = line.limit.resetsAt { Text(Self.until(resets)).frame(width: 46, alignment: .trailing) }
				}
				.font(.system(size: 11).monospacedDigit())
				.foregroundStyle(Color.quiet)
				.help("\(line.name): \(Int(line.limit.left ?? 0))% left of \(line.limit.label)\(line.accounts > 1 ? ", the best of \(line.accounts) accounts" : "")")
				.accessibilityElement(children: .ignore)
				.accessibilityLabel("\(line.name), \(line.limit.label): \(Int(line.limit.left ?? 0)) percent left")
			}
		}
		.padding(.horizontal, 18)
		.padding(.vertical, lines.isEmpty ? 0 : 14)
		.task(id: computer?.remote.isCurrent) { if computer?.remote.isCurrent == true { await computer?.remote.refreshUsage() } }
	}

	/// Each provider in use, with the window that ends first of the account sessions take next, as the shared core says.
	private var providers: [(provider: String, name: String, limit: Usage.Limit, accounts: Int)] {
		guard let remote = computer?.remote, let usage = remote.usage else { return [] }
		return (remote.usageLook?.inUse ?? []).compactMap { line in
			guard usage.accounts.indices.contains(Int(line.account)), usage.accounts[Int(line.account)].limits.indices.contains(Int(line.limit)) else { return nil }
			return (line.provider, line.name, usage.accounts[Int(line.account)].limits[Int(line.limit)], Int(line.accounts))
		}
	}

	static func short(_ label: String) -> String {
		label.replacing("hours", with: "h").replacing("Week", with: "week").replacing("7 Day", with: "week")
	}

	static func until(_ milliseconds: Double) -> String {
		let seconds = Int(milliseconds / 1000 - Date.now.timeIntervalSince1970)
		if seconds > 86400 { return Date(timeIntervalSince1970: milliseconds / 1000).formatted(.dateTime.weekday(.abbreviated)) }
		return Elapsed.text(max(0, seconds))
	}
}

extension Workspace {
	/// The computer of what has the keyboard, or the first one that is live.
	func focusedComputer(in desk: Desk) -> String {
		showing?.item?.computer ?? desk.computers.first { $0.remote.isCurrent }?.id ?? desk.computers.first?.id ?? Place.here.id
	}

	/// The panel for what is new, on the computer of what has the keyboard: the kind asked for, or the one used last.
	func startNew(in desk: Desk, kind: NewKind? = nil) {
		let last = UserDefaults.standard.string(forKey: "newKind").flatMap(NewKind.init) ?? .session
		creating = Creating(computer: focusedComputer(in: desk), kind: kind ?? last)
	}
}
