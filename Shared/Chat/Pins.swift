import OmpKit
import SwiftUI

/// What the user pinned for the agent and all its subagents (`/keep`), in order: each by its first line and when, whole
/// on a tap, with a way to unpin it. An unpin goes by place: until the pins change, or the session answered without
/// changing them, no other goes, so that two quick taps never drop a second pin.
struct PinList: View {
	let session: Session

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			ForEach(Array(session.pins.enumerated()), id: \.element) { index, pin in
				PinRow(pin: pin, canUnpin: session.isCurrent && !session.hasEnded && !session.isUnpinning) { session.unpin(index) }
			}
		}
	}
}

private struct PinRow: View {
	let pin: FollowPin
	let canUnpin: Bool
	let unpin: () -> Void
	@State private var isOpen = false

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			Button { withAnimation(.snappy) { isOpen.toggle() } } label: {
				HStack(alignment: .firstTextBaseline, spacing: 8) {
					Image(systemName: "pin.fill").font(.text(10, .bold)).foregroundStyle(Color.faint)
					Text(isOpen ? pin.text : firstLine).font(.text(13)).foregroundStyle(Color.ink).lineLimit(isOpen ? nil : 2).multilineTextAlignment(.leading)
					Spacer(minLength: 4)
					Text(when).font(.text(11.5).monospacedDigit()).foregroundStyle(Color.faint)
				}
				.contentShape(.rect)
			}
			.buttonStyle(.plain)
			.accessibilityHint(isOpen ? "Shows its first line" : "Shows all of it")
			if isOpen {
				HStack {
					Button("Copy", systemImage: "square.on.square") { Platform.copy(pin.text) }
					Spacer(minLength: 0)
					Button("Unpin", systemImage: "pin.slash", role: .destructive, action: unpin).disabled(!canUnpin)
				}
				.font(.text(12.5, .semibold))
				.buttonStyle(.borderless)
				.padding(.leading, 18)
			}
		}
		.padding(.vertical, 5)
	}

	private var firstLine: String { pin.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? pin.text }

	/// When it was pinned: the time today, else the day.
	private var when: String {
		let date = Date(timeIntervalSince1970: pin.at / 1000)
		return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.day().month())
	}
}
