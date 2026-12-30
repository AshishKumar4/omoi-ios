import OmpKit
import OmpRpc
import SwiftUI

struct MarkdownView: View, Equatable {
	nonisolated static func == (a: Self, b: Self) -> Bool { (a.text, a.isWet, a.size, a.fills, a.whole, a.source) == (b.text, b.isWet, b.size, b.fills, b.whole, b.source) && (a.clicked == nil) == (b.clicked == nil) }

	let text: String
	/// Still being written: the last words fade in.
	var isWet = false
	var size: CGFloat = 16.5
	/// As wide as there is room, or as its text.
	var fills = true
	/// All of it, where `text` is only the start.
	var whole: String?
	/// Whose text it is, when it is not the session's own.
	var source: String?
	/// A click on its text that selects nothing.
	var clicked: (@MainActor () -> Void)?

	var body: some View {
		let blocks = MarkdownBlock.blocks(of: text)
		VStack(alignment: .leading, spacing: 12) {
			ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
				#if os(macOS)
					MacBlock(block: block, index: index, isWet: isWet && index == blocks.count - 1, size: size, source: source, clicked: clicked)
				#else
					view(of: block, isWet: isWet && index == blocks.count - 1).opensToRead(whole ?? text, block: index, from: source)
				#endif
			}
		}
		.font(.text(size))
		.foregroundStyle(Color.ink)
		.frame(maxWidth: fills ? .infinity : nil, alignment: .leading)
		#if os(macOS)
			.commentsOnWhole(blocks.enumerated().flatMap { MacBlock.paths(of: $1, at: $0) }, behind: true)
		#endif
	}

	@ViewBuilder private func view(of block: MarkdownBlock, isWet: Bool) -> some View {
		switch block {
		case .paragraph(let text): Text(isWet ? Self.drying(Self.inline(text)) : Self.inline(text)).lineSpacing(4.5)
		case .heading(let level, let text):
			Text(Self.inline(text)).font(.text(level < 2 ? size + 5 : level == 2 ? size + 2.5 : size + 0.5, .bold)).foregroundStyle(Self.heading(level)).padding(.top, 7)
		case .item(let depth, let marker, let text):
			HStack(alignment: .firstTextBaseline, spacing: 9) {
				if marker == "•" { Circle().fill(Color.accent.opacity(depth > 0 ? 0.55 : 1)).frame(width: 5.5, height: 5.5).offset(y: -3) } else {
					Text(marker).font(.mono(size - 2.5, .semibold)).foregroundStyle(Color.accent).frame(minWidth: 19, alignment: .leading)
				}
				Text(Self.inline(text)).lineSpacing(3.5)
			}
			.padding(.leading, CGFloat(depth) * 18 + 2)
		case .quote(let text):
			Text(Self.inline(text)).italic().lineSpacing(3.5).foregroundStyle(Color.quiet).padding(.leading, 13)
				.overlay(alignment: .leading) { Capsule().fill(Color.accent.opacity(0.7)).frame(width: 3) }
		case .code(let language, let code, let isNested): CodeBlock(language: language, code: code).padding(.leading, isNested ? 20 : 0)
		case .table(let rows, let trailing): TableView(rows: rows, trailing: trailing, size: size)
		case .rule: Rectangle().fill(Color.hair).frame(height: 1).padding(.vertical, 4)
		}
	}

	private static func drying(_ text: AttributedString) -> AttributedString {
		var text = text
		let steps = 5
		var end = text.endIndex
		for step in 0..<steps {
			guard let start = text.characters.index(end, offsetBy: -7, limitedBy: text.startIndex) else { break }
			text[start..<end].foregroundColor = .ink.opacity(0.22 + 0.15 * Double(step))
			end = start
		}
		return text
	}

	/// As in OMP's terminal: a hue for each depth.
	static func heading(_ level: Int) -> Color { .of(level < 2 ? .magenta : level == 2 ? .yellow : .blue2) }

	/// Emphasis, code and links in the colors OMP's terminal gives them.
	static func inline(_ text: String, codeSize: CGFloat = 14) -> AttributedString {
		let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
		var styled = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
		for run in styled.runs {
			if run.inlinePresentationIntent?.contains(.code) == true {
				styled[run.range].font = .mono(codeSize)
				styled[run.range].foregroundColor = .of(.green)
			} else if let link = run.link {
				// A file is on the PC: its name says which, and a tap could not open it.
				let opens = link.scheme?.hasPrefix("http") == true || link.scheme == "mailto"
				if !opens { styled[run.range].link = nil }
				styled[run.range].foregroundColor = .of(opens ? .link : .green)
				styled[run.range].underlineStyle = opens ? .single : nil
			} else if let intent = run.inlinePresentationIntent, intent.contains(.stronglyEmphasized) || intent.contains(.emphasized) {
				styled[run.range].foregroundColor = .of(.magenta)
			}
		}
		return text.contains("://") ? linked(styled) : styled
	}

	private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

	/// Addresses that stand in the text as they are.
	private static func linked(_ text: AttributedString) -> AttributedString {
		var text = text
		let plain = String(text.characters)
		for match in links?.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) ?? [] {
			guard let url = match.url, url.scheme?.hasPrefix("http") == true, let range = Range(match.range, in: text) else { continue }
			guard text[range].runs.allSatisfy({ $0.link == nil && $0.inlinePresentationIntent?.contains(.code) != true }) else { continue }
			text[range].link = url
			text[range].foregroundColor = .of(.link)
			text[range].underlineStyle = .single
		}
		return text
	}
}

