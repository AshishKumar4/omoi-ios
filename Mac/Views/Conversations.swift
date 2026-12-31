import AppKit
import OmpKit
import SwiftUI

/// The conversations of a part: the one it shows, and those it showed last, whole and out of sight. SwiftUI takes a view
/// apart when it goes and makes it anew when it comes back, which was most of a switch between two sessions; so each has
/// a hosting view of its own, that is only hidden.
struct Conversations: NSViewRepresentable {
	/// The session whose conversation shows; none while the part shows something else.
	let shown: (computer: Computer, pid: Int)?
	let part: UUID
	let workspace: Workspace
	let isFocused: Bool
	let keyboardAsked: Int

	func makeNSView(context _: Context) -> ConversationsView { ConversationsView() }

	func updateNSView(_ view: ConversationsView, context: Context) {
		view.show(shown.map { ConversationKey(computer: $0.computer, pid: $0.pid) }) { key in
			let id = UUID()
			return KeptConversation(key, draws: { workspace.draws($0, by: id, in: part, at: \.session) }) { conversation in
				OpenConversation(conversation: conversation, workspace: workspace)
					.modifier(PartInput(part: part, workspace: workspace))
					.environment(\.takesKeyboard, PartKeyboard { workspace.enter(part) })
					.tint(.accent)
			}
		}
		view.shown?.tell(isFocused: isFocused, keyboardAsked: keyboardAsked, activeState: context.environment.controlActiveState)
	}

	static func dismantleNSView(_ view: ConversationsView, coordinator _: ()) { view.close() }
}

/// Ids are only unique within one computer.
struct ConversationKey: Equatable {
	let computer: Computer
	let pid: Int

	static func == (one: Self, other: Self) -> Bool { one.computer === other.computer && one.pid == other.pid }
}

/// A conversation in a part, with all its view has: what is written, read and opened in it stays as it was left. What it
/// needs to know of the part is told here, each fact where it is read.
@MainActor @Observable final class KeptConversation {
	let key: ConversationKey
	/// Tells the menus what the part draws, this view among those it has.
	fileprivate let draws: (Closing.What?) -> Void
	fileprivate(set) var isShown = false
	/// Its part has the keyboard.
	private var isFocused = false
	/// It shows, in the part with the keyboard.
	var hasFocus: Bool { isShown && isFocused }
	private(set) var keyboardAsked = 0
	private(set) var activeState = ControlActiveState.inactive
	/// Until it is opened, a moment after it shows, the same one as it was left, not an empty part.
	private(set) var session: Session?
	/// The session its computer was told of, as long as it is on screen here.
	@ObservationIgnored private var opened: Session?
	@ObservationIgnored private(set) var host: ConversationHost!
	/// The look its rows were measured in.
	@ObservationIgnored fileprivate var look = Look.shared.measured

	fileprivate init(_ key: ConversationKey, draws: @escaping (Closing.What?) -> Void, content: (KeptConversation) -> some View) {
		(self.key, self.draws) = (key, draws)
		session = key.computer.remote.known(key.pid)
		host = ConversationHost(rootView: AnyView(content(self).coordinateSpace(.named(ConversationHost.space))))
	}

	fileprivate func tell(isFocused: Bool, keyboardAsked: Int, activeState: ControlActiveState) {
		if self.isFocused != isFocused { self.isFocused = isFocused }
		if self.keyboardAsked != keyboardAsked { self.keyboardAsked = keyboardAsked }
		if self.activeState != activeState { self.activeState = activeState }
	}

	/// Opened while it shows, closed when it does not: after the update of the views, which reads what this changes.
	fileprivate func follow() {
		RunLoop.main.perform(inModes: [.common]) { [self] in
			MainActor.assumeIsolated {
				if isShown, opened == nil {
					let session = key.computer.show(key.pid)
					opened = session
					if self.session !== session { self.session = session }
				} else if !isShown, let session = opened {
					opened = nil
					key.computer.hide(session)
					draws(nil)
				}
			}
		}
	}
}

/// The hosting view of one conversation. It has the size of its part, and asks for none.
final class ConversationHost: NSHostingView<AnyView> {
	/// Its coordinates, for what stands over the conversation at a text of it.
	static let space = "conversation"

