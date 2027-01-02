import OmpKit
import OmpRpc
import SwiftUI

/// The conversation, from edge to edge. What frames it lives beside the island and above the message bar.
struct ChatStage: View {
	let remote: Remote
	let session: Session
	/// It opens with its agents.
	var startsWithAgents = false
	/// Opens another session in place of this one, or its agents.
	var go: (Int, _ agents: Bool) -> Void = { _, _ in }
	/// Shows the terminal it runs in.
	var openTerminal: (Terminal, Terminal.Pane) -> Void = { _, _ in }
	@Environment(\.dismiss) private var dismiss
	@State private var showing: ChatPlace?
	@State private var isAtEnd = true
	/// What goes back into the message field: a change that came too late for a waiting message, or one taken back.
	@State private var kept = ""
	@State private var keptPictures: [Data] = []

	/// Binds a text that comes back later to the conversation shown now: into the field while it shows, else into that
	/// conversation's draft.
	private var keepsHere: @MainActor () -> @MainActor (String) -> Void {
		{ [session, kept = $kept] in
			let conversation = session.sessionId
			return { text in
				guard session.sessionId == conversation else { return Composer.keep(text, for: conversation) }
				kept.wrappedValue = [kept.wrappedValue, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
			}
		}
	}
	@State private var jump = 0
	@State private var footerHeight: CGFloat = 110
	@FocusState private var isWriting: Bool
	@State private var problem: String?
	/// A file or folder of the computer, opened from the conversation as a page of its own.
	@State private var file: FilePlace?

	private var row: HubSession? { remote.sessions.first { $0.pid == session.pid } }
	private var freshness: Freshness { remote.freshness(of: session) }
	/// It works now, as far as is known: what was so before the connection broke is no sign of it.
	private var isWorking: Bool { session.status.working == true && freshness.isLive }
	private var canWrite: Bool { !session.hasEnded && row?.controllable != false }
	/// What one talks about here: sessions, folders and models.
	private func names() -> [String] { Set(remote.sessions.flatMap { [$0.label.name, $0.folder, $0.model].compactMap(\.self) }).sorted() }
	/// The list knows the name of the window; the session knows its newest title first.
	private var label: OmpKit.Title { OmpKit.Title(session.status.title ?? row?.title, name: row?.name, folder: row?.folder ?? "Session") }

	var body: some View {
		GeometryReader { space in
			Conversation(session: session, clear: space.safeAreaInsets.bottom + footerHeight, isAtEnd: $isAtEnd, jump: jump, openAgent: { showing = .agents($0) })
				.stands(freshness)
				.ignoresSafeArea()
		}
			.background { backdrop }
			.overlay(alignment: .top) { band }
			.overlay(alignment: .top) { IslandWings(remote: remote, current: session.pid) { showing = .agents(nil) }.environment(\.isLive, freshness.isLive) }
			.overlay(alignment: .top) {
				VStack(spacing: 0) {
					Standing(remote: remote, freshness: freshness)
					VStack(spacing: 8) {
						AttentionBanner(remote: remote, current: session.pid) { item in
							switch item {
							case .question(let other): showing = .other(other.pid)
							case .asks(let other, _), .failed(let other, _): go(other.pid, false)
							case .signIn: break
							}
						}
						ReplyBanner(remotes: [remote]) { _, other in other.pid == session.pid } open: { _, other in go(other.pid, false) }.padding(.horizontal, 12)
					}
						.padding(.top, freshness.isLive ? 0 : 8)
				}
			}
			.background { ReadsReplies(remote: remote, pid: session.pid, session: session, isShown: freshness.isLive) }
			.overlay { if session.turns.isEmpty { if session.isCurrent, !session.isAsking { fresh } else { ProgressView() } } }
			.overlay(alignment: .bottom) { footer.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 } }
			// Around the message field as well: a comment that waits there opens its text again.
			.readsTexts { Recipient(conversation: session.commented, source: "your reply", canWrite: canWrite, session: session) }
			.onChange(of: session.outbox.count) { before, now in if now > before { jump += 1 } }
			.environment(\.keepsInField, keepsHere)
			// A file the conversation names opens as a page; the web as before.
			.environment(\.openURL, OpenURLAction { url in
				guard let link = FileLink(url) else { return .systemAction }
				open(link)
				return .handled
			})
			.environment(\.pictures, PictureSource(remote: remote, session: session))
			.navigationDestination(item: $file) { FilePlacePage(remote: remote, place: $0) }
			// A change that did not take (the agent had it, the PC said no, or its entry came in other words): its words go into
			// the field.
			.onChange(of: session.editsNotTaken, initial: true) { _, changes in
				for change in changes {
					keepsHere()(change.edit.text)
					// A message taken back brings its pictures too; a change of words alone has none to bring.
					keptPictures += (change.edit.images ?? []).map(\.data)
					session.forgetEditNotTaken(change.submission)
				}
			}
			.ownHead()
			// A conversation has the whole screen; the way back is at its top.
			.toolbarVisibility(.hidden, for: .tabBar)
			.statusBarHidden()
			.persistentSystemOverlays(.hidden)
			.sheet(item: $showing) { place in
				switch place {
				case .controls: ControlsSheet(remote: remote, session: session) { go($0.pid, false) }
				case .agents(let first): AgentsScreen(remote: remote, session: session, first: first) { showing = nil; go($0, true) }
				case .question: QuestionSheet(remote: remote, pid: session.pid)
				case .other(let pid): QuestionSheet(remote: remote, pid: pid)
				case .changes: ChangesSheet(session: session)
				case .todos: TodosSheet(session: session)
				}
			}
			.task {
				guard startsWithAgents else { return }
				// Once the screen has come in: a sheet during that is lost.
				try? await Task.sleep(for: .seconds(0.45))
				showing = .agents(nil)
			}
			.onChange(of: row?.question?.id, initial: true) { _, question in if question != nil { showing = .question } }
			.alert("That did not work", isPresented: .constant(problem != nil), presenting: problem) { _ in Button("OK") { problem = nil } } message: { Text($0) }
	}

