import OmpKit
import OmpRpc
import SwiftUI

extension Remote {
	/// How many agents work now, in all sessions.
	var runningAgents: Int { sessions.reduce(0) { $0 + $1.runningAgents } }
}

/// The Dynamic Island itself, drawn wider while agents work on the PC: two of their faces on one side of it, how many
/// they are on the other. A tap opens them. Without agents the island is just the island.
struct IslandWings: View {
	let remote: Remote
	/// The session on screen: its agents show their faces first.
	var current: Int?
	let open: () -> Void

	private var faces: [String] {
		let own = remote.sessions.filter { $0.pid == current } + remote.sessions.filter { $0.pid != current }
		return own.flatMap { ($0.agents ?? []).map(\.id) }
	}

	var body: some View {
		let count = remote.runningAgents
		let isOut = count > 0
		Button(action: open) {
			HStack(spacing: 0) {
				HStack(spacing: -11) {
					ForEach(Array(faces.prefix(2).enumerated()), id: \.offset) { Face(name: $1, size: 21).background(.black, in: .rect(cornerRadius: 8)) }
				}
				.frame(width: Stage.wing)
				Color.clear.frame(width: Stage.island.width)
				HStack(spacing: 5) {
					Text("\(count)").font(.system(size: 17, weight: .bold, design: .rounded)).contentTransition(.numericText(value: Double(count)))
					Pulse(size: 6)
				}
				.frame(width: Stage.wing)
			}
			.opacity(isOut ? 1 : 0)
			.frame(width: isOut ? Stage.island.width + Stage.wing * 2 : Stage.island.width - 4, height: Stage.island.height)
			.background(.black, in: .capsule)
			.contentShape(.capsule)
		}
		.buttonStyle(PressDown())
		.disabled(!isOut)
		.padding(.top, 14)
		.frame(maxWidth: .infinity, alignment: .top)
		.animation(.spring(duration: 0.5, bounce: 0.28), value: count)
		.environment(\.colorScheme, .dark)
		.foregroundStyle(.white)
		.sensoryFeedback(.impact(flexibility: .soft), trigger: isOut)
		.accessibilityLabel("\(count) agent\(count == 1 ? "" : "s") working")
		.accessibilityIdentifier("island")
		.accessibilityHidden(!isOut)
		.ignoresSafeArea(edges: .top)
	}
}