private struct CodeBlock: View {
	let language: String
	let code: String
	#if os(macOS)
		/// Where its lines stand in the conversation, to select them.
		var key: PieceKey?
	#endif
	@State private var copied = false
	@State private var isOpen = false
	@Environment(\.reveal) private var reveal

	private static let few = 18

	/// What a block shows, worked out once for its code and language: its body is asked again and again, and working
	/// this out and painting the code were most of what a row of long code cost (measure's sample of it).
	private struct Shape {
		let lines: Int
		/// Commands and plain text break into the next line. Code does not, nor what is drawn with characters.
		let breaks: Bool
		/// Lines of a drawing have to touch.
		let spacing: CGFloat
		/// Its first lines, where it is long.
		let start: String
	}

	@MainActor private static let shapes = Remembered<Shape>()

	@MainActor private static func shape(of code: String, language: String) -> Shape {
		shapes(language + "\u{0}" + code) {
			let lines = code.count { $0 == "\n" } + 1
			let isText = ["", "text", "txt", "sh", "bash", "shell", "zsh", "console", "markdown", "md"].contains(language.lowercased())
			return Shape(
				lines: lines,
				breaks: isText && !code.contains(/[│├└┌┐┘┤─━═║╔╗]|\S {3,}\S/),
				spacing: code.contains(/[│║]/) ? 0 : 2.5,
				start: lines <= few + 4 ? code : code.split(separator: "\n", omittingEmptySubsequences: false).prefix(few).joined(separator: "\n"))
		}
	}

	var body: some View {
		let shape = Self.shape(of: code, language: language)
		let lines = shape.lines
		let shown = isOpen ? code : shape.start
		VStack(alignment: .leading, spacing: 0) {
			HStack {
				Text(language.isEmpty ? "text" : language).font(.mono(11.5, .semibold)).foregroundStyle(Color.faint)
				Spacer()
				Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "square.on.square") {
					Platform.copy(code)
					copied = true
				}
				.font(.text(12, .semibold)).foregroundStyle(copied ? Color.good : .faint).labelStyle(TightLabel()).buttonStyle(.plain)
			}
			.padding(.horizontal, 12)
			.frame(height: 32)
			.background(Color.raised.opacity(0.6))
			let spacing = shape.spacing
			#if os(macOS)
				let letters = Self.letters(shown, language: language, spacing: spacing)
				PlacedTexts { [key = key ?? PieceKey(row: "", path: [])] in Self.placed(letters, key: key, breaks: shape.breaks, in: $0) }
			#else
				let text = Text(Self.paint(shown, language: language)).font(.code).lineSpacing(spacing).padding(12)
				if shape.breaks { text.frame(maxWidth: .infinity, alignment: .leading) } else { ScrollView(.horizontal) { text.fixedSize() }.scrollIndicators(.hidden).fadesAtSide() }
			#endif
			if shown.count < code.count {
				Button("Show all \(lines) lines") { reveal { isOpen = true } }.font(.text(13, .semibold)).foregroundStyle(Color.accent).buttonStyle(.plain).padding([.horizontal, .bottom], 12)
			}
		}
		.surface(radius: 14)
	}

	#if os(macOS)
		@MainActor private static let lettered = Remembered<NSAttributedString>()

		/// The code painted and set, once for its words, language and spacing.
		@MainActor static func letters(_ code: String, language: String, spacing: CGFloat) -> NSAttributedString {
			lettered("\(language)\u{0}\(spacing)\u{0}\(Look.shared.themes)\u{0}\(Look.shared.size)\u{0}\(code)") {
				let text = Lettering.letters(code.painted(as: Language(language)), font: Lettering.mono(12.5), color: .ink, codeSize: 12.5)
				text.addAttribute(.paragraphStyle, value: Lettering.paragraph(spacing: spacing, breaks: .byCharWrapping), range: NSRange(location: 0, length: text.length))
				return text
			}
		}

		/// The code in the room it has: all of a line that does not break scrolls into sight.
		@MainActor private static func placed(_ letters: NSAttributedString, key: PieceKey, breaks: Bool, in room: CGFloat) -> Placement {
			let set = Measurer.room(of: letters, width: breaks ? room - 24 : nil).size
			// A line set in exactly its own width can break by a rounding.
			let frame = CGRect(x: 12, y: 12, width: breaks ? room - 24 : set.width + 2, height: set.height)
			let cell = Placement.Cell(key: key, text: letters, source: "the code", frame: frame)
			let (size, whole) = (CGSize(width: room, height: set.height + 24), CGSize(width: frame.maxX + 12, height: set.height + 24))
			return whole.width <= room ? Placement(cells: [cell], size: size) : Placement(cells: [], size: size, rest: (0, Placement(cells: [cell], size: whole)))
		}
	#else
		@MainActor private static let paints = Remembered<AttributedString>()

		/// The code painted, once for its words and language.
		@MainActor static func paint(_ code: String, language: String) -> AttributedString {
			paints(language + "\u{0}" + code) { code.painted(as: Language(language)) }
		}
	#endif
}

