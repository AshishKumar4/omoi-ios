import OmpKit
import OmpRpc
import SwiftUI

/// What a row needs beyond itself.
struct RowContext {
	/// Asks the PC for an entry with all that a page leaves out.
	var whole: (@Sendable (String) async throws -> Entry)?
	/// Loads the steps the PC keeps back from an entry on into their row.
	var unfold: (@MainActor (String) async throws -> Void)?
	var openAgent: (String) -> Void = { _ in }
}

struct RowView: View {
	let row: Row
	let context: RowContext
	@Environment(\.reveal) private var reveal

	var body: some View { content.environment(\.row, row.id) }

	@ViewBuilder private var content: some View {
		switch row {
		case .prompt(let id, let prompt): PromptBubble(prompt: prompt, entry: id)
		case .thoughts(_, let texts, let isNewest): ThoughtRow(text: texts.joined(separator: "\n\n"), isNewest: isNewest)
		case .text(_, let text): SaidRow(text: text)
		case .work(_, let items, let tally): if items.count == 1, items[0].kept == nil { ItemRow(item: items[0], context: context) } else { WorkRow(items: items, tally: tally, context: context) }
		}
	}
}

// MARK: Words

struct PromptBubble: View {
	let prompt: Turn.Prompt
	/// The entry its pictures are of; none for a message that is not in the conversation yet.
	var entry: String?
	/// A click on its text, where the text is not selected.
	var clicked: (@MainActor () -> Void)?
	/// Its text as it is, not selectable: a message that is not in the conversation yet.
	var isPlain = false
	@Environment(\.pictures) private var pictures
	#if os(iOS)
		/// The row's, of which the bubble takes what its words need.
		@State private var width: CGFloat?
	#endif
	/// What stays free beside the widest bubble, and around its words.
	private static let (free, inset) = (CGFloat(46), CGFloat(15))

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			if prompt.images > 0, let entry, pictures?.remote.showsPictures == true {
				PictureRow(pictures: PictureInEntry.all(of: entry, count: Int(prompt.images)))
			} else if prompt.images > 0 { Tag(text: prompt.images == 1 ? "1 photo" : "\(prompt.images) photos", icon: "photo.fill", color: .accent) }
			if let feedback = readFeedback(message: prompt.text) {
				FeedbackView(feedback: feedback, clicked: clicked, isPlain: isPlain)
			} else if !prompt.text.isEmpty {
				PromptText(text: prompt.text, clicked: clicked, isPlain: isPlain)
			}
		}
		.padding(.horizontal, Self.inset)
		.padding(.vertical, 11)
		.background {
			let shape = UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 7, topTrailingRadius: 22, style: .continuous)
			shape.fill(Color.accent.opacity(0.17))
		}
		.padding(.leading, Self.free)
		.frame(maxWidth: .infinity, alignment: .trailing)
		#if os(iOS)
			.environment(\.textRoom, width.map { $0 - Self.free - Self.inset * 2 })
			.onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
		#endif
		.padding(.top, 18)
		.padding(.bottom, 6)
	}
}

/// The user's words; of long ones the start, until they are opened.
struct PromptText: View {
	let text: String
	var clicked: (@MainActor () -> Void)?
	var isPlain = false
	@State private var isOpen = false
	@Environment(\.reveal) private var reveal

	private var isLong: Bool { text.count > 700 || text.count { $0 == "\n" } > 14 }

	var body: some View {
		let shown = isLong && !isOpen ? text.start(of: 520, lines: 12) : text
		VStack(alignment: .leading, spacing: 8) {
			if isPlain {
				Text(shown).font(.reading).foregroundStyle(Color.ink).lineSpacing(4.5)
			} else {
				MarkdownView(text: shown, fills: false, whole: text, source: "my message", clicked: clicked)
			}
			if isLong { Button(isOpen ? "Show less" : "Show all") { reveal { isOpen.toggle() } }.font(.meta).foregroundStyle(Color.accent).buttonStyle(.plain) }
		}
	}
}

struct SaidRow: View {
	let text: String

	var body: some View {
		MarkdownView(text: text).equatable()
	}
}

