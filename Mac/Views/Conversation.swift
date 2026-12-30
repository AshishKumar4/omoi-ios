import OmpKit
import OmpRpc
import SwiftUI

/// A session as a conversation, drawn with the iPhone's rows: what was said and done, what goes on now, and the line to
/// write in.
struct ConversationPane: View {
	let computer: Computer
	let session: Session
	let workspace: Workspace
	/// This part has the keyboard.
	let isFocused: Bool
	@State private var isAtEnd = true
	@State private var jump = 0
	@State private var isDropping = false

	private var row: HubSession? { computer.remote.sessions.first { $0.pid == session.pid } }
	private var label: OmpKit.Title { OmpKit.Title(session.status.title ?? row?.title, name: row?.name, folder: row?.folder ?? "Session") }
	private var canWrite: Bool { !session.hasEnded && row?.controllable != false }
	/// Comments on what was read belong to the conversation of that computer.
	private var conversation: String { "\(computer.id)/\(session.sessionId ?? "pid-\(session.pid)")" }

	var body: some View {
		VStack(spacing: 0) {
			Transcript(session: session, isAtEnd: $isAtEnd, jump: jump) { workspace.asking = .agents(computer: computer.id, pid: session.pid, first: $0) }
				.readsTexts(in: conversation) { Recipient(source: "your reply", send: canWrite ? session.sendsHere : nil) }
				.environment(\.keepsInField) { [computer, session] text in
					let key = Drafts.key(computer: computer.id, session: session)
					Drafts.shared[key].text = [Drafts.shared[key].text, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
				}
				.overlay(alignment: .bottom) { toTheEnd }
				.overlay { if session.turns.isEmpty { if session.isCurrent { fresh } else { ProgressView().controlSize(.small) } } }
			foot
				.frame(maxWidth: Transcript.column)
				.padding(.horizontal, Transcript.side)
				.padding(.bottom, 14)
				.padding(.top, 6)
		}
		.background(Color.page)
		.onChange(of: session.outbox.count) { before, now in if now > before { jump += 1 } }
		// Pictures dropped anywhere on the conversation go with the message being written.
		.dropDestination(for: Data.self) { items, _ in
			let added = items.compactMap(Drafts.Picture.init)
			Drafts.shared[Drafts.key(computer: computer.id, session: session)].pictures += added
			return !added.isEmpty
		} isTargeted: { isDropping = $0 && canWrite }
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

	/// What dictation spells as it is written: the names of this computer's sessions, folders and models.
	private var names: [String] { Set(computer.remote.sessions.flatMap { [$0.label.name, $0.folder, $0.model].compactMap(\.self) }).sorted() }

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
					case .agents(let first): workspace.asking = .agents(computer: computer.id, pid: session.pid, first: first)
					default: workspace.asking = .controls(computer: computer.id, pid: session.pid)
					}
				}
				if let row, let question = row.question { QuestionCard(computer: computer, pid: row.pid, question: question, isFocused: isFocused) }
				let selecting = Selecting.of(conversation, source: "your reply")
				RemarksBar(remarks: selecting.remarks, send: canWrite ? session.sendsHere : nil).environment(\.selecting, selecting)
				if row?.controllable == false {
					Label("Read only. Restart omp in this window to write to it from here.", systemImage: "eye").font(.system(size: 12.5)).foregroundStyle(Color.quiet)
				} else {
					Composer(session: session, computer: computer.id, name: label.name, names: names, isFocused: isFocused && row?.question == nil) {
						workspace.asking = .controls(computer: computer.id, pid: session.pid)
					}
				}
			}
		}
	}

	@ViewBuilder private var toTheEnd: some View {
		if !isAtEnd {
			Button { jump += 1 } label: {
				Label(session.status.working == true ? "Live" : "Latest", systemImage: "arrow.down")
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

/// The rows of a conversation, top to bottom, as a Mac scrolls them: what is read stays where it is while more comes,
/// and the end is followed while it is in sight.
struct Transcript: View {
	let session: Session
	@Binding var isAtEnd: Bool
	/// Each change goes to the end.
	let jump: Int
	let openAgent: (String) -> Void
	@State private var position = ScrollPosition(edge: .bottom)
	@State private var turned: Set<String> = []
	/// The reader moves it now: their offset alone says whether they read the end.
	@State private var isScrolling = false
	/// The first entry above which the spinner is in sight, waiting for the page before it.
	@State private var olderInSight: String?
	/// Tries of that page that failed.
	@State private var olderTries = 0
	@Environment(\.accessibilityReduceMotion) private var still
	private let look = Look.shared

	/// The widest a column of text is still easy to read.
	static let column: CGFloat = 860
	static let side: CGFloat = 28

	private nonisolated struct Place: Equatable, Sendable {
		var height: CGFloat
		/// The room it is read in: less once something shows above the message field.
		var room: CGFloat
		var isAtEnd: Bool
	}

	var body: some View {
		let isWorking = session.status.working == true
		let rows = Row.rows(of: session.turns, isWorking: isWorking, foldsAll: look.detail == .answers) { (look.detail == .everything) != turned.contains($0.id) }
		let context = RowContext(whole: { [session] in try await session.whole($0) }, toggle: { turn in _ = turned.remove(turn.id) ?? turned.insert(turn.id).memberAfterInsert }, openAgent: openAgent)
		ScrollView {
			VStack(alignment: .leading, spacing: 13) {
				if session.hasMore { older(first: rows.first?.id) }
				ForEach(rows) { RowView(row: $0, context: context) }
				LiveTail(session: session, isAtEnd: isAtEnd)
			}
			.frame(maxWidth: Self.column, alignment: .leading)
			.padding(.horizontal, Self.side)
			.padding(.top, 22)
			.padding(.bottom, 12)
			.frame(maxWidth: .infinity)
			.scrollTargetLayout()
		}
		// At what is selected, wherever it is scrolled to.
		.overlay { SelectionBubble() }
		.scrollPosition($position)
		.defaultScrollAnchor(.bottom, for: .initialOffset)
		.scrollIndicators(.automatic)
		.environment(\.reveal, still ? Reveal(run: { _, change in change() }) : Reveal())
		.onScrollGeometryChange(for: Place.self) { @Sendable geometry in
			Place(height: geometry.contentSize.height, room: geometry.containerSize.height, isAtEnd: geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 40)
		} action: { old, new in
			// While the reader scrolls, their offset decides, also when more comes in the same moment. Otherwise more came,
			// or there is less room: who read the end goes on reading it, and anything else stays where the reader left it.
			// Only the reader leaves the end: what grows in several steps is away from it in between.
			if isScrolling || new.height == old.height && new.room == old.room {
				if isAtEnd != new.isAtEnd { isAtEnd = new.isAtEnd }
			} else if isAtEnd {
				goToEnd(animated: false)
			}
		}
		.onScrollPhaseChange { _, phase in isScrolling = [.tracking, .interacting, .decelerating].contains(phase) }
		.onChange(of: jump) { goToEnd(animated: true) }
	}

	private func goToEnd(animated: Bool) {
		isAtEnd = true
		withAnimation(animated && !still ? .smooth(duration: 0.25) : nil) { position.scrollTo(edge: .bottom) }
	}

	/// Earlier entries come above the first one once the reader is there; the one that was first stays in its place, and
	/// who reads the end, in a conversation shorter than the window, stays at the end.
	///
	/// It loads while it is in sight and the session is current: also once the session becomes current with the spinner
	/// already there, and again a moment after a call that failed.
	private func older(first: String?) -> some View {
		ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 8)
			.onScrollVisibilityChange { isSeen in
				if isSeen { olderInSight = first } else if olderInSight == first { olderInSight = nil }
			}
			.task(id: OlderTry(isInSight: olderInSight == first, isCurrent: session.isCurrent, tries: olderTries)) {
				guard olderInSight == first, session.isCurrent else { return }
				do {
					try await session.loadOlder()
					if isAtEnd { goToEnd(animated: false) } else if let first { position.scrollTo(id: first, anchor: .top) }
				} catch is CancellationError {} catch {
					try? await Task.sleep(for: .seconds(2))
					if !Task.isCancelled { olderTries += 1 }
				}
			}
			// For each page anew: one that does not fill the window leaves the next one in sight.
			.id("older \(first ?? "")")
	}

	private struct OlderTry: Equatable {
		var isInSight: Bool
		var isCurrent: Bool
		var tries: Int
	}
}
