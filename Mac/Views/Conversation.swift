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
	@State private var isAtEnd = true
	@State private var jump = 0
	@State private var isDropping = false
	@State private var width: CGFloat = 900

	private var row: HubSession? { computer.remote.sessions.first { $0.pid == session.pid } }
	private var label: OmpKit.Title { OmpKit.Title(session.status.title ?? row?.title, name: row?.name, folder: row?.folder ?? "Session") }
	private var freshness: Freshness { computer.remote.freshness(of: session) }
	private var canWrite: Bool { !session.hasEnded && row?.controllable != false }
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
			Transcript(session: session, kept: conversation, isAtEnd: $isAtEnd, jump: jump) { workspace.open(.agent(computer: computer.id, conversation: session.sessionId, pid: session.pid, agent: $0)) }
				// At what is selected, wherever it is scrolled to.
				.overlay { SelectionBubble() }
				.readsTexts { Recipient(conversation: conversation, source: "your reply", canWrite: canWrite, session: session) }
				.overlay(alignment: .bottom) { toTheEnd }
				.stands(freshness)
				.overlay(alignment: .top) { Standing(remote: computer.remote, freshness: freshness).padding(.top, 12) }
				.overlay { if session.turns.isEmpty { if session.isCurrent, !session.isAsking { fresh } else { ProgressView().controlSize(.small) } } }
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
		.onChange(of: session.outbox.count) { before, now in if now > before { jump += 1 } }
		// A file the conversation names opens beside it.
		.onAppear { Selecting.of(conversation, source: "your reply").opensFile = { open($0) } }
		.onChange(of: conversation) { _, now in Selecting.of(now, source: "your reply").opensFile = { open($0) } }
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
	/// the computer says it is there, as a folder where it is one. A path is read in the session's folder.
	private func open(_ file: FileLink) {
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

	private var fresh: some View {
		VStack(spacing: 12) {
			OmoiMark().scaleEffect(0.75)
			Text("What should it do?").font(.system(size: 20, weight: .bold))
			Text(row?.folder ?? "").font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.faint)
		}
	}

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
				if let row, let question = row.question { QuestionCard(computer: computer, pid: row.pid, question: question) }
				if row?.controllable == false {
					Label("Read only. Restart omp in this window to write to it from here.", systemImage: "eye").font(.system(size: 12.5)).foregroundStyle(Color.quiet)
				} else {
					Composer(session: session, computer: computer.id, host: Composer.Host(isHere: computer.place == .here, name: computer.name), name: label.name, names: names, yieldsKeyboard: row?.question != nil) {
						workspace.asking = .controls(computer: computer.id, pid: session.pid)
					}
					.environment(\.selecting, Selecting.of(conversation, source: "your reply"))
				}
			}
		}
	}

	@ViewBuilder private var toTheEnd: some View {
		if !isAtEnd {
			Button { jump += 1 } label: {
				Label(session.status.working == true && freshness.isLive ? "Live" : "Latest", systemImage: "arrow.down")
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
}
