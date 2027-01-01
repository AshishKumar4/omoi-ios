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
	/// The conversation, where that is what shows; a terminal shows what is there.
	var session: Session?
	/// What shows is what is now.
	let isShown: Bool
	/// It shows only in passing, as the keyboard goes through the list.
	var isPassing: @MainActor () -> Bool = { false }
	@IsInFront private var isInFront

	private struct News: Equatable {
		var since: Double
		var reply: HubSession.Reply?
	}

	var body: some View {
		let news = remote.sessions.first { $0.pid == pid }.map { News(since: $0.since, reply: $0.reply) }
		let isRead = isInFront && isShown && !isPassing()
		Color.clear.accessibilityHidden(true)
			.task(id: isRead ? news : nil) {
				guard isRead, news != nil else { return }
				while !Owner.isHere() { do { try await Task.sleep(for: .seconds(1)) } catch { return } }
				// The list can tell of an answer before a slow line has brought it: it is read once it shows. An answer
				// whose entries tell no such time is there within seconds of its news all the same.
				if let session, let at = news?.reply?.at {
					for _ in 0..<40 where !session.shows(upTo: Date(timeIntervalSince1970: at / 1000)) {
						do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
					}
				}
				remote.look(at: pid)
			}
	}
}

/// A session answered the owner: told once, in the window they look at, for some seconds. A click or a tap opens it. The
/// answer stays first in the list until it is read. Several stand below each other, on a phone one after another.
struct ReplyBanner: View {
	let remotes: [Remote]
	/// Whether the session shows here already.
	let shows: (Remote, HubSession) -> Bool
	let open: (Remote, HubSession) -> Void
	@State private var told: [Told] = []
	@IsInFront private var isInFront

	#if os(macOS)
		private static let most = 3
	#else
		private static let most = 1
	#endif

	fileprivate struct Told: Identifiable {
		let remote: Remote
		let session: HubSession
		let row: Listed
		var id: String { "\(ObjectIdentifier(remote)) \(row.key) \(row.since)" }
		/// Read, here or elsewhere, or the owner wrote again.
		@MainActor var isOver: Bool { !remote.listed.contains { $0.key == row.key && $0.section == .replied && $0.since == row.since } }
	}

	var body: some View {
		let shown = told.filter { !$0.isOver }
		VStack(spacing: 8) {
			ForEach(shown) { item in
				ReplyCard(session: item.session, row: item.row) {
					forget(item)
					open(item.remote, item.session)
				} leave: { forget(item) }
					// Told once its card shows: one that waited behind it is still news for the next screen.
					.onAppear { item.remote.tell(item.row) }
					.transition(.move(edge: .top).combined(with: .opacity))
			}
		}
		.animation(.spring(duration: 0.45, bounce: 0.2), value: shown.map(\.id))
		.sensoryFeedback(.success, trigger: shown.last?.id) { _, now in now != nil }
		.onChange(of: isInFront ? remotes.flatMap { $0.news.map(\.since) } : [], initial: true) { tell() }
		// One read elsewhere makes room too.
		.onChange(of: shown.count) { tell() }
	}

	private func forget(_ item: Told) { told.removeAll { $0.id == item.id } }

	/// Only what has room gets a card: the rest stays news.
	private func tell() {
		guard isInFront else { return }
		told.removeAll(where: \.isOver)
		for remote in remotes {
			for row in remote.news {
				guard let session = remote.session(of: row) else { continue }
				if shows(remote, session) {
					remote.tell(row)
				} else if told.count < Self.most {
					let next = Told(remote: remote, session: session, row: row)
					if !told.contains(where: { $0.id == next.id }) { told.append(next) }
				}
			}
		}
	}
}

/// Who answered, and how the answer begins.
private struct ReplyCard: View {
	let session: HubSession
	let row: Listed
	let open: () -> Void
	let leave: () -> Void
	@State private var isHovered = false

	#if os(macOS)
		private static let (tile, name, text, room, radius): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (30, 13, 12.5, 11, 14)
	#else
		private static let (tile, name, text, room, radius): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) = (38, 15.5, 14, 12, 22)
	#endif

	var body: some View {
		Button(action: open) { card }
			.buttonStyle(PressDown())
			.onHover { isHovered = $0 }
			.gesture(DragGesture(minimumDistance: 14).onEnded { if $0.translation.height < 0 || $0.translation.width > 0 { leave() } })
			.task(id: isHovered) {
				guard !isHovered else { return }
				do { try await Task.sleep(for: .seconds(8)) } catch { return }
				leave()
			}
	}

	private var card: some View {
		HStack(alignment: .top, spacing: Self.room) {
			SessionSign(label: session.label, size: Self.tile, agent: session.agent)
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
