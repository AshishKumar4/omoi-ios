import OmpKit
import OmpRpc
import SwiftUI

/// What a row needs beyond itself.
struct RowContext {
	/// Asks the PC for an entry with all that a page leaves out.
	var whole: (@Sendable (String) async throws -> Entry)?
	var toggle: (Turn) -> Void = { _ in }
	var openAgent: (String) -> Void = { _ in }
}

struct RowView: View {
	let row: Row
	let context: RowContext
	@Environment(\.reveal) private var reveal

	var body: some View { content.environment(\.row, row.id) }

	@ViewBuilder private var content: some View {
		switch row {
		case .prompt(_, let prompt): PromptBubble(prompt: prompt)
		case .thoughts(_, let texts, let isNewest): ThoughtRow(text: texts.joined(separator: "\n\n"), isNewest: isNewest)
		case .text(_, let text): SaidRow(text: text)
		case .work(_, let items): if items.count == 1 { ItemRow(item: items[0], context: context) } else { WorkRow(items: items, context: context) }
		case .past(let turn, let isOpen): PastRow(turn: turn, isOpen: isOpen) { reveal { context.toggle(turn) } }
		}
	}
}

// MARK: Words

struct PromptBubble: View {
	let prompt: Turn.Prompt
	/// A click on its text, where the text is not selected.
	var clicked: (@MainActor () -> Void)?
	/// Its text as it is, not selectable: a message that is not in the conversation yet.
	var isPlain = false
	@State private var isOpen = false
	@Environment(\.reveal) private var reveal

	private var isLong: Bool { prompt.text.count > 700 || prompt.text.count { $0 == "\n" } > 14 }

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			if prompt.images > 0 { Tag(text: prompt.images == 1 ? "1 photo" : "\(prompt.images) photos", icon: "photo.fill", color: .accent) }
			if !prompt.text.isEmpty {
				if isPlain {
					Text(isLong && !isOpen ? prompt.text.start(of: 520, lines: 12) : prompt.text).font(.reading).foregroundStyle(Color.ink).lineSpacing(4.5)
				} else {
					MarkdownView(text: isLong && !isOpen ? prompt.text.start(of: 520, lines: 12) : prompt.text, fills: false, whole: prompt.text, source: "my message", clicked: clicked)
				}
				if isLong { Button(isOpen ? "Show less" : "Show all") { reveal { isOpen.toggle() } }.font(.meta).foregroundStyle(Color.accent).buttonStyle(.plain) }
			}
		}
		.padding(.horizontal, 15)
		.padding(.vertical, 11)
		.background {
			let shape = UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 7, topTrailingRadius: 22, style: .continuous)
			shape.fill(Color.accent.opacity(0.17))
		}
		.padding(.leading, 46)
		.frame(maxWidth: .infinity, alignment: .trailing)
		.padding(.top, 18)
		.padding(.bottom, 6)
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
				Text(shown)
					.italic()
					.font(.text(14.5))
					.lineSpacing(3)
					.foregroundStyle(Color.of(.thought))
					.lineLimit(limit)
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

/// An earlier turn: how long it took, over its answer.
private struct PastRow: View {
	let turn: Turn
	let isOpen: Bool
	let toggle: () -> Void

	var body: some View {
		let failed = turn.steps.count(where: \.failed)
		Button(action: toggle) {
			QuietLine(isOpen: isOpen) {
				Text(label).foregroundStyle(Color.faint)
				if failed > 0 { Text("\(failed) failed").foregroundStyle(Color.bad.opacity(0.85)) }
			}
		}
		.buttonStyle(.plain)
		.sensoryFeedback(.selection, trigger: isOpen)
		.accessibilityIdentifier("past")
	}

	private var label: String {
		let steps = turn.steps.count
		let work = steps == 0 ? "Thought" : "\(steps) step\(steps == 1 ? "" : "s")"
		guard let start = turn.startedAt, let end = turn.endedAt, end > start else { return work }
		return "\(work) in \(Clock.span(max(1, Int(end.timeIntervalSince(start)))))"
	}
}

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

/// Everything done between two pieces of text, on one line; opens to a line for each.
private struct WorkRow: View {
	let items: [Turn.Work]
	let context: RowContext
	@State private var isOpen = false
	@Environment(\.reveal) private var reveal