	/// The session's own color falls from the top, brighter while it works.
	private var backdrop: some View {
		ZStack(alignment: .top) {
			Color.page
			EllipticalGradient(colors: [.own(label.name).opacity(isWorking ? 0.3 : 0.15), .clear], center: .top, startRadiusFraction: 0, endRadiusFraction: 0.9).frame(height: 420)
				.animation(.easeInOut(duration: 1.2), value: isWorking)
		}
		.ignoresSafeArea()
	}

	private var fresh: some View {
		VStack(spacing: 14) {
			OmoiMark()
			Text("What should it do?").font(.text(22, .bold))
			Text(row?.folder ?? "").font(.mono(13)).foregroundStyle(Color.faint)
		}
	}

	private var band: some View {
		Ears(isWide: remote.runningAgents > 0) {
				HStack(spacing: 2) {
					EarButton(title: "All sessions", icon: "chevron.left") { dismiss() }.padding(.leading, -12)
					VStack(alignment: .leading, spacing: 0.5) {
						Text(label.name).font(.system(size: 15.5, weight: .bold)).foregroundStyle(Color.own(label.name)).lineLimit(1).minimumScaleFactor(0.75)
						Text(label.topic ?? row?.folder ?? "").font(.system(size: 11.5)).foregroundStyle(Color.quiet).lineLimit(1)
					}
				}
				} right: {
					HStack(spacing: 2) {
						// The folder it works in, where the PC shows its files.
						if let row, remote.features.contains("files") {
							Button("Its files", systemImage: "folder") { file = .folder(path: row.cwd ?? row.project) }
								.labelStyle(.iconOnly)
								.font(.system(size: 16, weight: .semibold))
								.foregroundStyle(Color.ink)
								.frame(width: 40, height: 44)
								.contentShape(.rect)
						}
						// The terminal it runs in, where the PC tells its terminals.
						if let row, let found = remote.terminal(of: row) {
							Button("Its terminal", systemImage: "terminal") { openTerminal(found.terminal, found.pane) }
								.labelStyle(.iconOnly)
								.font(.system(size: 16, weight: .semibold))
								.foregroundStyle(Color.ink)
								.frame(width: 40, height: 44)
								.contentShape(.rect)
						}
						Button { showing = .controls } label: {
							HStack(spacing: 8) {
								VStack(alignment: .trailing, spacing: 0.5) {
									Text(session.status.model?.name ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
									Text(session.status.thinkingLevel?.wire.rawValue ?? "").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.of(.magenta2))
								}
								let used = session.status.contextPercent ?? 0
								Ring(left: Double(100 - min(used, 100)), width: 3).frame(width: 23, height: 23)
							}
							.foregroundStyle(Color.ink)
							.earTouch(.trailing)
						}
						.buttonStyle(.plain)
						.accessibilityLabel("Session controls. \(100 - (session.status.contextPercent ?? 0)) percent of the context is free")
					}
			}
		.ignoresSafeArea(edges: .top)
	}