#if os(macOS)
	/// A block of the conversation as the Mac shows it: its texts are pieces, selected as one with all the others.
	private struct MacBlock: View {
		let block: MarkdownBlock
		let index: Int
		let isWet: Bool
		let size: CGFloat
		let source: String?
		let clicked: (@MainActor () -> Void)?
		@Environment(\.row) private var row

		private var key: PieceKey { PieceKey(row: row ?? "", path: [index]) }

		/// Where the texts of a block stand in its row: the block, or each cell of a table.
		static func paths(of block: MarkdownBlock, at index: Int) -> [[Int]] {
			guard case .table(let rows, _) = block else { return [[index]] }
			return rows.enumerated().flatMap { line, cells in cells.indices.map { [index, line, $0] } }
		}

		var body: some View {
			switch block {
			case .paragraph(let text): piece(MarkdownView.inline(text), Lettering.text(size), spacing: 4.5, dries: isWet)
			case .heading(let level, let text):
				piece(MarkdownView.inline(text), Lettering.text(level < 2 ? size + 5 : level == 2 ? size + 2.5 : size + 0.5, .bold), color: MarkdownView.heading(level), spacing: 4.5).padding(.top, 7)
			case .item(let depth, let marker, let text):
				// The mark stands on the first line: SwiftUI does not learn the baseline of a view of the platform.
				let line = Lettering.text(size).ascender - Lettering.text(size).descender
				HStack(alignment: .top, spacing: 9) {
					if marker == "•" { Circle().fill(Color.accent.opacity(depth > 0 ? 0.55 : 1)).frame(width: 5.5, height: 5.5).padding(.top, (line - 5.5) / 2) } else {
						Text(marker).font(.mono(size - 2.5, .semibold)).foregroundStyle(Color.accent).frame(minWidth: 19, alignment: .leading).padding(.top, 2)
					}
					piece(MarkdownView.inline(text), Lettering.text(size), spacing: 3.5)
				}
				.padding(.leading, CGFloat(depth) * 18 + 2)
			case .quote(let text):
				piece(MarkdownView.inline(text), Lettering.text(size).italic, color: .quiet, spacing: 3.5).padding(.leading, 13)
					.overlay(alignment: .leading) { Capsule().fill(Color.accent.opacity(0.7)).frame(width: 3) }
			case .code(let language, let code, let isNested):
				CodeBlock(language: language, code: code, key: key).padding(.leading, isNested ? 20 : 0).commentsOnWhole([[index]])
			case .table(let rows, let trailing): TableView(rows: rows, trailing: trailing, size: size, block: index).commentsOnWhole(Self.paths(of: block, at: index))
			case .rule: Rectangle().fill(Color.hair).frame(height: 1).padding(.vertical, 4)
			}
		}

		private func piece(_ styled: AttributedString, _ font: NSFont, color: Color = .ink, spacing: CGFloat, dries: Bool = false) -> some View {
			let text = Lettering.letters(styled, font: font, color: color)
			text.addAttribute(.paragraphStyle, value: Lettering.paragraph(spacing: spacing), range: NSRange(location: 0, length: text.length))
			if dries { Lettering.drying(text, color: color) }
			return TextPiece(key: key, text: text, source: source, clicked: clicked)
		}
	}
