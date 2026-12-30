import OmpKit
import SwiftUI

/// A terminal of the PC on the phone: one pane fills the screen, the keys a phone lacks are in a row above the keyboard,
/// and the user's tmux keys are there in words. One that was there already is looked at as it is; one started here has
/// the phone's size.
struct TerminalStage: View {
	let remote: Remote
	let terminalID: String
	/// The pane shown first: a session's own, or the window's active one.
	let paneID: String?
	/// Started on this phone: it has the phone's size from the start, and the keyboard is up.
	let startedHere: Bool
	/// Shows another window of the PC in place of this one.
	var go: (Terminal) -> Void = { _ in }
	@Environment(\.dismiss) private var dismiss
	@Environment(\.scenePhase) private var phase
	@Environment(\.openURL) private var openURL
	@State private var control: TerminalControl
	@State private var model = TerminalScreenModel()
	@State private var latch = KeyLatch()
	/// The pane on the screen, once the user went to another one.
	@State private var shown: String?
	@State private var screen: Screen?
	@AppStorage("terminal.fontSize") private var fontSize = 12.0

	init(remote: Remote, terminalID: String, paneID: String?, startedHere: Bool, go: @escaping (Terminal) -> Void = { _ in }) {
		(self.remote, self.terminalID, self.paneID, self.startedHere, self.go) = (remote, terminalID, paneID, startedHere, go)
		_control = State(initialValue: TerminalControl(remote: remote))
	}

	private var terminal: Terminal? { remote.terminals.first { $0.id == terminalID } }
	private var pane: Terminal.Pane? { terminal.flatMap { terminal in terminal.panes.first { $0.id == (shown ?? paneID) } ?? terminal.activePane } }
	private var keys: TmuxKeys { control.keys }

	var body: some View {
		VStack(spacing: 0) {
			ZStack {
				Color(platform: TerminalColors.background)
				if let screen { TerminalScreen(screen: screen, model: model, fontSize: fontSize, typed: type, stepped: { control.shows($0) }, zoomed: { fontSize = $0 }) }
			}
			.overlay(alignment: .top) { condition }
			.overlay(alignment: .bottomTrailing) { if model.isBack { toTheEnd } }
			.overlay(alignment: .bottom) { if let notice = keys.notice { Notice(text: notice) { keys.say(nil) }.padding(.bottom, 12) } }
			.padding(.top, Stage.top - 4)
			KeyRow(latch: latch, bindings: keys.bindings, hasKeyboard: model.hasKeyboard, send: type, tmux: act, paste: paste) {
				if model.hasKeyboard { model.hideKeyboard() } else { model.showKeyboard() }
			}
		}
		.background(Color(platform: TerminalColors.background).ignoresSafeArea())
		.overlay(alignment: .top) { band }
		.ownHead()
		// A terminal has the whole screen; the way back is at its top.
		.toolbarVisibility(.hidden, for: .tabBar)
		.statusBarHidden()
		.persistentSystemOverlays(.hidden)
		.asks(for: control)
		.confirmationDialog("Open this address?", isPresented: Binding(get: { model.link != nil }, set: { if !$0 { model.link = nil } }), titleVisibility: .visible, presenting: model.link) { link in
			Button("Open") { openURL(link) }
		} message: { link in
			Text(link.absoluteString)
		}
		.task(id: pane?.id) { await show(pane) }
		.task(id: [remote.isCurrent ? "on" : "off", terminal?.server ?? ""]) { if let terminal { await keys.load(for: terminal, from: remote) } }
		.onAppear { model.isOnScreen = true }
		// Leaving gives the size back, and nothing of it runs in the background.
		.onDisappear {
			model.isOnScreen = false
			screen?.close()
		}
		.onChange(of: phase) { _, phase in
			switch phase {
			case .background: screen?.close()
			case .active: if let screen, screen.view == nil, screen.ended == nil { screen.reopen() }
			default: break
			}
		}
		.onChange(of: screen?.lost) { keys.say("Not sent: the connection broke as it went.") }
	}

	// MARK: Parts

