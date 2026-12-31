import OmpKit
import SwiftUI

extension EnvironmentValues {
	/// What shows is what is now. Where it is not, nothing that means "goes on" moves: no loop, no running clock.
	@Entry var isLive = true
}

extension View {
	/// What it shows stands still, and pale, while it is not live. A return within a blink is no news.
	func stands(_ freshness: Freshness) -> some View {
		let isLive = freshness.isLive
		return environment(\.isLive, isLive)
			.opacity(isLive ? 1 : 0.5)
			.animation(.smooth(duration: 0.3).delay(isLive ? 0 : Standing.grace), value: isLive)
	}
}

/// Says that what shows is not what is now, from when it is, and what is done about it; nothing while it is live. A tap
/// tries again at once.
struct Standing: View {
	let remote: Remote
	let freshness: Freshness
	@State private var phase = Phase.quiet

	private enum Phase { case quiet, told, long }
	/// Seconds until it says so, and until it is long.
	static let grace = 0.35
	private static let long = 8.0

	/// Why it goes no further by itself.
	private var refusal: String? { if case .refused(let why) = remote.state { why } else { nil } }

	var body: some View {
		ZStack {
			if phase != .quiet, !freshness.isLive {
				Button { Task { await remote.check() } } label: { line }
					.buttonStyle(.plain)
					.transition(.opacity.combined(with: .scale(scale: 0.96)))
					.accessibilityIdentifier("standing")
			}
		}
		// This one moves: it is what goes on.
		.environment(\.isLive, true)
		.animation(.smooth(duration: 0.25), value: phase)
		.task(id: freshness.isLive) {
			phase = .quiet
			guard !freshness.isLive, (try? await Task.sleep(for: .seconds(Self.grace))) != nil else { return }
			phase = .told
			guard (try? await Task.sleep(for: .seconds(Self.long))) != nil else { return }
			phase = .long
		}
	}

	private var line: some View {
		HStack(spacing: 9) {
			if refusal == nil { ProgressView().controlSize(.small).tint(.attention) } else { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(Color.attention) }
			VStack(alignment: .leading, spacing: 1) {
				HStack(spacing: 6) {
					Text(title).font(.text(14, .semibold)).foregroundStyle(Color.ink)
					age.font(.text(13)).foregroundStyle(Color.quiet)
				}
				if phase == .long, let problem = refusal ?? remote.problem, remote.state != .online { Text(problem).font(.text(12)).foregroundStyle(Color.quiet).lineLimit(2) }
			}
			.multilineTextAlignment(.leading)
			if phase == .long { Text("Try now").font(.text(13, .semibold)).foregroundStyle(Color.accent) }
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 8)
		.frame(minHeight: 36)
		.glassEffect(.regular.tint(.attention.opacity(0.16)).interactive(), in: .rect(cornerRadius: 18, style: .continuous))
		.contentShape(.rect(cornerRadius: 18))
		.accessibilityElement(children: .combine)
	}

	private var title: String {
		if refusal != nil { return "Not connected" }
		return switch freshness {
		case .live: ""
		case .catchingUp: phase == .long ? "Still catching up" : "Catching up"
		case .silent: "No answer from \(remote.name)"
		}
	}

	/// How old what shows is; how long the silence lasts.
	@ViewBuilder private var age: some View {
		switch freshness {
		case .live: EmptyView()
		case .catchingUp(let asOf):
			if let asOf { Ticking(of: asOf) { now in Self.age(of: asOf, at: now).map { "from \($0) ago" } ?? "" } }
		case .silent(let since): Ticking(of: since) { now in "for \(Elapsed.text(max(0, Int(now.timeIntervalSince(since)))))" }
		}
	}

	/// Under a minute, the age is no news.
	static func age(of asOf: Date, at now: Date = .now) -> String? {
		let seconds = Int(now.timeIntervalSince(asOf))
		return seconds < 60 ? nil : Elapsed.text(seconds)
	}
}
