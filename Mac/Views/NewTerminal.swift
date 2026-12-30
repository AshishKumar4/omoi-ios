import OmpKit
import SwiftUI

/// A new tmux window on the computer, in a folder of its recent work or one typed in.
struct NewTerminalSheet: View {
	let computer: Computer
	let opened: (Terminal) -> Void
	@Environment(\.dismiss) private var dismiss
	@State private var recent = Fetched<RecentWork>()
	@State private var folder = ""
	@State private var starting = false
	@State private var problem: String?
	/// Closed by the user: a terminal that starts after that opens nowhere.
	@State private var isClosed = false

	var body: some View {
		SheetPage(title: "New terminal", note: computer.name, close: "Cancel") {
			VStack(alignment: .leading, spacing: 14) {
				TextField("Folder, such as ~/work/shop", text: $folder).plainInput().textFieldStyle(.roundedBorder).onSubmit(start)
				if let projects = recent.value?.projects, !projects.isEmpty {
					Heading("Recent folders")
					ForEach(projects.prefix(10), id: \.cwd) { project in
						Button { folder = project.cwd } label: {
							HStack {
								Text(project.cwd.split(separator: "/").last.map(String.init) ?? project.cwd).font(.system(size: 13, weight: .medium))
								Text(project.cwd).font(.system(size: 12)).foregroundStyle(Color.faint).lineLimit(1).truncationMode(.head)
								Spacer(minLength: 0)
							}
							.contentShape(.rect)
						}
						.buttonStyle(.plain)
					}
				}
				if let problem { Text(problem).font(.system(size: 12.5)).foregroundStyle(Color.bad) }
				Button(starting ? "Starting…" : "Start", action: start).buttonStyle(ProminentButton()).disabled(folder.isEmpty || starting || !computer.remote.isCurrent)
			}
		}
		.task { await recent.load(.recent, from: computer.remote) }
		.onDisappear { isClosed = true }
	}

	private func start() {
		guard !folder.isEmpty, !starting else { return }
		starting = true
		problem = nil
		Task {
			defer { starting = false }
			do {
				let started = try await computer.remote.ask(.startTerminal(in: folder), for: StartedTerminal.self)
				guard !isClosed else { return }
				dismiss()
				opened(started.terminal)
			} catch { problem = error.localizedDescription }
		}
	}
}