	private var band: some View {
		Ears {
			HStack(spacing: 2) {
				EarButton(title: "Back", icon: "chevron.left") { dismiss() }.padding(.leading, -12)
				VStack(alignment: .leading, spacing: 0.5) {
					Text(terminal?.title ?? "Terminal").font(.system(size: 15.5, weight: .bold)).foregroundStyle(Color.own(terminal?.title ?? "")).lineLimit(1).minimumScaleFactor(0.75)
					Text(terminal.map { remote.short($0.cwd) } ?? "").font(.system(size: 11.5)).foregroundStyle(Color.quiet).lineLimit(1)
				}
			}
		} right: {
			HStack(spacing: 2) {
				if let terminal, terminal.panes.count > 1 {
					Button { step(1) } label: { PaneMap(terminal: terminal, shown: pane?.id).frame(width: 34, height: 22).earTouch(.trailing) }
						.buttonStyle(.plain)
						.accessibilityLabel("Pane \((terminal.panes.firstIndex { $0.id == pane?.id } ?? 0) + 1) of \(terminal.panes.count). Next pane")
						.gesture(DragGesture(minimumDistance: 16).onEnded { step($0.translation.width < 0 ? 1 : -1) })
				}
				Menu { menu } label: {
					Image(systemName: "ellipsis.circle").font(.system(size: 19, weight: .semibold)).foregroundStyle(Color.ink).earTouch(.trailing)
				}
				.accessibilityLabel("Terminal")
			}
		}
		.ignoresSafeArea(edges: .top)
	}

	@ViewBuilder private var menu: some View {
		if let screen, !screen.sizes, screen.view != nil { Button("Fit to This iPhone", systemImage: "iphone") { screen.takeSize() } }
		Button("Larger Text", systemImage: "textformat.size.larger") { fontSize = min(fontSize + 1, 26) }
		Button("Smaller Text", systemImage: "textformat.size.smaller") { fontSize = max(fontSize - 1, 7) }
		if let terminal {
			Button("Rename…", systemImage: "pencil") { control.renaming = .init(id: terminal.id, name: terminal.name ?? terminal.title) }
			Button("Close Terminal…", systemImage: "xmark", role: .destructive) { control.askToClose(terminal, screen: screen) }
		}
	}

	/// What the screen waits for, or why it shows no program: one line at its top, or in its middle when nothing is left.
	@ViewBuilder private var condition: some View {
		if terminal == nil, remote.isCurrent {
			Gone(text: "This terminal is closed.", action: ("Back", { dismiss() }))
		} else if let ended = screen?.ended {
			Gone(text: ended == "closed" ? "This pane is closed." : ended == "changed" ? "It runs something else now." : ended, action: ended == "closed" ? nil : ("Show It Again", { screen?.reopen(pane) }))
		} else if !remote.isCurrent {
			WaitLine(text: "\(remote.name) is not reached. Nothing typed is sent until it is back.", busy: false)
		} else if let screen, !screen.hasShown {
			WaitLine(text: "Opening the terminal", busy: true)
		} else if let screen, let fits = model.fits, !screen.sizes, screen.columns > fits.columns {
			Button { screen.takeSize() } label: {
				HStack(spacing: 6) {
					Text("At the size of your PC").foregroundStyle(Color.quiet)
					Text("Fit to this iPhone").foregroundStyle(Color.accent).bold()
				}
				.font(.text(12.5))
				.padding(.horizontal, 12)
				.frame(height: 30)
				.background(Color.card.opacity(0.92), in: .capsule)
			}
			.buttonStyle(.plain)
			.padding(.top, 8)
		}
	}

	private var toTheEnd: some View {
		Button { model.toTheEnd() } label: {
			Label("Latest", systemImage: "arrow.down")
				.font(.system(size: 12, weight: .semibold))
				.foregroundStyle(Color.accent)
				.padding(.horizontal, 12)
				.frame(height: 30)
				.glassEffect(.regular.interactive(), in: .capsule)
		}
		.buttonStyle(.plain)
		.padding(12)
		.accessibilityLabel("To the latest")
	}

	// MARK: What it does

	/// The pane's screen, made anew for another pane: started here, it has the phone's size.
	private func show(_ pane: Terminal.Pane?) async {
		guard let pane else { return }
		if screen?.pane.id == pane.id { return }
		screen?.close()
		screen = Screen(pane, in: remote, sizes: startedHere)
		guard startedHere else { return }
		// Ready to type at once, once the screen is in its window.
		try? await Task.sleep(for: .milliseconds(350))
		model.showKeyboard()
	}

