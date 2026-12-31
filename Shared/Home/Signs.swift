import OmpKit
import OmpRpc
import SwiftUI

extension Remote {
	/// How many agents work now, in all sessions.
	var runningAgents: Int { sessions.reduce(0) { $0 + $1.runningAgents } }
}

extension FollowAgent {
	var isRunning: Bool { status == .running || status == .pending }
}

/// The sign of a session: its icon on the color its name has everywhere.
struct SessionSign: View {
	let label: OmpKit.Title
	var size: CGFloat = 42

	var body: some View {
		let color = Color.own(label.name)
		Group {
			if let icon = label.icon { Text(icon).font(.system(size: size * 0.5)) } else { Text(label.name.prefix(1).uppercased()).font(.system(size: size * 0.46, weight: .heavy, design: .rounded)).foregroundStyle(color) }
		}
		.frame(width: size, height: size)
		.background(LinearGradient(colors: [color.opacity(0.36), color.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: size * 0.31, style: .continuous))
		.overlay { RoundedRectangle(cornerRadius: size * 0.31, style: .continuous).strokeBorder(color.opacity(0.35), lineWidth: 0.8) }
		.accessibilityHidden(true)
	}
}

struct Bar: View {
	let left: Double

	@MainActor static func color(_ left: Double) -> Color { left < 10 ? .bad : left < 25 ? .attention : .good }

	var body: some View {
		GeometryReader { space in
			Capsule().fill(Color.hair).overlay(alignment: .leading) { Capsule().fill(Self.color(left)).frame(width: max(space.size.height, space.size.width * left / 100)) }
		}
	}
}

extension HubSession {
	/// What works now: its own turn's tool, else its agents, else its commands.
	var kind: Step.Kind { Step.Kind(tool: doing ?? (status == .working ? "" : runningAgents > 0 ? "task" : "bash")) }
	var signIcon: String { doing == "thinking" ? "sparkles" : doing == "writing" ? "text.alignleft" : kind.icon }
	@MainActor var signColor: Color { doing == "thinking" ? .of(.magenta2) : doing == "writing" ? .accent : kind.color }
}
