import AppKit
import OmpKit
import OmpRpc
import SwiftUI

/// A session as a conversation, drawn with the iPhone's rows: what was said and done, what goes on now, and the line to
/// write in.
struct ConversationPane: View {
	let computer: Computer
	let session: Session
	let workspace: Workspace

	var body: some View {
		let row = computer.remote.sessions.first { $0.pid == session.pid }
		Opened(
			computer: computer, session: session, workspace: workspace,
			name: OmpKit.Title(session.status.title ?? row?.title, name: row?.name, folder: row?.folder ?? "Session").name,
			folder: row?.folder, question: row?.question, isReadOnly: row?.controllable == false,
			freshness: computer.remote.freshness(of: session))
	}
}

/// It is made anew only when one of these changes. What the session does, and what the computer's list says of this or
/// any other, changes all the time: that is read in the small views which show it. Read here, each change made the whole
/// of it anew, the message field too, which held up the frame after every message sent.
private struct Opened: View {
	let computer: Computer
	let session: Session
	let workspace: Workspace
	let name: String
	let folder: String?
	let question: Question?
	let isReadOnly: Bool
	let freshness: Freshness
	@State private var isDropping = false
	@State private var width: CGFloat = 900

	private var canWrite: Bool { !session.hasEnded && !isReadOnly }
	/// Comments on what was read belong to the conversation of that computer.
	private var conversation: String { "\(computer.id)/\(session.sessionId ?? "pid-\(session.pid)")" }

	/// Binds a text that comes back later to the draft shown now.
	private var keepsHere: @MainActor () -> @MainActor (String) -> Void {
		{ [computer, session] in
			let origin = Origin(computer: computer.id, session: session)
			return { origin.keep($0) }
		}
	}

	var body: some View {
		VStack(spacing: 0) {
			Said(session: session, kept: conversation, isLive: freshness.isLive) { workspace.open(.agent(computer: computer.id, conversation: session.sessionId, pid: session.pid, agent: $0)) }
				.readsTexts { Recipient(conversation: conversation, source: "your reply", canWrite: canWrite, session: session) }
				.stands(freshness)
				.overlay(alignment: .top) { Standing(remote: computer.remote, freshness: freshness).padding(.top, 12) }
				.overlay { Beginning(session: session, folder: folder) }
			foot
				.frame(maxWidth: Transcript.column)
				.padding(.horizontal, Transcript.side(for: width))
				.padding(.bottom, 14)
				.padding(.top, 6)
		}
		.background(Color.page)
		.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
		// A change that came too late for a waiting message, in the list or the dock, goes into the message field of the
		// conversation it began in.
		.environment(\.keepsInField, keepsHere)
		// A change that did not take (the agent had it, the PC said no, or its entry came in other words): its words go into
		// the field.
		.onChange(of: session.editsNotTaken, initial: true) { _, changes in
			for change in changes {
				// A message taken back brings its pictures too; a change of words alone has none to bring.
				Origin(computer: computer.id, session: session).keep(change.edit.text, pictures: (change.edit.images ?? []).map(\.data), why: change.why)
				session.forgetEditNotTaken(change.submission)
			}
		}
		// A file the conversation names opens beside it; the web as before.
		.environment(\.openURL, OpenURLAction { url in
			guard let link = FileLink(url) else { return .systemAction }
			open(link)
			return .handled
		})
		.environment(\.pictures, PictureSource(remote: computer.remote, session: session))
		// Pictures dropped anywhere on the conversation, the message field too, go with the message being written: read
		// from the drag's own pasteboard, as a paste is, also as files and promises of files.
		.overlay {
			DropArea(isTargeted: $isDropping, drop: canWrite ? { Origin(computer: computer.id, session: session).attach($0, on: Composer.Host(isHere: computer.place == .here, name: computer.name)) } : nil)
				.allowsHitTesting(false)
		}
		.overlay {
			if isDropping {
				RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.accent, lineWidth: 2).padding(8)
					.overlay(alignment: .bottom) {
						Label("Drop to add to your message", systemImage: "photo.badge.plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accent)
							.padding(.horizontal, 14).frame(height: 32).background(Color.card, in: .capsule).padding(.bottom, 110)
					}
					.allowsHitTesting(false)
			}
		}
	}