	private var footer: some View {
		VStack(spacing: 8) {
			if session.hasEnded {
				Text("Not running on your PC. It goes on here once you resume it.").font(.meta).foregroundStyle(Color.quiet).padding(.bottom, 22)
			} else if row?.controllable == false {
				Dock(session: session) { showing = $0 }.environment(\.isLive, freshness.isLive)
				Label("Read only. Restart omp in this window to write to it from here.", systemImage: "eye").font(.text(13, .medium)).foregroundStyle(Color.quiet).padding(.horizontal, 14).frame(height: 40).glassEffect(.regular.tint(.page.opacity(0.6)), in: .capsule).padding(.bottom, 14)
			} else {
				Dock(session: session) { showing = $0 }.environment(\.isLive, freshness.isLive)
				if row?.question != nil { Button("Answer the question") { showing = .question }.buttonStyle(ProminentButton()) }
				Composer(session: session, names: names, isWriting: $isWriting, stop: stop, kept: $kept, keptPictures: $keptPictures)
			}
		}
		.padding(.horizontal, isWriting ? 10 : 14)
		// The corners of the screen leave room beside the home indicator, which is hidden here.
		.padding(.bottom, isWriting ? 6 : -14)
		.background { BottomFade() }
		// Over the conversation: it must not take room, or it would push the end out of sight that hides it.
		.overlay(alignment: .top) {
			if !isAtEnd {
				Button { jump += 1 } label: {
					HStack(spacing: 7) {
						Image(systemName: "arrow.down").font(.system(size: 14, weight: .bold))
						if isWorking { Text("Live").font(.text(13.5, .bold)) }
					}
					.foregroundStyle(Color.accent).frame(minWidth: 40).padding(.horizontal, isWorking ? 14 : 0).frame(height: 40).glassEffect(.regular.interactive(), in: .capsule)
				}
				.buttonStyle(.plain)
				.accessibilityLabel("To the latest")
					.offset(y: -50)
					.transition(.scale.combined(with: .opacity))
			}
		}
		.animation(.smooth(duration: 0.2), value: isAtEnd)
	}

	/// A file the conversation names opens as a page: at once where a link or a step names it, and where code does, once
	/// the PC says it is there, as a folder where it is one. A path is read in the session's folder.
	private func open(_ link: FileLink) {
		guard remote.features.contains("files"), let path = remote.whole(link.path, in: row?.cwd ?? row?.project) else {
			problem = "Update omp on your PC to open its files here."
			return
		}
		guard link.isFound else { return file = .file(path: path, lines: link.lines) }
		Task {
			guard let found = (try? await remote.stat([path]))?.first ?? nil else {
				problem = "No file \(link.path) is there on your PC."
				return
			}
			file = found.isFolder ? .folder(path: found.path) : .file(path: found.path, lines: link.lines)
		}
	}

	private func stop() async {
		do { _ = try await session.run(Wire.Command.Abort()) } catch { problem = error.localizedDescription }
	}
}

/// The rows. Apart from what frames them, so that a new word redraws only the reply.
private struct Conversation: View {
	let session: Session
	/// Under the message bar, the keyboard included.
	let clear: CGFloat
	@Binding var isAtEnd: Bool
	let jump: Int
	let openAgent: (String) -> Void

	var body: some View {
		let context = RowContext(whole: { try await session.whole($0) }, unfold: { try await session.unfold($0) }, openAgent: openAgent)
		Timeline(
			rows: session.rows, context: context, top: Stage.top + 14, bottom: clear + 6, hasMore: session.hasMore,
			loadOlder: { try? await session.loadOlder() }, isAtEnd: $isAtEnd, jump: jump
		) { LiveTail(session: session, isAtEnd: isAtEnd) }
		.fadesUnderEars()
	}
}
