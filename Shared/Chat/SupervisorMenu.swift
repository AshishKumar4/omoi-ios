import OmpKit
import SwiftUI

/// Who supervises a session: another one of its computer, or nobody. For its menu, in both apps.
struct SupervisorMenu: View {
	let session: HubSession
	let remote: Remote
	/// Why it could not be done.
	let failed: (String) -> Void

	var body: some View {
		if remote.features.contains("supervise"), let conversation = session.sessionId {
			Picker(selection: Binding(get: { session.supervisedBy }, set: { supervise(conversation, by: $0) })) {
				Text("Nobody").tag(String?.none)
				ForEach(remote.sessions.filter { $0.pid != session.pid && $0.sessionId != nil }) { Text($0.label.name).tag($0.sessionId) }
				// One that does not run now, so that the menu says what is so.
				if let by = session.supervisedBy, !remote.sessions.contains(where: { $0.sessionId == by }) { Text("A session not running now").tag(String?.some(by)) }
			} label: {
				Label("Supervised By", systemImage: "eye")
			}
			.pickerStyle(.menu)
		}
	}

	private func supervise(_ conversation: String, by supervisor: String?) {
		guard supervisor != session.supervisedBy else { return }
		Task {
			do { let _: NoData = try await remote.ask(.supervise(conversation, by: supervisor, prior: session.supervisedBy)) } catch { failed("\(session.label.name): \(error.localizedDescription)") }
		}
	}
}

extension Remote {
	/// The name of the session that supervises this one.
	func supervisor(of session: HubSession) -> String? {
		session.supervisedBy.map { by in sessions.first { $0.sessionId == by }?.label.name ?? "a session not running now" }
	}
}

/// Whose a supervised session is, beside its name.
struct SupervisedMark: View {
	let name: String

	var body: some View {
		HStack(spacing: 2) {
			Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .semibold))
			Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
		}
		.foregroundStyle(Color.faint)
		.layoutPriority(-1)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel("supervised by \(name)")
	}
}
