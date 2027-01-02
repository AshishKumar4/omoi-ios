import OmpKit
import SwiftUI

/// A text the reader held, and the part of it that was under the finger.
struct Passage: Identifiable {
	let id = UUID()
	let text: String
	/// Shown as it is, not as Markdown.
	let isPlain: Bool
	/// Which of its Markdown blocks was held; nil stands for all of it.
	let block: Int?
	/// Whose text it is, in words to the one who gets the comments, when it is not the recipient's own.
	let source: String?
	/// The row it stands in; none has a reply that is still being written.
	let row: String?
}

/// Where the comments on a text go. It is settled when the text opens: what a session or an agent does meanwhile must
/// not send them to someone else.
struct Recipient {
	/// They wait beside the message field of this conversation, and go with the next message in it.
	let conversation: String
	/// How the text is called to them.
	let source: String
	/// False where nobody can be written to.
	let canWrite: Bool
	/// Where a pin goes: the session whose agents it binds (`/keep`); none where nothing is pinned from these texts.
	var session: Session?
}

/// Opens a text as a page to select in, copy from and comment on.
///
/// The conversation is laid out upside down, and what the menus of the system lift out of it comes out crushed. Its
/// texts open on a page of their own instead, where one selection can also reach over many paragraphs.
struct Read: Equatable {
	/// The conversation whose texts these are.
	var conversation = ""
	var open: @MainActor (Passage) -> Void = { _ in }
	nonisolated static func == (a: Self, b: Self) -> Bool { a.conversation == b.conversation }
}

extension EnvironmentValues {
	@Entry var read = Read()
	/// The row of the conversation a text stands in.
	@Entry var row: String?
}

extension View {
	/// Held, it opens `text` with this part of it selected.
	func opensToRead(_ text: String, isPlain: Bool = false, block: Int? = nil, from source: String? = nil) -> some View {
		modifier(Held(text: text, isPlain: isPlain, block: block, source: source))
	}

	/// The texts in it can be held, and commented on for `recipient`.
	func readsTexts(recipient: @escaping () -> Recipient) -> some View { modifier(Reading(recipient: recipient)) }
}

private struct Held: ViewModifier {
	let text: String
	let isPlain: Bool
	let block: Int?
	let source: String?
	@Environment(\.read) private var read
	@Environment(\.row) private var row

	func body(content: Content) -> some View {
		#if os(iOS)
			content
				.contentShape(.rect)
				.onLongPressGesture(minimumDuration: 0.35, perform: open)
				.accessibilityAction(named: "Select text", open)
		#else
			// On the Mac the texts are selected and commented on where they are.
			content
		#endif
	}

	private func open() { read.open(Passage(text: text, isPlain: isPlain, block: block, source: source, row: row)) }
}

private struct Reading: ViewModifier {
	let recipient: () -> Recipient
	@State private var opened: Opened?

	private struct Opened: Identifiable {
		let passage: Passage
		let recipient: Recipient
		var id: UUID { passage.id }
	}

	func body(content: Content) -> some View {
		#if os(iOS)
			content
				.environment(\.read, Read(conversation: recipient().conversation) { opened = Opened(passage: $0, recipient: recipient()) })
				.sheet(item: $opened) { ReaderSheet(passage: $0.passage, recipient: $0.recipient) }
				.sensoryFeedback(.impact(weight: .medium), trigger: opened?.id) { $1 != nil }
		#else
			content.environment(\.selecting, selecting())
		#endif
	}

	#if os(macOS)
		/// That of the conversation, which pins go from to the recipient's session.
		private func selecting() -> Selecting {
			let recipient = recipient()
			let selecting = Selecting.of(recipient.conversation, source: recipient.source)
			selecting.pinsTo = recipient.session
			return selecting
		}
	#endif
}

#if os(iOS)
extension Session {
	/// The name its comments are kept under.
	var commented: String { sessionId ?? "\(pid)" }
}

