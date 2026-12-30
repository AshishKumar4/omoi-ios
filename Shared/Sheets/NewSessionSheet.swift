import OmpKit
import SwiftUI

/// A new session starts with what it should do. Where is a chip, already on the latest project.
struct NewSessionSheet: View {
	let remote: Remote
	let opened: (Int) -> Void
	@Environment(\.dismiss) private var dismiss
	@State private var recent = Fetched<RecentWork>()
	@State private var task = ""
	@State private var folder: String?
	@State private var starting: String?
	/// Closed by the user: a session that starts after that opens nowhere.
	@State private var isClosed = false
	@State private var problem: String?
	@State private var askingFolder = false
	@State private var typedFolder = ""
	@FocusState private var isWriting: Bool

	private var chosen: String? { folder ?? recent.value?.projects.first?.cwd }
	private var folders: [String] {
		let known = (recent.value?.projects ?? []).prefix(14).map(\.cwd)
		return folder.map { chosen in known.contains(chosen) ? known : [chosen] + known } ?? known
	}

	var body: some View {
		SheetPage(title: "What should it do?", close: "Cancel") {
			VStack(alignment: .leading, spacing: 16) {
				TextField("Describe the work, or leave it empty", text: $task, axis: .vertical)
					.font(.text(19)).lineLimit(3...9).focused($isWriting).accessibilityIdentifier("task")
				ScrollView(.horizontal) {
					HStack(spacing: 8) {
						ForEach(folders, id: \.self) { path in
							Button(name(path)) { withAnimation(.snappy) { folder = path } }
								.font(.text(14.5, .semibold))
								.foregroundStyle(path == chosen ? Color.inverse : .ink)
								.padding(.horizontal, 14).frame(height: 36)
								.background(path == chosen ? Color.accent : .card, in: .capsule)
								.buttonStyle(.plain)
						}
						Button("Other folder", systemImage: "folder.badge.plus") { askingFolder = true }
							.labelStyle(.iconOnly).foregroundStyle(Color.ink).frame(width: 44, height: 36).background(Color.raised, in: .capsule).buttonStyle(.plain)
					}
					.padding(.horizontal, 22)
				}
				.scrollIndicators(.hidden)
				.padding(.horizontal, -22)
				.sensoryFeedback(.selection, trigger: chosen)
				if let problem { Text(problem).font(.meta).foregroundStyle(Color.bad) }
				Button { if let chosen { Task { await start(.start(in: chosen), id: "new", then: task) } } } label: {
					if starting == "new" { ProgressView().tint(.inverse) } else { Text(chosen.map { "Start in \(name($0))" } ?? "Start") }
				}
				.buttonStyle(ProminentButton())
				.disabled(chosen == nil || starting != nil)
			}
			if recent.value == nil { Waiting(fetched: recent) }
			if let sessions = recent.value?.sessions, !sessions.isEmpty {
				VStack(alignment: .leading, spacing: 4) {
					Heading("Or go on with").padding(.bottom, 6)
					ForEach(sessions, id: \.sessionId) { session in
						Button { Task { await start(.start(in: session.cwd, resuming: session.sessionId), id: session.sessionId, then: "") } } label: {
							HStack(spacing: 12) {
								VStack(alignment: .leading, spacing: 3) {
									Text(session.title).font(.text(16.5, .medium)).lineLimit(1)
									Text(name(session.cwd)).font(.text(13.5)).foregroundStyle(Color.faint)
								}
								Spacer(minLength: 0)
								if starting == session.sessionId { ProgressView() } else { Elapsed(since: session.at).font(.system(size: 13, design: .rounded)).foregroundStyle(Color.faint) }
							}
							.padding(.vertical, 9)
							.contentShape(.rect)
						}
						.buttonStyle(PressDown())
						.disabled(starting != nil)
					}
				}
			}
		}
		.scrollDismissesKeyboard(.interactively)
		.task { await recent.load(.recent, from: remote) }
		.onDisappear { isClosed = true }
		.alert("Folder on your PC", isPresented: $askingFolder) {
			TextField("/home/you/project", text: $typedFolder).plainInput()
			Button("Choose") { folder = typedFolder }.disabled(!typedFolder.hasPrefix("/"))
			Button("Cancel", role: .cancel) {}
		}
	}

	private func name(_ folder: String) -> String { folder.split(separator: "/").last.map(String.init) ?? folder }

	private func start(_ request: HubRequest, id: String, then message: String) async {
		starting = id
		problem = nil
		defer { starting = nil }
		do {
			let pid = try await remote.ask(request, for: Started.self).pid
			// It shows in the list once it can be opened.
			for _ in 0..<100 {
				if remote.sessions.contains(where: { $0.pid == pid && $0.controllable }) {
					if !message.allSatisfy(\.isWhitespace) { remote.session(pid).send(message) }
					// Closed meanwhile: the user has moved on, and it waits in the list.
					guard !isClosed else { return }
					dismiss()
					return opened(pid)
				}
				try await Task.sleep(for: .milliseconds(200))
			}
			problem = "The session started, but it is not ready yet. Look for it in the list."
		} catch { problem = error.localizedDescription }
	}
}