#endif

extension EnvironmentValues {
	/// Binds where a text goes back to the message field: called when the work begins (the change of a waiting message),
	/// it gives the way into the field of the conversation shown then, which a text later takes, whatever shows by then.
	@Entry var keepsInField: (@MainActor () -> @MainActor (String) -> Void)?
}

/// A waiting message asked to open for a change from elsewhere: ↑ in an empty message field.
@MainActor @Observable final class WaitingEdits {
	static let shared = WaitingEdits()
	var asked: Pending.ID?

	/// The newest message the PC holds opens, if there is one.
	func askLast(in session: Session) -> Bool {
		guard let last = session.outbox.last(where: { $0.isTaken && $0.problem == nil && session.canEdit($0.submission) }) else { return false }
		asked = last.id
		return true
	}
}

/// A message on its way: it waits for the PC, or was refused. One the PC holds can be changed in its place before the agent
/// reads it: a double click, Edit in its menu or ↑ in an empty message field make it a field, Return saves, Esc leaves it
/// as it was (CONTRACT 3e).
struct PendingView: View {
	let message: Pending
	let session: Session
	@State private var edit = WaitingEdit()
	@State private var takenBack: String?
	@Environment(\.keepsInField) private var keepsInField

	private var canChange: Bool { message.isTaken && message.problem == nil && session.canEdit(message.submission) }
	private var canTakeBack: Bool { session.canTakeBack(message.submission) }
	/// Where it stands in the PC's line, where the PC tells it by number.
	private var place: Wire.FollowWaiting? { session.status.waiting?.first { $0.submission == message.submission } }

	/// What becomes of it now, in a few words.
	private var state: String {
		if message.editing != nil { return "Changing…" }
		// The PC tells its line by number (no line when nothing waits) and it is not in it, though not written down yet:
		// the agent has it.
		if message.isTaken, session.canEditWaiting || session.canRemoveWaiting, place == nil { return "The agent has it" }
		if let place { return (place.kind == .followUp ? "After this" : "Next") + ", waits for the agent" }
		return message.isTaken ? "On your PC, waits for the agent" : session.isCurrent ? "Sending" : "Waits for your PC"
	}

	var body: some View {
		VStack(alignment: .trailing, spacing: 6) {
			if edit.text != nil {
				WaitingField(edit: edit) { edit.save(message.submission, from: message.text, in: session) }
			} else {
				// A change on its way shows as it will be.
				PromptBubble(prompt: Turn.Prompt(text: message.editing?.text ?? message.text, images: message.images.count), isPlain: true).opacity(0.6)
					.contentShape(.rect)
					.onTapGesture(count: 2) { if canChange { change() } }
					.contextMenu {
						if canChange { Button("Edit", systemImage: "pencil", action: change) }
						if canTakeBack { Button("Take Back", systemImage: "xmark.circle", action: takeBack) }
					}
					.help(canChange ? "Double-click to change it before the agent reads it" : "")
					.onChange(of: WaitingEdits.shared.asked) { _, asked in
						guard asked == message.id else { return }
						WaitingEdits.shared.asked = nil
						if canChange { change() }
					}
			}
			if let outcome = edit.outcome ?? takenBack { Text(outcome).font(.meta).foregroundStyle(Color.quiet) }
			if message.asks {
				// It goes again only when the owner says so: once more could be twice.
				Text(message.isTakenBack ? "Taken back at the terminal." : "It may not have reached your PC.").font(.meta).foregroundStyle(Color.quiet)
				HStack(spacing: 18) {
					Button("Discard") { session.discard(message.id) }.foregroundStyle(Color.quiet)
					Button("Send again") { session.retry(message.id) }.bold().foregroundStyle(Color.accent)
				}
				.font(.meta)
			} else if let problem = message.problem {
				Text(problem).font(.meta).foregroundStyle(Color.bad)
				HStack(spacing: 18) {
					Button("Discard") { session.discard(message.id) }.foregroundStyle(Color.quiet)
					Button("Try again") { session.retry(message.id) }.bold().foregroundStyle(Color.accent)
				}
				.font(.meta)
			} else if let waits = message.waits {
				// Not sent while it cannot be noted: after a restart it would be lost, or go out a second time.
				Text("Not sent yet: \(waits.sentence)").font(.meta).foregroundStyle(waits == .starting ? Color.quiet : Color.bad)
			} else {
				HStack(spacing: 8) {
					Label(state, systemImage: "clock").font(.text(12.5)).foregroundStyle(Color.faint)
					if canTakeBack {
						Button("Take back", systemImage: "xmark.circle.fill", action: takeBack).labelStyle(.iconOnly).font(.text(12.5)).foregroundStyle(Color.faint).buttonStyle(.plain)
					}
				}
			}
		}
		.frame(maxWidth: .infinity, alignment: .trailing)
		// A change not sent yet goes back to its message field when the message cannot be changed any more, or goes.
		.onChange(of: canChange) { if !canChange { edit.left() } }
		.onDisappear { edit.left() }
	}