/// The comments of a conversation that were not sent yet, for as long as the app runs: they go with its next message.
@MainActor @Observable final class Comments {
	/// One of them, and the text it is on.
	struct Waiting: Identifiable {
		let note: Note
		let passage: Passage
		var id: Note.ID { note.id }
	}

	fileprivate var drafts: [Draft] = []
	private static var conversations: [String: Comments] = [:]

	static func of(_ conversation: String) -> Comments {
		if let found = conversations[conversation] { return found }
		let made = Comments()
		conversations[conversation] = made
		return made
	}

	var all: [Waiting] { drafts.flatMap { draft in draft.notes.map { Waiting(note: $0, passage: draft.passage) } } }

	/// What goes out with `text`, as one message; nil where they stay, as beside a command.
	func message(with text: String) -> String? { drafts.flatMap(\.said).message(with: text) }

	/// They went out, or the user wants them no more.
	func remove(_ ids: [Note.ID]) {
		for draft in drafts where draft.notes.contains(where: { ids.contains($0.id) }) { draft.notes.removeAll { ids.contains($0.id) } }
	}

	/// The one they were for cannot be written to any more: they are for another now, to whom their texts are `source`.
	func move(to other: Comments, as source: String) {
		for draft in drafts {
			draft.kind = source
			other.adopt(draft)
		}
		drafts = []
	}

	#if DEBUG
		/// A comment as if it were made in the text, for the pictures.
		func add(_ text: String, on passage: Passage) {
			let draft = on(passage, from: "your reply")
			draft.open(passage, shown: passage.text)
			draft.notes.append(Note(on: nil, of: passage.text, text: text))
		}
	#endif

	private func adopt(_ draft: Draft) {
		draft.comments = self
		drafts.append(draft)
	}

	/// The notes on `passage`: a reply that was still being written may have grown since, and is a row now.
	fileprivate func on(_ passage: Passage, from source: String) -> Draft {
		let fitting = drafts.filter { $0.passage.isPlain == passage.isPlain && passage.text.hasPrefix($0.passage.text) }
		return fitting.first { $0.passage.row == passage.row } ?? fitting.first { $0.passage.row == nil } ?? Draft(on: passage, kind: passage.source ?? source, in: self)
	}
}

/// The notes on one text. Every page of the text has the same ones.
@MainActor @Observable private final class Draft {
	fileprivate(set) var passage: Passage
	/// The text as it is read, by whose beginning it is called.
	@ObservationIgnored private var shown = ""
	/// How the text is called to the one who gets them.
	@ObservationIgnored fileprivate var kind: String
	@ObservationIgnored fileprivate weak var comments: Comments?
	/// One with notes is found again when its text is opened again.
	var notes: [Note] = [] {
		didSet {
			guard let comments, notes.isEmpty == comments.drafts.contains(where: { $0 === self }) else { return }
			if notes.isEmpty { comments.drafts.removeAll { $0 === self } } else { comments.drafts.append(self) }
		}
	}

	init(on passage: Passage, kind: String, in comments: Comments) { (self.passage, self.kind, self.comments) = (passage, kind, comments) }

	/// The text is open: a reply can have gone on since the notes were made.
	func open(_ passage: Passage, shown: String) {
		(self.passage, self.shown) = (passage, shown)
		if !notes.isEmpty { notes = notes.map { $0.anchored(in: shown) } }
	}

	/// As they go out, each naming the text it is on.
	var said: [Note] {
		let source = passageSource(kind: kind, passage: shown)
		return notes.map { $0.on(source) }
	}
}

/// The comments that go with the next message, in the box it is written in: a tap opens the text again, to change one.
struct CommentChips: View {
	let comments: Comments
	@Environment(\.read) private var read

