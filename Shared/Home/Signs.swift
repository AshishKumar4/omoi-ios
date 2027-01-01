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
	/// The agent its session runs, where that is not Omoi Agent.
	var agent: String?

	var body: some View {
		let color = Color.own(label.name)
		Group {
			if let icon = label.icon { Text(icon).font(.system(size: size * 0.5)) } else { Text(label.name.prefix(1).uppercased()).font(.system(size: size * 0.46, weight: .heavy, design: .rounded)).foregroundStyle(color) }
		}
		.frame(width: size, height: size)
		.background(LinearGradient(colors: [color.opacity(0.36), color.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: size * 0.31, style: .continuous))
		.overlay { RoundedRectangle(cornerRadius: size * 0.31, style: .continuous).strokeBorder(color.opacity(0.35), lineWidth: 0.8) }
		.overlay(alignment: .bottomTrailing) { if let agent { AgentSign(agent: agent, size: max(11, size * 0.42)).offset(x: size * 0.1, y: size * 0.1) } }
		.accessibilityHidden(true)
	}
}

/// The sign of an agent that is not Omoi Agent: its letter in its color, as the shared core gives them.
struct AgentSign: View {
	let agent: String
	var size: CGFloat = 18

	var body: some View {
		let mark = agentMark(agent: agent)
		let color = Color.of(Tint(rawValue: Int(mark.tint)) ?? .quiet)
		Text(mark.sign)
			.font(.system(size: size * 0.66, weight: .heavy, design: .rounded))
			.foregroundStyle(color)
			.frame(width: size, height: size)
			.background(Color.card, in: .circle)
			.overlay { Circle().strokeBorder(color.opacity(0.55), lineWidth: 0.8) }
	}
}

/// Which agent a new session runs: Omoi Agent, or one of those the computer offers. One that cannot start says why.
struct AgentChoice: View {
	let offers: [AgentOffer]
	@Binding var chosen: AgentOffer?

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			ScrollView(.horizontal) {
				HStack(spacing: 7) {
					chip(nil)
					ForEach(offers) { chip($0) }
				}
			}
			.scrollIndicators(.hidden)
			if let problem = chosen?.problem { Text(problem).font(.text(13)).foregroundStyle(Color.attention).fixedSize(horizontal: false, vertical: true) }
		}
	}

	private func chip(_ offer: AgentOffer?) -> some View {
		let isChosen = offer == chosen
		return Button { withAnimation(.snappy) { chosen = offer } } label: {
			HStack(spacing: 7) {
				if let offer { AgentSign(agent: offer.id, size: 17) } else { Image("Mark").resizable().frame(width: 15, height: 15) }
				Text(offer?.name ?? "Omoi Agent").font(.text(13.5, .semibold)).foregroundStyle(Color.ink)
			}
			.opacity(offer?.problem == nil || isChosen ? 1 : 0.5)
			.padding(.horizontal, 11)
			.frame(height: 32)
			.background(isChosen ? Color.accent.opacity(0.14) : Color.raised.opacity(0.6), in: .capsule)
			.overlay { Capsule().strokeBorder(isChosen ? Color.accent.opacity(0.6) : .hair, lineWidth: 0.8) }
			.contentShape(.capsule)
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(isChosen ? .isSelected : [])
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