	private func change() { edit.begin(message.text, keep: keepsInField?()) }

	/// By its number: its words come back to the message field (editsNotTaken), so this says only what went otherwise.
	private func takeBack() {
		Task {
			do {
				if try await !session.takeBack(message.submission) { takenBack = "The agent has it already." }
			} catch {
				takenBack = "Not taken back: \(error.localizedDescription)"
			}
		}
	}
}

/// A waiting message as a field in its place (CONTRACT 3e): Return saves, Esc and Cancel leave it as it was. It stays
/// until the PC answered.
struct WaitingField: View {
	let edit: WaitingEdit
	let save: () -> Void
	@FocusState private var isFocused: Bool

	var body: some View {
		VStack(alignment: .trailing, spacing: 6) {
			TextField("Message", text: Binding(get: { edit.text ?? "" }, set: { edit.text = $0 }), axis: .vertical)
				.lineLimit(1...12)
				.textFieldStyle(.plain)
				.font(.reading)
				.focused($isFocused)
				.disabled(edit.isSending)
				.onSubmit(save)
				#if os(macOS)
					.onExitCommand(perform: edit.cancel)
				#endif
				.padding(.horizontal, 16)
				.padding(.vertical, 11)
				.background(Color.accent.opacity(0.16), in: .rect(cornerRadius: 20, style: .continuous))
				.overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.accent.opacity(0.6), lineWidth: 1) }
				.onAppear { isFocused = true }
			HStack(spacing: 18) {
				Button("Cancel", action: edit.cancel).foregroundStyle(Color.quiet)
				Button("Save", action: save).bold().foregroundStyle(Color.accent)
			}
			.font(.meta)
			.buttonStyle(.plain)
			.disabled(edit.isSending)
		}
	}
}

/// The change of one waiting message, from its first letter to the PC's answer (CONTRACT 3e). Where its text goes back
/// to when it comes too late is bound when it begins; the field stays until the answer, and keeps its text when the
/// change fails. A change whose message goes before it is sent goes back to its message field.
@MainActor @Observable final class WaitingEdit {
	/// What the field holds, while it is open.
	var text: String?
	private(set) var isSending = false
	private(set) var outcome: String?
	@ObservationIgnored private var keep: (@MainActor (String) -> Void)?
	/// What it said when the change began.
	@ObservationIgnored private var original = ""

	func begin(_ text: String, keep: (@MainActor (String) -> Void)?) { (self.text, original, outcome, self.keep) = (text, text, nil, keep) }

	func cancel() { if !isSending { text = nil } }

	/// The message cannot be changed any more: a change never sent goes back to its field from here; nothing goes back for
	/// a field that was opened and not changed.
	func left() {
		guard let text, !isSending else { return }
		self.text = nil
		let new = text.trimmingCharacters(in: .whitespacesAndNewlines)
		if new != original.trimmingCharacters(in: .whitespacesAndNewlines) { give(new) }
	}

	func save(_ submission: String, from old: String, in session: Session) {
		guard let written = text, !isSending else { return }
		let new = written.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !new.isEmpty, new != old else { return text = nil }
		isSending = true
		Task { [self] in
			defer { isSending = false }
			// A change that went is the session's: it settles it, and gives back what did not take (editsNotTaken).
			do {
				let isChanged = try await session.edit(submission, to: new)
				text = nil
				if !isChanged { outcome = "Too late: your change goes back into the message field." }
			} catch {
				let isHeld = session.outbox.contains { $0.submission == submission && $0.editing != nil }
				let isGivenBack = session.editsNotTaken.contains { $0.submission == submission }
				if isGivenBack || isHeld { text = nil }
				// Refused before it went, or not written down: the change is still here, in the field.
				outcome = "Not changed: \(error.localizedDescription)" + (isGivenBack ? " Your change goes back into the message field." : "")
			}
		}
	}

	private func give(_ new: String) {
		guard !new.isEmpty else { return }
		keep?(new)
	}
}
