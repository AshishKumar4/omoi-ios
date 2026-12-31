import AppKit
import OmpKit
import UserNotifications

/// What the owner learns while they look at something else: the number of questions and unread answers on the Dock's
/// icon, and a notification of each answer, which a click opens. In front, the window tells it itself (`ReplyBanner`).
@MainActor final class Outside: NSObject, UNUserNotificationCenterDelegate {
	private let desk: Desk
	private let center = UNUserNotificationCenter.current()
	/// The notifications that stand, by session, with the answer each is of.
	private var standing: [String: Double] = [:]

	init(desk: Desk) {
		self.desk = desk
		super.init()
		center.delegate = self
		watch()
	}

	private func watch() {
		withObservationTracking { update() } onChange: { [weak self] in Task { @MainActor in self?.watch() } }
	}

	private func update() {
		let rows = desk.computers.flatMap { computer in computer.remote.listed.filter { $0.section == .asks || $0.section == .replied }.map { (computer, $0) } }
		let badge = rows.isEmpty ? nil : "\(rows.count)"
		if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }
		let unread = Dictionary(uniqueKeysWithValues: rows.filter { $0.1.section == .replied }.map { (Self.name($0.0, $0.1), $0.1.since) })
		// Read, here or on another device.
		let over = standing.filter { unread[$0.key] != $0.value }.map(\.key)
		if !over.isEmpty {
			center.removeDeliveredNotifications(withIdentifiers: over)
			for name in over { standing[name] = nil }
		}
		guard !NSApp.isActive else { return }
		for computer in desk.computers {
			for row in computer.remote.news { tell(row, on: computer) }
		}
	}

	private static func name(_ computer: Computer, _ row: Listed) -> String { "\(computer.id) \(row.key)" }

	private func tell(_ row: Listed, on computer: Computer) {
		computer.remote.tell(row)
		guard let session = computer.remote.session(of: row) else { return }
		let content = UNMutableNotificationContent()
		content.title = "\(row.name) replied"
		content.body = row.quiet
		content.sound = .default
		content.userInfo = ["computer": computer.id, "pid": session.pid, "conversation": session.sessionId ?? ""]
		let name = Self.name(computer, row)
		standing[name] = row.since
		Task {
			// macOS asks the owner once. Without their leave, the Dock's icon says it.
			let isAllowed = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true
			// Read while macOS asked: there is nothing to tell any more.
			guard standing[name] == row.since else { return }
			guard isAllowed else { return _ = NSApp.requestUserAttention(.informationalRequest) }
			try? await center.add(UNNotificationRequest(identifier: name, content: content, trigger: nil))
			if standing[name] != row.since { center.removeDeliveredNotifications(withIdentifiers: [name]) }
		}
	}

	nonisolated func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
		let info = response.notification.request.content.userInfo
		guard let computer = info["computer"] as? String, let pid = info["pid"] as? Int, let conversation = info["conversation"] as? String else { return }
		await MainActor.run {
			desk.asked = .session(computer: computer, conversation: conversation.isEmpty ? nil : conversation, pid: pid)
			NSApp.activate()
		}
	}
}
