import OmpKit
import SwiftUI

/// What waits for the owner, the most urgent first.
enum Attention: Identifiable {
	/// A question that can be answered here.
	case question(HubSession)
	/// A question of a session that can only be answered on the PC.
	case asks(HubSession, String)
	case failed(HubSession, String)
	case signIn([Usage.Account])

	var id: String {
		switch self {
		case .question(let session): "q\(session.pid)"
		case .asks(let session, _): "a\(session.pid)"
		case .failed(let session, _): "f\(session.pid)"
		case .signIn: "s"
		}
	}

	@MainActor static func all(of remote: Remote) -> [Attention] {
		let questions = remote.sessions.filter { $0.status == .asking }.sorted { $0.since < $1.since }.map { session in
			session.question == nil ? Attention.asks(session, session.asks ?? "It waits for an answer") : .question(session)
		}
		let failures = remote.sessions.compactMap { session in session.problem.map { Attention.failed(session, $0) } }
		let expired = (remote.usage?.accounts ?? []).filter { $0.problem != nil && !$0.held && $0.isKey != true }
		return questions + failures + (expired.isEmpty ? [] : [.signIn(expired)])
	}
}

/// One line that says what happened, on the color of how urgent it is.
struct AttentionLine: View {
	let icon: String
	let color: Color
	let title: String
	let detail: String
	var since: Double?

	var body: some View {
		HStack(spacing: 12) {
			Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundStyle(color).frame(width: 36, height: 36).background(color.opacity(0.18), in: .circle)
			VStack(alignment: .leading, spacing: 2) {
				Text(title).font(.text(15.5, .bold)).foregroundStyle(Color.ink).lineLimit(1)
				Text(detail).font(.text(14)).foregroundStyle(Color.quiet).lineLimit(2)
			}
			.multilineTextAlignment(.leading)
			Spacer(minLength: 0)
			if let since { Elapsed(since: since).font(.mono(12.5, .semibold)).foregroundStyle(color) }
		}
		.padding(12)
		.surface(color, radius: 22)
		.contentShape(.rect)
	}
}

/// In a conversation: another session needs the owner. It comes down from the island, and a tap leads there.
struct AttentionBanner: View {
	let remote: Remote
	/// The session on screen, which shows its own.
	let current: Int
	let open: (Attention) -> Void
	@State private var dismissed: Set<String> = []

	var body: some View {
		let next = Attention.all(of: remote).first { item in
			if dismissed.contains(item.id) { return false }
			return switch item {
			case .question(let session), .asks(let session, _), .failed(let session, _): session.pid != current
			case .signIn: false
			}
		}
		ZStack {
			if let next {
				Button { open(next) } label: { line(next) }
					.buttonStyle(PressDown())
					.background(Color.page, in: .rect(cornerRadius: 22, style: .continuous))
					.shadow(color: .black.opacity(0.35), radius: 22, y: 10)
					.gesture(DragGesture(minimumDistance: 14).onEnded { if $0.translation.height < 0 { dismissed.insert(next.id) } })
					.transition(.move(edge: .top).combined(with: .opacity))
					.id(next.id)
			}
		}
		.padding(.horizontal, 12)
		.animation(.spring(duration: 0.45, bounce: 0.2), value: next?.id)
		.sensoryFeedback(.warning, trigger: next?.id) { _, now in now != nil }
	}

	@ViewBuilder private func line(_ item: Attention) -> some View {
		switch item {
		case .question(let session): AttentionLine(icon: "questionmark", color: .attention, title: "\(session.label.name) asks you", detail: session.question?.title ?? "", since: session.since)
		case .asks(let session, let question): AttentionLine(icon: "questionmark", color: .attention, title: "\(session.label.name) asks on your PC", detail: question, since: session.since)
		case .failed(let session, let problem): AttentionLine(icon: "exclamationmark.triangle.fill", color: .bad, title: "\(session.label.name) stopped", detail: problem, since: session.since)
		case .signIn: EmptyView()
		}
	}
}