	required init(rootView: AnyView) {
		super.init(rootView: rootView)
		sizingOptions = []
		safeAreaRegions = []
	}

	required init?(coder _: NSCoder) { nil }
}

final class ConversationsView: NSView {
	/// Those of this part, the one that shows too.
	private var kept: [KeptConversation] = []
	private(set) var shown: KeptConversation?
	/// Out of sight in any part, the longest one first.
	private static var resting: [(conversation: KeptConversation, of: ConversationsView)] = []
	/// How many of them stay.
	private static let most = 5

	override var isFlipped: Bool { true }

	func show(_ key: ConversationKey?, make: (ConversationKey) -> KeptConversation) {
		guard shown?.key != key else { return }
		if let shown { rest(shown) }
		shown = key.map { key in
			if let last = kept.first(where: { $0.key == key }) {
				if last.look == Look.shared.measured { return last }
				drop(last)
			}
			let conversation = make(key)
			kept.append(conversation)
			addSubview(conversation.host)
			return conversation
		}
		isHidden = shown == nil
		guard let shown else { return }
		Self.resting.removeAll { $0.conversation === shown }
		fit()
		shown.host.isHidden = false
		shown.isShown = true
		shown.follow()
	}

	/// Nothing of the part shows any more.
	func close() {
		shown = nil
		for conversation in kept { drop(conversation) }
	}

	private func rest(_ conversation: KeptConversation) {
		// The keyboard goes with the conversation, not to whatever stands next to it.
		if let window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: conversation.host) { window.makeFirstResponder(nil) }
		conversation.host.isHidden = true
		conversation.look = Look.shared.measured
		conversation.isShown = false
		conversation.follow()
		Self.resting.append((conversation, self))
		if Self.resting.count > Self.most, let oldest = Self.resting.first { oldest.of.drop(oldest.conversation) }
	}

	private func drop(_ conversation: KeptConversation) {
		kept.removeAll { $0 === conversation }
		Self.resting.removeAll { $0.conversation === conversation }
		conversation.isShown = false
		conversation.follow()
		conversation.host.removeFromSuperview()
		// Its view knows the conversation, and the conversation its view.
		conversation.host.rootView = AnyView(EmptyView())
	}

	override func setFrameSize(_ size: NSSize) {
		super.setFrameSize(size)
		fit()
	}

	private func fit() {
		// It has no room for a moment as its part is put in place: the conversation stays laid out as it was.
		if let host = shown?.host, bounds.width > 1, host.frame != bounds { host.frame = bounds }
	}

	override func hitTest(_ point: NSPoint) -> NSView? {
		let hit = super.hitTest(point)
		return hit === self ? nil : hit
	}
}

/// What a kept conversation shows, and what it tells: that it is read, and what the part draws.
private struct OpenConversation: View {
	let conversation: KeptConversation
	let workspace: Workspace

	/// None while it has no conversation: the computer could only be told a process, which can run another by then.
	private var drawn: Closing.What? {
		guard conversation.isShown, let session = conversation.session else { return nil }
		return session.sessionId.map { .session(pid: session.pid, sessionId: $0) }
	}

	var body: some View {
		Group {
			if let session = conversation.session {
				ConversationPane(computer: conversation.key.computer, session: session, workspace: workspace)
					// Let go meanwhile and opened again, it is another object: nothing of the old one stays.
					.id(ObjectIdentifier(session))
					.background { ReadsReplies(remote: conversation.key.computer.remote, pid: session.pid, session: session, isShown: conversation.key.computer.remote.freshness(of: session).isLive) { !conversation.isShown || workspace.preview != nil } }
			} else { Color.page }
		}
		// The object, not its facts: one that changes in the environment has every view below look at it.
		.environment(\.kept, conversation)
		.environment(\.keyboardAsked, conversation.keyboardAsked)
		.environment(\.controlActiveState, conversation.activeState)
		.onChange(of: drawn, initial: true) { _, now in conversation.draws(now) }
	}
}

private extension Look {
	/// What the heights of its rows depend on.
	var measured: String { "\(size) \(themes) \(detail)" }
}

extension EnvironmentValues {
	/// The conversation a view is in, which knows whether it shows and has the keyboard.
	@Entry var kept: KeptConversation?
}
