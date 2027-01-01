import OmpKit
import SwiftUI

/// What the user pinned for the agent and all its subagents (`/keep`), in order: each by its first line and when, whole
/// on a tap, with a way to unpin it where the computer drops pins. A pin is dropped by when it was pinned: two taps, or
/// two devices, that drop the same one drop that one.
struct PinList: View {
	let remote: Remote
	let session: Session

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			ForEach(session.pins, id: \.self) { pin in
				PinRow(pin: pin, unpin: remote.features.contains("pins") && session.isCurrent && !session.hasEnded ? { try await remote.unpin(pin, of: session.pid) } : nil)
			}
		}
	}
}

private struct PinRow: View {
	let pin: FollowPin
	/// None where the computer drops no pins.
	let unpin: (() async throws -> Void)?
	@State private var isOpen = false
	/// It was asked to go, and has not yet: the next pins tell.
	@State private var goes = false
	@State private var problem: String?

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
					if let problem { Text(problem).foregroundStyle(Color.bad).lineLimit(2) }
					if let unpin {
						Button("Unpin", systemImage: "pin.slash", role: .destructive) {
							goes = true
							problem = nil
							Task {
								do { try await unpin() } catch {
									goes = false
									problem = error.localizedDescription
								}
							}
						}
						.disabled(goes)
					}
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