	/// A file the conversation names opens beside it: at once where a link or a step names it, and where code does, once
	/// the computer says it is there, as a folder where it is one. A path is read in the folder the session works in as it
	/// is clicked: the rows keep this action for longer than that folder stays the same.
	private func open(_ file: FileLink) {
		let row = computer.remote.sessions.first { $0.pid == session.pid }
		guard computer.remote.features.contains("files"), let path = computer.remote.whole(file.path, in: row?.cwd ?? row?.project) else { return NSSound.beep() }
		let id = computer.id
		guard file.isFound else { return workspace.openAside(.file(computer: id, path: path, lines: file.lines)) }
		Task {
			guard let found = (try? await computer.remote.stat([path]))?.first ?? nil else { return NSSound.beep() }
			workspace.openAside(found.isFolder ? .folder(computer: id, path: found.path) : .file(computer: id, path: found.path, lines: file.lines))
		}
	}

	/// What dictation spells as it is written: the names of this computer's sessions, folders and models.
	private func names() -> [String] { Set(computer.remote.sessions.flatMap { [$0.label.name, $0.folder, $0.model].compactMap(\.self) }).sorted() }

	@ViewBuilder private var foot: some View {
		VStack(spacing: 8) {
			if session.hasEnded {
				Text("Not running on \(computer.name). It goes on here once you resume it.").font(.system(size: 12.5)).foregroundStyle(Color.quiet)
			} else {
				Dock(session: session) { place in
					switch place {
					case .changes: workspace.asking = .changes(computer: computer.id, pid: session.pid)
					case .todos: workspace.asking = .todos(computer: computer.id, pid: session.pid)
					case .agents(let first):
						if let first { workspace.open(.agent(computer: computer.id, conversation: session.sessionId, pid: session.pid, agent: first)) } else { workspace.inspects = true }
					default: workspace.asking = .controls(computer: computer.id, pid: session.pid)
					}
				}
				if let question { QuestionCard(computer: computer, pid: session.pid, question: question) }
				if isReadOnly {
					Label("Read only. Restart omp in this window to write to it from here.", systemImage: "eye").font(.system(size: 12.5)).foregroundStyle(Color.quiet)
				} else {
					Composer(session: session, computer: computer.id, host: Composer.Host(isHere: computer.place == .here, name: computer.name), name: name, names: names, yieldsKeyboard: question != nil) {
						workspace.asking = .controls(computer: computer.id, pid: session.pid)
					}
					.environment(\.selecting, Selecting.of(conversation, source: "your reply"))
				}
			}
		}
	}
}

/// What was said and done, and the way back to its end.
private struct Said: View {
	let session: Session
	let kept: String
	let isLive: Bool
	let openAgent: (String) -> Void
	@State private var isAtEnd = true
	@State private var jump = 0

	var body: some View {
		Transcript(session: session, kept: kept, isAtEnd: $isAtEnd, jump: jump, openAgent: openAgent)
			// At what is selected, wherever it is scrolled to.
			.overlay { SelectionBubble() }
			.overlay(alignment: .bottom) { if !isAtEnd { toTheEnd } }
			.onChange(of: session.outbox.count) { before, now in if now > before { jump += 1 } }
	}

	private var toTheEnd: some View {
		Button { jump += 1 } label: {
			Label(session.status.working == true && isLive ? "Live" : "Latest", systemImage: "arrow.down")
				.font(.system(size: 12, weight: .semibold))
				.foregroundStyle(Color.accent)
				.padding(.horizontal, 12)
				.frame(height: 28)
				.glassEffect(.regular.interactive(), in: .capsule)
		}
		.buttonStyle(.plain)
		.padding(.bottom, 10)
		.accessibilityLabel("To the latest")
	}
}

/// What stands where nothing was said yet, or is not known yet.
private struct Beginning: View {
	let session: Session
	let folder: String?

	var body: some View {
		if session.turns.isEmpty {
			if session.isCurrent, !session.isAsking {
				VStack(spacing: 12) {
					OmoiMark().scaleEffect(0.75)
					Text("What should it do?").font(.system(size: 20, weight: .bold))
					Text(folder ?? "").font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.faint)
				}
			} else { ProgressView().controlSize(.small) }
		}
	}
}