/// What the model thinks, set as in the terminal: in italics, and quieter than what it says.
struct ThoughtRow: View {
	let text: String
	/// What it works on now is read in full; of what came before, the start is enough.
	var isNewest = false
	var isLive = false
	@State private var isOpen = false
	@Environment(\.reveal) private var reveal
	#if os(macOS)
		@Environment(\.row) private var row
	#else
		/// Formulas are drawn on its pixels, in its light, within the room its words have, once that is known.
		@Environment(\.displayScale) private var displayScale
		@Environment(\.colorScheme) private var scheme
		@State private var room: CGFloat?
	#endif

	var body: some View {
		let lines = isNewest ? 6 : 2
		let isLong = text.count > lines * 44 || text.count { $0 == "\n" } >= lines
		let shown = MarkdownView.inline(isLive ? text.end(of: 420) : isLong && !isOpen ? String(text.prefix(700)).tight : text.tight)
		let limit = isLive || isOpen || Look.shared.detail == .everything ? nil : lines
		VStack(alignment: .leading, spacing: 5) {
			#if os(macOS)
				let letters = Lettering.letters(shown, font: Lettering.text(14.5).italic, color: .of(.thought))
				let _ = letters.addAttribute(.paragraphStyle, value: Lettering.paragraph(spacing: 3), range: NSRange(location: 0, length: letters.length))
				TextPiece(key: PieceKey(row: row ?? "", path: [0]), text: letters, source: "your thoughts", lineLimit: limit, clicked: isLong && !isLive ? { reveal { isOpen.toggle() } } : nil)
			#else
				MarkdownView.words(shown, size: 14.5 * Look.shared.size, scale: displayScale, room: room ?? Formula.room - 13, color: .of(.thought), scheme: scheme)
					.italic()
					.font(.text(14.5))
					.lineSpacing(3)
					.foregroundStyle(Color.of(.thought))
					.lineLimit(limit)
					.frame(maxWidth: .infinity, alignment: .leading)
					// The room its lines are laid out in: a formula wider than it is set smaller.
					.onGeometryChange(for: CGFloat.self, of: \.size.width) { if abs($0 - (room ?? 0)) > 0.5 { room = $0 } }
			#endif
			if isLive { Shimmer { Text("Thinking").font(.text(13, .semibold)).foregroundStyle(Color.of(.magenta2)) } }
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(.leading, 13)
		.overlay(alignment: .leading) { Capsule().fill(Color.of(.magenta2).opacity(isLive ? 0.8 : 0.35)).frame(width: 2) }
		.contentShape(.rect)
		.onTapGesture { if isLong, !isLive { reveal { isOpen.toggle() } } }
		.opensToRead(text, from: "your thoughts")
		.accessibilityElement(children: .combine)
	}
}

extension String {
	/// Paragraphs without gaps between them.
	var tight: String { replacing(/\n\s*\n/, with: "\n") }

	/// The last words, from the start of one.
	func end(of characters: Int) -> String {
		guard count > characters else { return tight }
		let tail = suffix(characters)
		return "…" + String(tail[(tail.firstIndex(where: \.isWhitespace) ?? tail.startIndex)...]).tight
	}
}

// MARK: Work

/// One quiet line that opens.
private struct QuietLine<Content: View>: View {
	let isOpen: Bool
	@ViewBuilder let content: Content

	var body: some View {
		HStack(spacing: 8) {
			content.lineLimit(1)
			Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Color.faint.opacity(0.8)).rotationEffect(.degrees(isOpen ? 90 : 0))
			Spacer(minLength: 0)
		}
		.font(.text(14, .medium))
		.frame(minHeight: 26)
		.contentShape(.rect)
	}
}

/// A phase: everything done and thought between two pieces of text, on one line; opens to a line for each.
private struct WorkRow: View {
	let items: [Turn.Work]
	let tally: WorkTally
	let context: RowContext
	@State private var isOpen = Look.shared.detail == .everything
	@Environment(\.reveal) private var reveal