	var body: some View {
		ScrollView(.horizontal) {
			HStack(spacing: 7) {
				ForEach(comments.all) { waiting in
					HStack(spacing: 6) {
						Image(systemName: waiting.note.quote == nil ? "text.bubble" : "text.quote").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.attention)
						Text(waiting.note.text).font(.text(13.5)).foregroundStyle(Color.ink).lineLimit(1).frame(maxWidth: 190, alignment: .leading).fixedSize()
						Button("Remove comment", systemImage: "xmark") { withAnimation(.snappy) { comments.remove([waiting.id]) } }
							.labelStyle(.iconOnly).font(.system(size: 11, weight: .bold)).foregroundStyle(Color.faint).frame(width: 24, height: 34).contentShape(.rect)
					}
					.padding(.leading, 11)
					.padding(.trailing, 4)
					.frame(height: 34)
					.background(Color.attention.opacity(0.16), in: .capsule)
					.contentShape(.capsule)
					.onTapGesture { read.open(waiting.passage) }
				}
			}
			.buttonStyle(.plain)
		}
		.scrollIndicators(.hidden)
	}
}

/// The page: the text above, and a line to comment on what is selected in it.
private struct ReaderSheet: View {
	let passage: Passage
	let recipient: Recipient
	private let page: Manuscript
	@State private var selection: NSRange
	@State private var draft: Draft
	/// The comment being written.
	@State private var comment = ""
	/// The note it changes.
	@State private var editing: Note.ID?
	@State private var copies = 0
	@State private var pins = 0
	@FocusState private var isWriting: Bool
	@Environment(\.dismiss) private var dismiss

	init(passage: Passage, recipient: Recipient) {
		self.passage = passage
		self.recipient = recipient
		let page = Manuscript(passage)
		self.page = page
		_selection = State(initialValue: page.range(of: passage.block))
		_draft = State(initialValue: Comments.of(recipient.conversation).on(passage, from: recipient.source))
	}

	private var notes: [Note] { draft.notes }

	/// What is selected goes to the agents as a pin (`/keep`), word for word, at once, and the selection goes.
	private func pin() {
		guard let session = recipient.session, selection.length > 0, NSMaxRange(selection) <= page.text.length else { return }
		let text = (page.text.string as NSString).substring(with: selection)
		guard !text.allSatisfy(\.isWhitespace) else { return }
		session.pin(text)
		pins += 1
		selection = NSRange(location: selection.location, length: 0)
	}

	private var pinning: (() -> Void)? { recipient.session?.canPin == true ? { pin() } : nil }

	private var isBlank: Bool { comment.allSatisfy(\.isWhitespace) }

	var body: some View {
		VStack(spacing: 0) {
			head
			SelectableText(text: page.text, notes: notes, shows: isWriting ? selection : nil, selection: $selection, comment: { isWriting = true }, pin: pinning) { id in
				if let note = notes.first(where: { $0.id == id }) { edit(note) }
			}
			bar
		}
		.background(Color.page)
		.sheetLook()
		.sensoryFeedback(.success, trigger: copies)
		.sensoryFeedback(.success, trigger: pins)
		.onAppear { draft.open(passage, shown: page.text.string) }
		// What is typed and not added yet counts as well.
		.onDisappear { if !isBlank { add() } }
	}

	private var head: some View {
		HStack(spacing: 10) {
			round("Close", "xmark") { dismiss() }
			Spacer()
			ShareLink(item: draft.said.message() ?? page.text.string) { icon("square.and.arrow.up") }.buttonStyle(.plain).accessibilityLabel("Share")
		}
		.padding(.horizontal, 18)
		.padding(.top, 22)
		.padding(.bottom, 8)
	}

