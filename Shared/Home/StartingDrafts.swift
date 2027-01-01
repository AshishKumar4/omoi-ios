import OmpKit
import SwiftUI

/// What was written for a session that was starting when the app ended, and is not in the list any more: it can start a
/// new session in its folder, or be let go. It never goes out by itself.
struct StartingDrafts: View {
	let remote: Remote
	/// Shows the session it started.
	let open: (Int) -> Void
	@State private var starting: StartingNote?
	@State private var problem: String?

	var body: some View {
		ForEach(remote.draftsForNewSessions, id: \.self) { note in
			VStack(alignment: .leading, spacing: 8) {
				Text("Not sent before the app ended").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.attention)
				Text(note.text).font(.system(size: 14)).foregroundStyle(Color.ink).lineLimit(3)
				if let folder = note.folder { Text(remote.short(folder)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.quiet) }
				if let problem, starting == nil { Text(problem).font(.system(size: 12)).foregroundStyle(Color.bad) }
				HStack {
					Button("Discard") { remote.discard(note) }.foregroundStyle(Color.quiet)
					Spacer()
					Button(starting == note ? "Starting…" : "New Session With It") { start(note) }
						.bold()
						.foregroundStyle(Color.accent)
						.disabled(starting != nil || note.folder == nil || !remote.isCurrent)
				}
				.font(.system(size: 13.5))
				.buttonStyle(.plain)
			}
			.padding(12)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(Color.card, in: .rect(cornerRadius: 14, style: .continuous))
			.accessibilityElement(children: .contain)
		}
	}

	private func start(_ note: StartingNote) {
		guard let folder = note.folder else { return }
		(starting, problem) = (note, nil)
		Task {
			defer { starting = nil }
			do {
				let started = try await remote.start(.start(in: folder), saying: note.text, images: note.images.map(\.data))
				remote.discard(note)
				open(started.pid)
			} catch { problem = error.localizedDescription }
		}
	}
}