	var body: some View {
		let running = items.lazy.compactMap { if case .step(let step) = $0, step.isRunning { step } else { nil } }.last
		VStack(alignment: .leading, spacing: 2) {
			Button { reveal { isOpen.toggle() } } label: {
				QuietLine(isOpen: isOpen) {
					let kind = running?.kind ?? tally.last
					Image(systemName: kind?.icon ?? "bubble.left.fill").font(.system(size: 11.5, weight: .bold)).foregroundStyle(kind?.color ?? .of(.magenta)).frame(width: 17)
					Shimmer(isOn: running != nil) { Text(running?.title ?? tally.words).foregroundStyle(running == nil ? Color.quiet : .ink) }
					if !tally.changes.isEmpty { Delta(added: tally.changes.reduce(0) { $0 + Int($1.added) }, removed: tally.changes.reduce(0) { $0 + Int($1.removed) }) }
					if tally.failed > 0 { Text("\(tally.failed) failed").foregroundStyle(Color.bad) }
					if let time = running == nil ? tally.seconds.map({ Clock.Time.took(Int($0.rounded())) }) : running?.startedAt.map(Clock.Time.since) { Clock(time).font(.mono(12)).foregroundStyle(Color.faint) }
				}
			}
			.buttonStyle(.plain)
			.accessibilityIdentifier("work")
			if !isOpen { PictureRow(pictures: PictureInEntry.all(of: items.lazy.compactMap { if case .step(let step) = $0 { step } else { nil } })).padding(.leading, 25).padding(.bottom, 4) }
			if isOpen {
				VStack(alignment: .leading, spacing: 2) { ForEach(items) { ItemRow(item: $0, context: context) } }
					// Opened, it shows its newest steps at once.
					.task { if let from = items.last(where: { $0.kept != nil })?.id { try? await context.unfold?(from) } }
					.padding(.leading, 11)
					.overlay(alignment: .leading) { Rectangle().fill(Color.hair).frame(width: 1.5).padding(.vertical, 6) }
					.padding(.leading, 7)
			}
		}
		.sensoryFeedback(.selection, trigger: isOpen)
	}
}

extension Turn.Work {
	/// What the steps the PC keeps back add up to.
	fileprivate var kept: WorkTally? { if case .kept(_, let tally) = self { tally } else { nil } }
}

/// Steps the PC keeps back: a tap brings the last of them.
private struct KeptRow: View {
	let from: String
	let tally: WorkTally
	let context: RowContext
	@State private var isLoading = false
	@State private var problem: String?

	var body: some View {
		Button {
			guard !isLoading, let unfold = context.unfold else { return }
			(isLoading, problem) = (true, nil)
			Task {
				do { try await unfold(from) } catch { problem = error.localizedDescription }
				isLoading = false
			}
		} label: {
			QuietLine(isOpen: false) {
				Image(systemName: "ellipsis").font(.system(size: 11.5, weight: .bold)).foregroundStyle(Color.faint).frame(width: 17)
				Shimmer(isOn: isLoading) { Text(problem ?? "Earlier: \(tally.words)").foregroundStyle(problem == nil ? Color.quiet : .bad) }
			}
		}
		.buttonStyle(.plain)
		.accessibilityIdentifier("kept")
	}
}

/// One step or event: a line, and what is behind it once it is tapped.
private struct ItemRow: View {
	let item: Turn.Work
	let context: RowContext
	@State private var isOpen = false
	@Environment(\.reveal) private var reveal

	// One row can hold many texts that are the same.
	var body: some View { content.environment(\.row, item.id) }

	@ViewBuilder private var content: some View {
		switch item {
		case .step(let step) where step.kind == .ask: AskedRow(step: step)
		case .step(let step): line(icon: step.kind.icon, color: step.kind.color, title: step.title, step: step) { StepDetail(step: step, context: context) }
		case .event(let event): self.event(event)
		case .thought(_, let text, _): ThoughtRow(text: text)
		case .said(_, let text): SaidRow(text: text)
		case .kept(let from, let tally): KeptRow(from: from, tally: tally, context: context)
		}
	}