	private var bar: some View {
		VStack(spacing: 10) {
			if !notes.isEmpty {
				ScrollView(.horizontal) { HStack(spacing: 7) { ForEach(notes) { chip($0) } }.padding(.horizontal, 14) }.scrollIndicators(.hidden)
			}
			HStack(alignment: .bottom, spacing: 8) {
				if let editing {
					tool("Remove this comment", "trash", color: .bad) { draft.notes.removeAll { $0.id == editing }; finish() }
				} else {
					tool(selection.length > 0 ? "Copy the selection" : "Copy all", copies > 0 ? "checkmark" : "square.on.square", color: copies > 0 ? .good : .ink, copy)
				}
				TextField(selection.length > 0 ? "Comment on the selection" : "Comment on all of it", text: $comment, axis: .vertical)
					.lineLimit(1...6).font(.reading).focused($isWriting).padding(.vertical, 9).accessibilityIdentifier("comment")
				if !isBlank {
					Button(editing == nil ? "Add comment" : "Save comment", systemImage: editing == nil ? "plus" : "checkmark", action: add)
						.labelStyle(.iconOnly).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.inverse).frame(width: 38, height: 38).background(Color.accent, in: .circle)
				}
			}
			.buttonStyle(.plain)
			.padding(.horizontal, 7)
			.padding(.vertical, 5)
			.background(Color.raised, in: .rect(cornerRadius: 25))
			.padding(.horizontal, 14)
			// They wait in the box of the message field, and go with what is sent from there.
			if !notes.isEmpty, recipient.canWrite {
				Button("Add to message") { dismiss() }.buttonStyle(ProminentButton()).padding(.horizontal, 14)
			}
		}
		.padding(.vertical, 10)
		.overlay(alignment: .top) { Rectangle().fill(Color.hair).frame(height: 0.7) }
		.animation(.snappy, value: notes)
		.onChange(of: selection) { copies = 0 }
	}

	private func chip(_ note: Note) -> some View {
		Button { edit(note) } label: {
			HStack(spacing: 6) {
				Image(systemName: note.quote == nil ? "text.bubble" : "text.quote").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.attention)
				Text(note.text).font(.text(13.5)).foregroundStyle(Color.ink).lineLimit(1).frame(maxWidth: 210, alignment: .leading).fixedSize()
			}
			.padding(.horizontal, 11).frame(height: 34)
			.background(note.id == editing ? Color.attention.opacity(0.25) : .raised, in: .capsule)
		}
		.buttonStyle(.plain)
	}

	private func icon(_ name: String) -> some View {
		Image(systemName: name).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.ink).frame(width: 38, height: 38).glassEffect(.regular.interactive(), in: .circle)
	}

	private func round(_ label: String, _ name: String, action: @escaping () -> Void) -> some View {
		Button(action: action) { icon(name) }.buttonStyle(.plain).accessibilityLabel(label)
	}

	private func tool(_ label: String, _ name: String, color: Color, _ action: @escaping () -> Void) -> some View {
		Button(label, systemImage: name, action: action).labelStyle(.iconOnly).font(.system(size: 16, weight: .semibold)).foregroundStyle(color).frame(width: 38, height: 38).contentShape(.rect)
	}

	private func copy() {
		Platform.copy(page.part(selection))
		copies += 1
	}

	private func edit(_ note: Note) {
		if note.id == editing { return isWriting = true }
		// What was being written is not lost to another note.
		if !isBlank { add() }
		editing = note.id
		comment = note.text
		selection = note.range ?? NSRange()
		isWriting = true
	}

	private func add() {
		let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
		if let index = notes.firstIndex(where: { $0.id == editing }) { draft.notes[index].text = text } else { draft.notes.append(Note(on: selection, of: page.text.string, text: text)) }
		finish()
	}

	private func finish() {
		editing = nil
		comment = ""
		selection.length = 0
		isWriting = false
	}
}

// MARK: Text

/// A text as one page, and where each of its Markdown blocks is on it.
@MainActor private struct Manuscript {
	let text: NSAttributedString
	private let blocks: [NSRange]