	var body: some View {
		let steps = items.compactMap { if case .step(let step) = $0 { step } else { nil } }
		let running = steps.last(where: \.isRunning)
		let changes = steps.flatMap { $0.facts.changes ?? [] }
		let failed = steps.count(where: \.failed)
		VStack(alignment: .leading, spacing: 2) {
			Button { reveal { isOpen.toggle() } } label: {
				QuietLine(isOpen: isOpen) {
					let kind = (running ?? steps.last)?.kind
					Image(systemName: kind?.icon ?? "bubble.left.fill").font(.system(size: 11.5, weight: .bold)).foregroundStyle(kind?.color ?? .of(.magenta)).frame(width: 17)
					if let running { Shimmer { Text(running.title).foregroundStyle(Color.ink) } } else { Text(items.summary).foregroundStyle(Color.quiet) }
					if !changes.isEmpty { Delta(added: changes.reduce(0) { $0 + $1.added }, removed: changes.reduce(0) { $0 + $1.removed }) }
					if failed > 0 { Text("\(failed) failed").foregroundStyle(Color.bad) }
					if let start = running?.startedAt { Clock(since: start).font(.mono(12)).foregroundStyle(Color.faint) }
				}
			}
			.buttonStyle(.plain)
			.accessibilityIdentifier("work")
			if isOpen {
				VStack(alignment: .leading, spacing: 2) { ForEach(items) { ItemRow(item: $0, context: context) } }
					.padding(.leading, 11)
					.overlay(alignment: .leading) { Rectangle().fill(Color.hair).frame(width: 1.5).padding(.vertical, 6) }
					.padding(.leading, 7)
			}
		}
		.sensoryFeedback(.selection, trigger: isOpen)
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
		}
	}

	private func line(icon: String, color: Color, title: String, detail: String? = nil, face: String? = nil, step: Step? = nil, @ViewBuilder content: () -> some View) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			Button { reveal { isOpen.toggle() } } label: {
				QuietLine(isOpen: isOpen) {
					if let face { Face(name: face, size: 18) } else { Image(systemName: step?.failed == true ? "xmark" : icon).font(.system(size: 11.5, weight: .bold)).foregroundStyle(step?.failed == true ? .bad : color).frame(width: 17) }
					if step?.isRunning == true { Shimmer { Text(title).foregroundStyle(Color.ink) } } else { Text(title).font(step?.command == nil ? .text(14, .medium) : .mono(12.5)).foregroundStyle(face.map { Color.own($0) } ?? (isOpen ? .ink : .quiet)) }
					if let detail { Text(detail).font(.text(14)).foregroundStyle(Color.faint) }
					if let changes = step?.facts.changes, !changes.isEmpty { Delta(added: changes.reduce(0) { $0 + $1.added }, removed: changes.reduce(0) { $0 + $1.removed }) }
					if let step { StepTime(step: step) }
				}
			}
			.buttonStyle(.plain)
			.accessibilityIdentifier("item")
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
		let asked = step.arguments["questions"]?.array?.compactMap { $0["question"]?.string } ?? []
		VStack(alignment: .leading, spacing: 9) {
			ForEach(Array((answers.isEmpty ? asked.map { Facts.Answer(question: $0, answer: nil) } : answers).enumerated()), id: \.offset) { _, answer in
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
			if step.isRunning, let start = step.startedAt { Clock(since: start) } else if let seconds = step.seconds, seconds >= 0.95 { Text(Clock.span(Int(seconds.rounded()))) }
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
				var full = shown
				if let call = try await called.blocks.first(where: { $0.id == shown.call }) { full = Step(call: call, id: shown.id, in: source, at: shown.startedAt) }
				full.end(with: try await ended)
				whole = full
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

	private func sources(_ sources: [Facts.Source]) -> some View {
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

extension Step {
	/// The part that counts of a command that does not say what it is for.
	var command: String? {
		guard kind == .run, intent == nil, let parts = body?.withoutFolder.split(separator: /\n|\s*;\s+|\s+&&\s+/), let first = parts.first else { return nil }
		// These only prepare the one that does the work.
		let preparing = ["set ", "export ", "echo ", "cd ", "source ", "#"]
		return (parts.first { part in !preparing.contains(where: part.hasPrefix) } ?? first).trimmingCharacters(in: .whitespaces)
	}
	/// What a line says: what the step is for in the model's words, or what it does.
	var title: String {
		if let intent { return intent }
		return switch kind {
		case .run: command ?? "Command"
		case .code: "Ran \(languageName)"
		case .edit: "Edited \(files.isEmpty ? "a file" : files.prefix(3).joined(separator: ", "))"
		case .read: "Read \(file)"
		case .search: subject.isEmpty ? tool : "Searched \(subject)"
		case .web: subject.isEmpty ? "Looked something up" : subject
		case .agent: "Started \((facts.agents ?? []).compactMap(\.id).joined(separator: ", "))"
		case .wait: "Waiting"
		case .memory: tool.lowercased() == "skill" ? "Loaded \(subject)" : tool == "recall" || tool == "reflect" ? "Remembered" : "Noted"
		case .ask: "Asked you"
		case .todo: "Todos: \(arguments["task"]?.string ?? arguments["op"]?.string ?? "updated")"
		case .message: "To \(facts.to ?? subject): \((body ?? "").firstLine)"
		case .other: subject.isEmpty ? tool : "\(tool) \(subject)"
		}
	}

	var languageName: String {
		switch facts.language ?? arguments["language"]?.string {
		case "py", "python": "Python"
		case "js", "javascript", "ts": "JavaScript"
		case let name?: name
		case nil: "code"
		}
	}
	var language: Language { kind == .run ? .shell : Language(facts.language ?? arguments["language"]?.string ?? "ts") }
}

/// A file and what changed in it.
struct FileChange: View {
	let change: Facts.Change
	let limit: Int?

	var body: some View {
		VStack(alignment: .leading, spacing: 7) {
			let parts = (change.path ?? "file").split(separator: "/").map(String.init)
			HStack(spacing: 8) {
				Text(parts.last ?? "file").font(.mono(13, .semibold)).foregroundStyle(Color.ink)
				Text(parts.dropLast().suffix(2).joined(separator: "/")).font(.mono(11.5)).foregroundStyle(Color.faint).truncationMode(.head)
				Spacer(minLength: 0)
				Delta(added: change.added, removed: change.removed)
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
	let status: Wire.TodoStatus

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
	let reply: Session.Reply

	private enum Piece: Identifiable {
		case words(Session.Reply.Block)
		case calls([Session.Reply.Block])
		var id: Int {
			switch self {
			case .words(let block): block.id
			case .calls(let blocks): blocks[0].id
			}
		}
	}

	/// The newest part of it: an hour of work can be one reply.
	private var pieces: [Piece] {
		var pieces: [Piece] = []
		for block in reply.blocks.suffix(40) {
			if block.kind != .call { pieces.append(.words(block)) } else if case .calls(let blocks)? = pieces.last { pieces[pieces.count - 1] = .calls(blocks + [block]) } else { pieces.append(.calls([block])) }
		}
		return pieces
	}

	var body: some View {
		let last = reply.blocks.last?.id
		ForEach(pieces) { piece in
			switch piece {
			case .words(let block):
				if block.kind == .thinking { ThoughtRow(text: block.text, isLive: block.id == last) } else { MarkdownView(text: block.text, isWet: block.id == last).equatable() }
			case .calls(let blocks): calls(blocks, isLast: blocks.last?.id == last)
			}
		}
	}

	private func calls(_ blocks: [Session.Reply.Block], isLast: Bool) -> some View {
		let call = blocks[blocks.count - 1]
		let kind = Step.Kind(tool: call.tool ?? "")
		return HStack(spacing: 8) {
			Image(systemName: kind.icon).font(.system(size: 11.5, weight: .bold)).foregroundStyle(kind.color).frame(width: 17)
			if isLast { Shimmer { Text(call.intent ?? "Preparing \(call.tool ?? "a step")").foregroundStyle(Color.ink) } } else { Text(blocks.count == 1 ? call.intent ?? call.tool ?? "1 step" : "\(blocks.count) steps").foregroundStyle(Color.quiet) }
			if isLast, call.lines > 1 { Text("\(call.lines) lines").font(.mono(12)).foregroundStyle(Color.faint).contentTransition(.numericText(value: Double(call.lines))) }
			Spacer(minLength: 0)
		}
		.font(.text(14, .medium)).lineLimit(1).frame(minHeight: 26)
	}
}