	private func line(icon: String, color: Color, title: String, detail: String? = nil, face: String? = nil, step: Step? = nil, @ViewBuilder content: () -> some View) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			Button { reveal { isOpen.toggle() } } label: {
				QuietLine(isOpen: isOpen) {
					if let face { Face(name: face, size: 18) } else { Image(systemName: step?.failed == true ? "xmark" : icon).font(.system(size: 11.5, weight: .bold)).foregroundStyle(step?.failed == true ? .bad : color).frame(width: 17) }
					let isRunning = step?.isRunning == true
					Shimmer(isOn: isRunning) {
						Text(title).font(isRunning || step?.command == nil ? .text(14, .medium) : .mono(12.5)).foregroundStyle(isRunning || isOpen && face == nil ? Color.ink : face.map { Color.own($0) } ?? .quiet)
					}
					if let detail { Text(detail).font(.text(14)).foregroundStyle(Color.faint) }
					if let changes = step?.facts.changes, !changes.isEmpty { Delta(added: changes.reduce(0) { $0 + Int($1.added) }, removed: changes.reduce(0) { $0 + Int($1.removed) }) }
					if let step { StepTime(step: step) }
				}
			}
			.buttonStyle(.plain)
			.accessibilityIdentifier("item")
			if let step { PictureRow(pictures: PictureInEntry.all(of: [step])).padding(.leading, 25).padding(.bottom, 4) }
			if isOpen { content().padding(.leading, 25).padding(.bottom, 8) }
		}
		.sensoryFeedback(.selection, trigger: isOpen)
	}

	@ViewBuilder private func event(_ event: Turn.Event) -> some View {
		switch event.kind {
		case .message(let from, let text):
			line(icon: "", color: .quiet, title: from, detail: text.firstLine, face: from) { MarkdownView(text: text, size: 15, source: "the message from \(from)").equatable() }
		case .report(let job):
			let name = job.id ?? "Agent"
			line(icon: "", color: .quiet, title: name, detail: job.status == "completed" ? "finished" : job.status ?? "ended", face: name) {
				VStack(alignment: .leading, spacing: 10) {
					if let text = job.output, !text.isEmpty { MarkdownView(text: text, size: 15, source: "the report of \(name)").equatable() }
					Button("See what it did") { context.openAgent(name) }.font(.text(14, .semibold)).foregroundStyle(Color.own(name)).buttonStyle(.plain)
				}
			}
		case .jobs(let jobs):
			let failed = jobs.contains { $0.status == "failed" || ($0.exitCode ?? 0) != 0 }
			line(icon: failed ? "xmark" : "checkmark", color: failed ? .bad : .good, title: jobs.first.flatMap { $0.intent ?? $0.id ?? $0.label } ?? "A job", detail: failed ? "failed" : "finished") {
				VStack(alignment: .leading, spacing: 8) {
					ForEach(Array(jobs.enumerated()), id: \.offset) { _, job in
						if let label = job.label { Text(label.painted(as: .shell)).font(.code).lineLimit(4) }
						if let output = job.output { Output(text: output) }
					}
				}
			}
		case .advice(let notes):
			line(icon: "lightbulb.fill", color: .attention, title: "Advisor", detail: notes.first?.note?.firstLine) {
				VStack(alignment: .leading, spacing: 8) { ForEach(Array(notes.enumerated()), id: \.offset) { _, note in MarkdownView(text: note.note ?? "", size: 15, source: "the advice").equatable() } }
			}
		case .files(let files):
			line(icon: "stethoscope", color: .attention, title: files.first?.path?.split(separator: "/").last.map(String.init) ?? "Files", detail: files.first?.summary) {
				ForEach(Array(files.enumerated()), id: \.offset) { _, file in Text("\(file.path ?? "") \(file.summary ?? "")").font(.mono(12)).foregroundStyle(Color.quiet) }
			}
		case .compacted(let summary):
			VStack(alignment: .leading, spacing: 10) {
				Button { reveal { isOpen.toggle() } } label: {
					HStack(spacing: 10) {
						Rectangle().fill(Color.hair).frame(height: 1)
						Text("Context compacted").font(.text(12.5, .semibold)).foregroundStyle(Color.faint).fixedSize()
						Rectangle().fill(Color.hair).frame(height: 1)
					}
					.frame(minHeight: 30)
					.contentShape(.rect)
				}
				.buttonStyle(.plain)
				if isOpen { MarkdownView(text: summary, size: 14.5, source: "the summary of the context").equatable() }
			}
		case .model(let name): notice("cpu", name.split(separator: "/").last.map(String.init) ?? name)
		case .thinking(let level): notice("sparkles", "Thinking \(level)")
		case .command(let command, let output, let failed):
			line(icon: "terminal.fill", color: failed ? .bad : .accent, title: "You ran", detail: command) { Output(text: output) }
		case .stopped: Label("Stopped", systemImage: "stop.fill").font(.text(14, .semibold)).foregroundStyle(Color.attention).labelStyle(TightLabel())
		case .failure(let text, let times):
			HStack(alignment: .firstTextBaseline, spacing: 9) {
				Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .bold))
				VStack(alignment: .leading, spacing: 3) {
					Text(text).font(.text(14.5)).lineLimit(isOpen ? nil : 3)
					if times > 1 { Text("\(times) times in a row").font(.text(13, .semibold)).opacity(0.8) }
				}
			}
			.foregroundStyle(Color.bad)
			.contentShape(.rect)
			.onTapGesture { reveal { isOpen.toggle() } }
			.opensToRead(text, isPlain: true, from: "the error")
		case .note(let text): line(icon: "info.circle.fill", color: .faint, title: text.firstLine) { Text(text).font(.text(14)).foregroundStyle(Color.quiet).opensToRead(text, isPlain: true, from: "the note") }
		}
	}

	private func notice(_ icon: String, _ text: String) -> some View {
		HStack(spacing: 8) {
			Image(systemName: icon).font(.system(size: 11, weight: .bold)).frame(width: 17)
			Text(text).lineLimit(1)
		}
		.font(.text(14, .medium)).foregroundStyle(Color.faint).frame(minHeight: 26)
	}
}