	init(_ passage: Passage) {
		let page = NSMutableAttributedString()
		var ranges: [NSRange] = []
		let size = 16.5
		func add(_ styled: AttributedString, _ font: PlatformFont, _ color: Color = .ink, spacing: CGFloat = 4.5, indent: CGFloat = 0, hanging: CGFloat = 0, gap: CGFloat = 12, breaks: NSLineBreakMode = .byWordWrapping) {
			if page.length > 0 { page.append(NSAttributedString(string: "\n")) }
			let start = page.length
			page.append(Lettering.letters(styled, font: font, color: color))
			let style = NSMutableParagraphStyle()
			(style.lineSpacing, style.lineBreakMode) = (spacing, breaks)
			(style.firstLineHeadIndent, style.headIndent) = (indent, indent + hanging)
			if hanging > 0 { style.tabStops = [NSTextTab(textAlignment: .left, location: indent + hanging)] }
			let range = NSRange(location: start, length: page.length - start)
			page.addAttribute(.paragraphStyle, value: style, range: range)
			ranges.append(range)
			guard start > 0, range.length > 0, let first = style.mutableCopy() as? NSMutableParagraphStyle else { return }
			first.paragraphSpacingBefore = gap
			page.addAttribute(.paragraphStyle, value: first, range: NSIntersectionRange((page.string as NSString).paragraphRange(for: NSRange(location: start, length: 0)), range))
		}
		if passage.isPlain {
			add(AttributedString(passage.text), .mono(12.5), spacing: 2.5, breaks: .byCharWrapping)
		} else {
			var isAfterItem = false
			for block in MarkdownBlock.blocks(of: passage.text) {
				let gap: CGFloat = isAfterItem ? 8 : 12
				isAfterItem = false
				switch block {
				case .paragraph(let text): add(MarkdownView.inline(text), .text(size))
				case .heading(let level, let text): add(MarkdownView.inline(text), .text(level < 2 ? size + 5 : level == 2 ? size + 2.5 : size + 0.5, .bold), MarkdownView.heading(level), gap: 19)
				case .item(let depth, let marker, let text):
					add(AttributedString("\(marker)\t") + MarkdownView.inline(text), .text(size), spacing: 3.5, indent: CGFloat(depth) * 18 + 2, hanging: marker == "•" ? 16 : 28, gap: gap)
					isAfterItem = true
				case .quote(let text): add(MarkdownView.inline(text), .text(size).italic, .quiet, spacing: 3.5, indent: 14)
				case .code(let language, let code, let isNested): add(code.painted(as: Language(language)), .mono(12.5), spacing: 2.5, indent: isNested ? 28 : 8, breaks: .byCharWrapping)
				case .table(let rows, _): add(rows.map { MarkdownView.inline($0.joined(separator: "  |  ")) }.reduce(into: AttributedString()) { $0 += ($0.characters.isEmpty ? "" : "\n") + $1 }, .text(size - 2))
				case .picture(let path, let text): add(AttributedString(text.isEmpty ? path : text), .text(size - 2), .quiet)
				case .rule: ranges.append(NSRange(location: page.length, length: 0))
				// As written, to select in and copy from as it is; formulas in a line are so as well.
				case .math(_, let source): add(AttributedString(source), .mono(12.5), spacing: 2.5, indent: 8, breaks: .byCharWrapping)
				}
			}
		}
		text = page
		blocks = ranges
	}

	func range(of block: Int?) -> NSRange {
		guard let block else { return NSRange(location: 0, length: text.length) }
		return blocks.indices.contains(block) ? blocks[block] : NSRange()
	}
	/// What is selected, or everything.
	func part(_ range: NSRange) -> String { range.length > 0 ? (text.string as NSString).substring(with: range) : text.string }

}

@MainActor extension PlatformFont {
	fileprivate static func text(_ size: CGFloat, _ weight: Weight = .regular) -> PlatformFont { Lettering.text(size, weight) }
	fileprivate static func mono(_ size: CGFloat) -> PlatformFont { Lettering.mono(size) }
}
#endif
