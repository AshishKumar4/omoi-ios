import OmpKit
import SwiftUI

/// Whether the owner is at this device. A window can stay in front on a Mac that nobody sits at; what comes then is not
/// read by standing there.
@MainActor enum Owner {
	static var isHere: () -> Bool = {
		#if os(macOS)
			// Of any kind: a key, the pointer, the wheel.
			CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 120
		#else
			true
		#endif
	}
}

/// The app is the one the owner looks at: on a Mac, this window of it.
@MainActor @propertyWrapper struct IsInFront: DynamicProperty {
	#if os(macOS)
		@Environment(\.controlActiveState) private var state
		var wrappedValue: Bool { state == .key }
	#else
		@Environment(\.scenePhase) private var phase
		var wrappedValue: Bool { phase == .active }
	#endif
}

/// Behind a session that shows: what comes of it is read, on every device, while the owner is before it. A view of its
/// own, so that what it stands behind is not made anew with every change of the list.
struct ReadsReplies: View {
	let remote: Remote
	let pid: Int
	/// It shows only in passing, as the keyboard goes through the list.
	var isPassing: @MainActor () -> Bool = { false }
	@IsInFront private var isInFront

	private struct News: Equatable {
		var since: Double
		var reply: HubSession.Reply?
	}

	var body: some View {
		let news = remote.sessions.first { $0.pid == pid }.map { News(since: $0.since, reply: $0.reply) }
		let isRead = isInFront && !isPassing()
		Color.clear.accessibilityHidden(true)
			.task(id: isRead ? news : nil) {
				guard isRead, news != nil else { return }
				while !Owner.isHere() { do { try await Task.sleep(for: .seconds(1)) } catch { return } }
				remote.look(at: pid)
			}
	}
}

/// A session answered the owner: told once, in the window they look at, for some seconds. A click or a tap opens it. The
/// answer stays first in the list until it is read.
struct ReplyBanner: View {
	let remotes: [Remote]
	/// Whether the session shows here already.
	let shows: (Remote, HubSession) -> Bool
	let open: (Remote, HubSession) -> Void
	@State private var told: Told?
	@State private var isHovered = false
	@IsInFront private var isInFront

	private struct Told: Identifiable {
		let remote: Remote
		let session: HubSession
		let row: Listed
		var id: String { "\(session.pid) \(row.since)" }
		/// Read, here or elsewhere, or the owner wrote again.
		@MainActor var isOver: Bool { !remote.listed.contains { $0.key == row.key && $0.section == .replied && $0.since == row.since } }
	}

	var body: some View {
		let shown = told.flatMap { $0.isOver ? nil : $0 }
		ZStack {
			if let shown {
				Button {
					told = nil
					open(shown.remote, shown.session)
				} label: { ReplyCard(session: shown.session, row: shown.row) }
					.buttonStyle(PressDown())
					.onHover { isHovered = $0 }
					.gesture(DragGesture(minimumDistance: 14).onEnded { if $0.translation.height < 0 || $0.translation.width > 0 { told = nil } })
					.transition(.move(edge: .top).combined(with: .opacity))
					.id(shown.id)
			}
		}
		.animation(.spring(duration: 0.45, bounce: 0.2), value: shown?.id)
		.sensoryFeedback(.success, trigger: shown?.id) { _, now in now != nil }
		.onChange(of: isInFront ? remotes.compactMap { $0.news.first?.since }.max() : nil, initial: true) { tell() }
		.task(id: shown.map { "\($0.id) \(isHovered)" }) {
			guard shown != nil, !isHovered else { return }
			do { try await Task.sleep(for: .seconds(8)) } catch { return }
			told = nil
		}
	}

	private func tell() {
		guard isInFront else { return }
		let news = remotes.flatMap { remote in remote.news.compactMap { row in remote.session(of: row).map { Told(remote: remote, session: $0, row: row) } } }
		for remote in remotes { if let newest = remote.news.first { remote.told(upTo: newest.since) } }
		if let next = news.filter({ !shows($0.remote, $0.session) }).max(by: { $0.row.since < $1.row.since }) { told = next }
	}
}

/// Who answered, and how the answer begins.
private struct ReplyCard: View {
	let session: HubSession
	let row: Listed

	#if os(macOS)
		private static let (tile, name, text, room, radius): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (30, 13, 12.5, 11, 14)
	#else
		private static let (tile, name, text, room, radius): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (38, 15.5, 14, 12, 22)
	#endif

	var body: some View {
		HStack(alignment: .top, spacing: Self.room) {
			SessionSign(label: session.label, size: Self.tile)
			VStack(alignment: .leading, spacing: 2) {
				HStack(alignment: .firstTextBaseline, spacing: 5) {
					Text(row.name).font(.text(Self.name, .bold)).foregroundStyle(Color.ink)
					Text("replied").font(.text(Self.name, .medium)).foregroundStyle(Color.accent)
				}
				.lineLimit(1)
				Text(row.quiet).font(.text(Self.text)).foregroundStyle(Color.quiet).lineLimit(2)
			}
			.multilineTextAlignment(.leading)
			Spacer(minLength: 0)
		}
		.padding(Self.room)
		.surface(.accent, radius: Self.radius)
		.background(Color.page, in: .rect(cornerRadius: Self.radius, style: .continuous))
		.shadow(color: .black.opacity(0.3), radius: 18, y: 8)
		.contentShape(.rect)
		.accessibilityElement(children: .combine)
		.accessibilityHint("Opens the conversation")
	}
}