extension String {
	/// The first line with words in it, without Markdown marks.
	var firstLine: String {
		let line = split(separator: "\n").first { $0.contains(where: \.isLetter) } ?? self[...]
		return String(line.prefix(200)).replacing(/[*`#]/, with: "").trimmingCharacters(in: .whitespaces)
	}
}

private struct AskedRow: View {
	let step: Step

	var body: some View {
		let answers = step.facts.answers ?? []
		let asked = step.questions
		VStack(alignment: .leading, spacing: 9) {
			ForEach(Array((answers.isEmpty ? asked.map { QuestionAnswer(question: $0, answer: nil) } : answers).enumerated()), id: \.offset) { _, answer in
				VStack(alignment: .leading, spacing: 4) {
					Text(answer.question ?? "").font(.text(15)).foregroundStyle(Color.quiet)
					if let given = answer.answer { Text(given).font(.text(15.5, .semibold)).foregroundStyle(Color.accent) } else if step.isRunning || step.failed { Text(step.isRunning ? "Waits for your answer" : "Not answered").font(.text(14, .semibold)).foregroundStyle(Color.attention) }
				}
				.opensToRead([answer.question, answer.answer].compactMap(\.self).joined(separator: "\n\n"), from: "your question")
			}
		}
		.padding(.leading, 13)
		.overlay(alignment: .leading) { Capsule().fill(Color.attention.opacity(0.7)).frame(width: 2) }
	}
}

private struct StepTime: View {
	let step: Step

	var body: some View {
		Group {
			let took = step.seconds.flatMap { $0 >= 0.95 ? Clock.Time.took(Int($0.rounded())) : nil }
			if let time = step.isRunning ? step.startedAt.map(Clock.Time.since) : took { Clock(time) }
		}
		.font(.mono(12)).foregroundStyle(Color.faint)
	}
}

/// What is behind a step: its code, what came out, or what it changed. The page has the start; the PC has the rest.
private struct StepDetail: View {
	let step: Step
	let context: RowContext
	@State private var whole: Step?
	@State private var isLoading = false
	/// Why the rest did not come.
	@State private var problem: String?
	@State private var tries = 0
	@State private var showsAll = false
	@Environment(\.openURL) private var openURL

	var body: some View {
		let step = whole ?? step
		VStack(alignment: .leading, spacing: 10) {
			switch step.kind {
			case .edit where !(step.facts.changes ?? []).isEmpty: ForEach(Array((step.facts.changes ?? []).enumerated()), id: \.offset) { _, change in FileChange(change: change, limit: 40) }
			case .todo: ForEach(Array((step.facts.todos ?? []).flatMap(\.tasks).enumerated()), id: \.offset) { _, task in TodoLine(text: task.content, status: task.status) }
			case .agent: agents(step)
			case .message: MarkdownView(text: step.body ?? "", size: 15).equatable()
			case .web where step.facts.sources != nil: sources(step.facts.sources ?? [])
			default:
				if let body = step.body ?? (step.subject.isEmpty ? nil : step.subject) { Text(body.start(of: 4000, lines: 24).painted(as: step.language)).font(.code).lineSpacing(2.5).foregroundStyle(Color.ink).lineLimit(24).opensToRead(body, isPlain: true, from: "the \(step.kind == .run ? "command" : "code")") }
				let output = [step.output, step.outputTail ?? ""].filter { !$0.isEmpty }.joined(separator: "\n…\n")
				if !output.isEmpty { Output(text: output) }
			}
			if let problem, step.elided > 0 || step.bodyLines != nil {
				HStack(alignment: .firstTextBaseline, spacing: 12) {
					Text("Shortened. The rest did not come: \(problem)").foregroundStyle(Color.quiet)
					Button("Try again") { tries += 1 }.bold().foregroundStyle(Color.accent).buttonStyle(.plain)
				}
				.font(.meta)
			}
			HStack(spacing: 16) {
				if isLoading { ProgressView().controlSize(.small) }
				if step.result != nil, step.kind != .agent, step.kind != .todo { Button("Full screen") { showsAll = true } }
				if let body = step.body { Button("Copy") { Platform.copy(body) } }
				// The files it read or changed open beside the conversation, at their lines.
				if step.result != nil {
					ForEach(Array(step.targets.prefix(3).enumerated()), id: \.offset) { _, target in
						Button("Open \(fileNameOf(path: target.path))") { open(FileLink(target, isFound: false)) }.foregroundStyle(Color.accent)
					}
				}
			}
			.font(.text(13, .semibold)).foregroundStyle(Color.faint).buttonStyle(.plain)
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.sheet(isPresented: $showsAll) { OutputSheet(step: step) }
		// Opened while the tool still ran, it loads once the result is there.
		.task(id: "\(tries)/\(step.result ?? "")") {
			let shown = self.step
			guard whole == nil, let load = context.whole, let source = shown.source, let result = shown.result else { return }
			(isLoading, problem) = (true, nil)
			defer { isLoading = false }
			do {
				async let called = load(source)
				async let ended = load(result)
				whole = try await shown.whole(called: called, ended: ended) ?? shown
			} catch { if !Task.isCancelled { problem = error.localizedDescription } }
		}
	}

	private func agents(_ step: Step) -> some View {
		ForEach(Array((step.facts.agents ?? []).enumerated()), id: \.offset) { index, agent in
			let name = agent.id ?? "Agent \(index + 1)"
			Button { context.openAgent(name) } label: {
				HStack(alignment: .top, spacing: 10) {
					Face(name: name, size: 28)
					VStack(alignment: .leading, spacing: 2) {
						Text(name).font(.text(14, .semibold)).foregroundStyle(Color.own(name))
						Text(agent.task ?? "").font(.text(13.5)).foregroundStyle(Color.quiet).lineLimit(3)
					}
					.multilineTextAlignment(.leading)
				}
			}
			.buttonStyle(PressDown())
		}
	}

	private func sources(_ sources: [Source]) -> some View {
		ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
			Button { if let url = URL(string: source.url ?? "") { openURL(url) } } label: {
				VStack(alignment: .leading, spacing: 1) {
					Text(source.title ?? "").font(.text(14, .medium)).foregroundStyle(Color.of(.link)).lineLimit(1)
					Text(URL(string: source.url ?? "")?.host() ?? "").font(.text(12)).foregroundStyle(Color.faint)
				}
			}
			.buttonStyle(.plain)
		}
	}
}

/// What a command put out, on the ground of a terminal.
struct Output: View {
	let text: String

	var body: some View {
		let lines = text.lastLines(14)
		if !lines.isEmpty { OutputLines(lines: lines).padding(.horizontal, 10).padding(.vertical, 8).background(Color.card, in: .rect(cornerRadius: 9, style: .continuous)).opensToRead(text, isPlain: true, from: "the output") }
	}
}

/// A file and what changed in it.
struct FileChange: View {
	let change: FileEdit
	let limit: Int?

	var body: some View {
		VStack(alignment: .leading, spacing: 7) {
			let parts = (change.path ?? "file").split(separator: "/").map(String.init)
			HStack(spacing: 8) {
				Text(parts.last ?? "file").font(.mono(13, .semibold)).foregroundStyle(Color.ink)
				Text(parts.dropLast().suffix(2).joined(separator: "/")).font(.mono(11.5)).foregroundStyle(Color.faint).truncationMode(.head)
				Spacer(minLength: 0)
				Delta(added: Int(change.added), removed: Int(change.removed))
			}
			.lineLimit(1)
			DiffView(change: change, limit: limit).background(Color.card).clipShape(.rect(cornerRadius: 9, style: .continuous))
		}
	}
}

struct TodoBar: View {
	let done: Int
	let all: Int

	var body: some View {
		HStack(spacing: all > 24 ? 1.5 : 3) {
			ForEach(0..<max(all, 1), id: \.self) { index in
				Capsule().fill(index < done ? AnyShapeStyle(Color.good) : index == done ? AnyShapeStyle(.alive) : AnyShapeStyle(Color.hair)).frame(height: 5)
			}
		}
	}
}

struct TodoLine: View {
	let text: String
	let status: TodoStatus

	var body: some View {
		HStack(alignment: .firstTextBaseline, spacing: 9) {
			Group {
				switch status {
				case .completed: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.good)
				case .inProgress: Image(systemName: "circle.dotted").foregroundStyle(.alive)
				case .abandoned: Image(systemName: "minus.circle").foregroundStyle(Color.faint)
				default: Image(systemName: "circle").foregroundStyle(Color.faint)
				}
			}
			.font(.system(size: 13, weight: .bold))
			Text(text).font(.text(14.5, status == .inProgress ? .semibold : .regular)).strikethrough(status == .abandoned).lineLimit(2)
				.foregroundStyle(status == .inProgress ? Color.ink : status == .pending ? .quiet : .faint)
		}
	}
}

struct TightLabel: LabelStyle {
	func makeBody(configuration: Configuration) -> some View { HStack(spacing: 5) { configuration.icon.imageScale(.small); configuration.title } }
}

// MARK: Live

/// The reply as it is written, in the order it is written.
struct LiveReply: View {
	let reply: Reply

	fileprivate enum Piece: Identifiable, Equatable {
		case words(ReplyBlock)
		case calls([ReplyBlock])
		var id: UInt32 {
			switch self {
			case .words(let block): block.id
			case .calls(let blocks): blocks[0].id
			}
		}
	}

	private var pieces: [Piece] {
		var pieces: [Piece] = []
		for block in reply.blocks {
			if block.kind != .call { pieces.append(.words(block)) } else if case .calls(let blocks)? = pieces.last { pieces[pieces.count - 1] = .calls(blocks + [block]) } else { pieces.append(.calls([block])) }
		}
		return pieces
	}

	/// A reply of hours has hundreds of pieces, and a word changes the last one: those before go in one view by the
	/// dozen, which is neither made nor laid out anew with it.
	private static let dozen = 12

	var body: some View {
		let pieces = pieces
		let settled = max(0, pieces.count - 1) / Self.dozen * Self.dozen
		ForEach(Array(stride(from: 0, to: settled, by: Self.dozen)), id: \.self) { LivePieces(pieces: Array(pieces[$0..<$0 + Self.dozen]), last: nil).equatable() }
		LivePieces(pieces: Array(pieces[settled...]), last: reply.blocks.last?.id)
	}
}

private struct LivePieces: View, Equatable {
	let pieces: [LiveReply.Piece]
	/// The block being written, where it is among them.
	let last: UInt32?

	var body: some View {
		VStack(alignment: .leading, spacing: 13) {
			ForEach(pieces) { piece in
				switch piece {
				case .words(let block):
					if block.kind == .thinking { ThoughtRow(text: block.text, isLive: block.id == last) } else { MarkdownView(text: block.text, isWet: block.id == last).equatable() }
				case .calls(let blocks): calls(blocks, isLast: blocks.last?.id == last)
				}
			}
		}
	}

	private func calls(_ blocks: [ReplyBlock], isLast: Bool) -> some View {
		let call = blocks[blocks.count - 1]
		let kind = Step.Kind(tool: call.tool ?? "")
		return HStack(spacing: 8) {
			Image(systemName: kind.icon).font(.system(size: 11.5, weight: .bold)).foregroundStyle(kind.color).frame(width: 17)
			let steps = blocks.reduce(0) { $0 + $1.steps }
			let done = steps == 1 ? call.intent ?? call.tool ?? "1 step" : "\(steps) steps"
			Shimmer(isOn: isLast) { Text(isLast ? call.intent ?? "Preparing \(call.tool ?? "a step")" : done).foregroundStyle(isLast ? Color.ink : .quiet) }
			if isLast, call.lines > 1 { Text("\(call.lines) lines").font(.mono(12)).foregroundStyle(Color.faint).contentTransition(.numericText(value: Double(call.lines))) }
			Spacer(minLength: 0)
		}
		.font(.text(14, .medium)).lineLimit(1).frame(minHeight: 26)
	}
}

extension StepDetail {
	/// A file a step read or changed opens as the conversation's view opens it: beside it on the Mac, as a page on the
	/// iPhone.
	fileprivate func open(_ file: FileLink) {
		if let url = file.url { openURL(url) }
	}
}
