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
