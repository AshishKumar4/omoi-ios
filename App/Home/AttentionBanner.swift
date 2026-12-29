import OmpKit
import SwiftUI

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