	/// What was typed, with Ctrl and Alt of the row, through the user's tmux keys to the program. Behind a command of
	/// those keys it waits for the pane where tmux left the keys; here, where one pane shows at a time, it goes only
	/// if that is this one, and otherwise is dropped where the user sees it.
	private func type(_ input: ScreenInput) {
		let input = latch.apply(to: input)
		guard let screen else { return }
		let panes = TerminalControl.Panes(screen: { named in screen.pane.named == named ? screen : nil }, focus: { _ in }, act: { action, _ in act(action) })
		if !control.type(input, in: screen, panes: panes) { refused() }
	}

	private func send(_ input: ScreenInput) {
		if screen?.send([input]) != true { refused() }
	}

	private func refused() {
		keys.say(remote.isCurrent ? "Not sent: the terminal is not open yet." : "Not sent: \(remote.name) is not reached.")
	}

	private func paste(_ text: String) {
		guard !text.isEmpty else { return }
		type(.paste(text))
	}

	private func act(_ action: TmuxKeys.Action) {
		guard let terminal, let screen else { return }
		control.act(action, on: screen, of: terminal) { [model, go] other in
			// Only while this screen is still the one shown.
			if model.isOnScreen { go(other) }
		} own: { action in
			switch action {
			case .sendPrefix: if let prefix = keys.bindings?.prefix { send(.key(prefix)) }
			case .sidebar: dismiss()
			case .copyMode: model.hideKeyboard()
			default: break
			}
		}
	}

	/// The next pane of the window, or the one before.
	private func step(_ by: Int) {
		guard let terminal, terminal.panes.count > 1 else { return }
		let here = terminal.panes.firstIndex { $0.id == pane?.id } ?? 0
		// What waits behind a command is not for the pane the user goes to.
		control.moved()
		shown = terminal.panes[(here + by + terminal.panes.count) % terminal.panes.count].id
	}
}

/// The panes of a window as tmux lays them out, small, the one on the screen filled.
private struct PaneMap: View {
	let terminal: Terminal
	let shown: String?

	var body: some View {
		Canvas { context, size in
			guard let layout = TmuxLayout(terminal.layout), layout.size.width > 0, layout.size.height > 0 else { return }
			let scale = CGSize(width: size.width / CGFloat(layout.size.width), height: size.height / CGFloat(layout.size.height))
			for pane in terminal.panes {
				guard let number = pane.id.split(separator: "%").last.flatMap({ Int($0) }), let place = layout.panes[number] else { continue }
				let rect = CGRect(x: CGFloat(place.x) * scale.width, y: CGFloat(place.y) * scale.height, width: CGFloat(place.width) * scale.width, height: CGFloat(place.height) * scale.height).insetBy(dx: 0.75, dy: 0.75)
				let shape = Path(roundedRect: rect, cornerRadius: 2.5)
				if pane.id == shown { context.fill(shape, with: .color(.accent)) } else { context.stroke(shape, with: .color(.quiet), lineWidth: 1.2) }
			}
		}
	}
}

/// A line at the top of the screen, while it waits.
private struct WaitLine: View {
	let text: String
	let busy: Bool

	var body: some View {
		HStack(spacing: 8) {
			if busy { ProgressView().controlSize(.small) }
			Text(text).lineLimit(2)
		}
		.font(.text(12.5))
		.foregroundStyle(Color.quiet)
		.padding(.horizontal, 12)
		.padding(.vertical, 6)
		.background(Color.card.opacity(0.92), in: .capsule)
		.padding(.top, 8)
		.padding(.horizontal, 16)
	}
}

/// No program to show, and what can be done.
private struct Gone: View {
	let text: String
	let action: (String, () -> Void)?

	var body: some View {
		VStack(spacing: 12) {
			Text(text).font(.text(15)).foregroundStyle(Color.quiet)
			if let action { Button(action.0, action: action.1).buttonStyle(.bordered) }
		}
		.padding(20)
		.background(Color.card, in: .rect(cornerRadius: 16, style: .continuous))
		.frame(maxHeight: .infinity)
	}
}

/// What the user should know, for a moment.
private struct Notice: View {
	let text: String
	let close: () -> Void

	var body: some View {
		Button(action: close) {
			Text(text).font(.text(13)).foregroundStyle(Color.ink).padding(.horizontal, 14).frame(minHeight: 34)
				.background(Color.card, in: .capsule)
		}
		.buttonStyle(.plain)
		.task {
			try? await Task.sleep(for: .seconds(4))
			close()
		}
	}
}
