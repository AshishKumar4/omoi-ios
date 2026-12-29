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

/// Who gets the comments on a text. It is settled when the text opens: what a session or an agent does meanwhile must
/// not send them to someone else.
struct Recipient {
	/// How the text is called to them.
	let source: String
	/// Nil where nobody can be written to. It throws why the comments did not arrive.
	let send: (@MainActor (String) async throws -> Void)?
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

	/// The texts in it can be held. Comments on them that were not sent stay with `conversation`.
	func readsTexts(in conversation: String, recipient: @escaping () -> Recipient) -> some View {
		modifier(Reading(conversation: conversation, recipient: recipient))
	}
}

private struct Held: ViewModifier {
	let text: String
	let isPlain: Bool
	let block: Int?
	let source: String?
	@Environment(\.read) private var read
	@Environment(\.row) private var row

	func body(content: Content) -> some View {
		content
			.contentShape(.rect)
			.onLongPressGesture(minimumDuration: 0.35, perform: open)
			.accessibilityAction(named: "Select text", open)
	}

	private func open() { read.open(Passage(text: text, isPlain: isPlain, block: block, source: source, row: row)) }
}

private struct Reading: ViewModifier {
	let conversation: String
	let recipient: () -> Recipient
	@State private var opened: Opened?

	private struct Opened: Identifiable {
		let passage: Passage
		let conversation: String
		let recipient: Recipient
		var id: UUID { passage.id }
	}

	func body(content: Content) -> some View {
		content
			.environment(\.read, Read(conversation: conversation) { opened = Opened(passage: $0, conversation: conversation, recipient: recipient()) })
			.sheet(item: $opened) { ReaderSheet(passage: $0.passage, conversation: $0.conversation, recipient: $0.recipient) }
			.sensoryFeedback(.impact(weight: .medium), trigger: opened?.id) { $1 != nil }
	}
}

/// Notes on a text that were not sent yet, for as long as the app runs. Every page of the text has the same ones.
@Observable private final class Draft {
	/// Nil while the reply it is on is still being written.
	@ObservationIgnored private var row: String?
	@ObservationIgnored private let text: String
	@ObservationIgnored private let isPlain: Bool
	@ObservationIgnored private let conversation: String
	/// One with notes is found again when its text is opened again.
	var notes: [Note] = [] {
		didSet {
			Self.all[conversation, default: []].removeAll { $0 === self }
			if !notes.isEmpty { Self.all[conversation, default: []].append(self) }
		}
	}

	/// They are on their way, whichever page sent them.
	var isSending = false

	private static var all: [String: [Draft]] = [:]

	private init(on passage: Passage, in conversation: String) {
		(row, text, isPlain) = (passage.row, passage.text, passage.isPlain)
		self.conversation = conversation
	}

	static func on(_ passage: Passage, in conversation: String) -> Draft {
		let fitting = (all[conversation] ?? []).filter { $0.isPlain == passage.isPlain && passage.text.hasPrefix($0.text) }
		let found = fitting.first { $0.row == passage.row } ?? fitting.first { $0.row == nil }
		// The reply that was being written is a row now.
		found?.row = passage.row
		return found ?? Draft(on: passage, in: conversation)
	}
}

/// The page: the text above, and a line to comment on what is selected in it.
private struct ReaderSheet: View {
	let passage: Passage
	let conversation: String
	let recipient: Recipient
	private let page: Manuscript
	@State private var selection: NSRange
	@State private var draft: Draft
	/// The comment being written.
	@State private var comment = ""
	/// The note it changes.
	@State private var editing: Note.ID?
	@State private var copies = 0
	@State private var problem: String?
	@FocusState private var isWriting: Bool
	@Environment(\.dismiss) private var dismiss

	init(passage: Passage, conversation: String, recipient: Recipient) {
		self.passage = passage
		self.conversation = conversation
		self.recipient = recipient
		let page = Manuscript(passage)
		self.page = page
		_selection = State(initialValue: page.range(of: passage.block))
		_draft = State(initialValue: Draft.on(passage, in: conversation))
	}

	private var notes: [Note] { draft.notes }

	private var isBlank: Bool { comment.allSatisfy(\.isWhitespace) }
	private var feedback: String {
		let line = page.text.string.firstLine
		let start = line.prefix(48)
		let words = start.count < line.count ? start[..<(start.lastIndex(of: " ") ?? start.endIndex)] + "…" : start
		return notes.feedback(on: "\(passage.source ?? recipient.source) that begins with \"\(words)\"")
	}

	var body: some View {
		VStack(spacing: 0) {
			head
			SelectableText(text: page.text, notes: notes, shows: isWriting ? selection : nil, selection: $selection, comment: { isWriting = true }) { id in
				if let note = notes.first(where: { $0.id == id }) { edit(note) }
			}
			bar
		}
		.background(Color.page)
		.sheetLook()
		.sensoryFeedback(.success, trigger: copies)
		.interactiveDismissDisabled(draft.isSending)
		// A reply can have gone on since the notes were made.
		.onAppear { if !notes.isEmpty { draft.notes = notes.map { $0.anchored(in: page.text.string) } } }
		// What is typed and not added yet counts as well.
		.onDisappear { if !isBlank { add() } }
	}

	private var head: some View {
		HStack(spacing: 10) {
			round("Close", "xmark") { dismiss() }
			Spacer()
			ShareLink(item: notes.isEmpty ? page.text.string : feedback) { icon("square.and.arrow.up") }.buttonStyle(.plain).accessibilityLabel("Share")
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
			if let problem { Text(problem).font(.meta).foregroundStyle(Color.bad).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20) }
			if !notes.isEmpty, let send = recipient.send {
				Button(notes.count == 1 ? "Send the comment" : "Send \(notes.count) comments") { deliver(send) }
					.buttonStyle(ProminentButton())
					.disabled(draft.isSending)
					.padding(.horizontal, 14)
			}
		}
		.padding(.vertical, 10)
		// What is written now would not be in what is on its way.
		.disabled(draft.isSending)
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
		UIPasteboard.general.string = page.part(selection)
		copies += 1
	}

	/// The notes stay until they have arrived.
	private func deliver(_ send: @escaping @MainActor (String) async throws -> Void) {
		if !isBlank { add() }
		(draft.isSending, problem) = (true, nil)
		let sent = notes
		Task {
			do {
				try await send(feedback)
				// The page can be closed and opened again meanwhile, and what was written there is not among them.
				draft.notes.removeAll { note in sent.contains { $0.id == note.id && $0.text == note.text } }
				dismiss()
			} catch { problem = error.localizedDescription }
			draft.isSending = false
		}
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
		func add(_ styled: AttributedString, _ font: UIFont, _ color: Color = .ink, spacing: CGFloat = 4.5, indent: CGFloat = 0, hanging: CGFloat = 0, gap: CGFloat = 12, breaks: NSLineBreakMode = .byWordWrapping) {
			if page.length > 0 { page.append(NSAttributedString(string: "\n")) }
			let start = page.length
			page.append(Self.lettering(styled, font: font, color: color))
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
				case .quote(let text): add(MarkdownView.inline(text), .text(size).with(.traitItalic), .quiet, spacing: 3.5, indent: 14)
				case .code(let language, let code, let isNested): add(code.painted(as: Language(language)), .mono(12.5), spacing: 2.5, indent: isNested ? 28 : 8, breaks: .byCharWrapping)
				case .table(let rows, _): add(rows.map { MarkdownView.inline($0.joined(separator: "  |  ")) }.reduce(into: AttributedString()) { $0 += ($0.characters.isEmpty ? "" : "\n") + $1 }, .text(size - 2))
				case .rule: ranges.append(NSRange(location: page.length, length: 0))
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

	/// The styles of the conversation, for a text view.
	private static func lettering(_ styled: AttributedString, font: UIFont, color: Color) -> NSAttributedString {
		let result = NSMutableAttributedString()
		for run in styled.runs {
			let intent = run.inlinePresentationIntent ?? []
			var face = intent.contains(.code) ? UIFont.mono(14) : font
			if intent.contains(.stronglyEmphasized) { face = face.with(.traitBold) }
			if intent.contains(.emphasized) { face = face.with(.traitItalic) }
			var attributes: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: UIColor(run.swiftUI.foregroundColor ?? color)]
			if let link = run.link { attributes[.link] = link }
			result.append(NSAttributedString(string: String(styled[run.range].characters), attributes: attributes))
		}
		return result
	}
}

@MainActor extension UIFont {
	fileprivate static func text(_ size: CGFloat, _ weight: Weight = .regular) -> UIFont { .systemFont(ofSize: size * Look.shared.size, weight: weight) }
	fileprivate static func mono(_ size: CGFloat) -> UIFont { .monospacedSystemFont(ofSize: size * Look.shared.size, weight: .regular) }
	fileprivate func with(_ trait: UIFontDescriptor.SymbolicTraits) -> UIFont {
		fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(trait)).map { UIFont(descriptor: $0, size: 0) } ?? self
	}
}

/// The text with the selection of the system: SwiftUI's own stays inside one paragraph and does not tell what it holds.
private struct SelectableText: UIViewRepresentable {
	let text: NSAttributedString
	let notes: [Note]
	/// What the comment being written is about: the system hides the selection while the keyboard is with the comment.
	let shows: NSRange?
	@Binding var selection: NSRange
	let comment: () -> Void
	let open: (Note.ID) -> Void

	func makeUIView(context: Context) -> Paper {
		let view = Paper()
		view.attributedText = text
		view.isEditable = false
		view.backgroundColor = .clear
		view.tintColor = UIColor(Color.accent)
		view.linkTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue]
		view.textContainerInset = UIEdgeInsets(top: 10, left: 17, bottom: 24, right: 17)
		view.accessibilityIdentifier = "reader"
		view.start = selection
		view.delegate = context.coordinator
		return view
	}

	func updateUIView(_ view: Paper, context: Context) {
		context.coordinator.parent = self
		if view.start == nil, view.selectedRange != selection { view.selectedRange = selection }
		view.mark(notes, writing: shows)
	}

	func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

	final class Paper: UITextView {
		/// Selected once the page has its place.
		var start: NSRange?
		private var marked: [Note] = []
		private var writing: NSRange?

		override func layoutSubviews() {
			super.layoutSubviews()
			guard let range = start, window != nil, bounds.height > 0 else { return }
			start = nil
			becomeFirstResponder()
			selectedRange = range
			guard let from = position(from: beginningOfDocument, offset: range.location) else { return }
			// A little text above it says where one is.
			let highest = max(0, contentSize.height - bounds.height)
			setContentOffset(CGPoint(x: 0, y: min(highest, max(0, caretRect(for: from).minY - bounds.height / 5))), animated: false)
		}

		func mark(_ notes: [Note], writing: NSRange?) {
			guard notes != marked || writing != self.writing else { return }
			(marked, self.writing) = (notes, writing)
			let all = NSRange(location: 0, length: textStorage.length)
			textStorage.beginEditing()
			textStorage.removeAttribute(.backgroundColor, range: all)
			textStorage.removeAttribute(.textItemTag, range: all)
			for note in notes {
				guard let range = note.range, NSMaxRange(range) <= textStorage.length else { continue }
				textStorage.addAttributes([.backgroundColor: UIColor(Color.attention.opacity(0.28)), .textItemTag: note.id.uuidString], range: range)
			}
			if let writing, writing.length > 0 { textStorage.addAttribute(.backgroundColor, value: UIColor(Color.accent.opacity(0.35)), range: writing) }
			textStorage.endEditing()
		}
	}

	final class Coordinator: NSObject, UITextViewDelegate {
		var parent: SelectableText
		init(parent: SelectableText) { self.parent = parent }

		func textViewDidChangeSelection(_ view: UITextView) {
			if parent.selection != view.selectedRange { parent.selection = view.selectedRange }
		}

		func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
			UIMenu(children: [UIAction(title: "Comment") { [weak self] _ in self?.parent.comment() }] + suggestedActions)
		}

		func textView(_ view: UITextView, primaryActionFor item: UITextItem, defaultAction: UIAction) -> UIAction? {
			guard case .tag(let tag) = item.content, let id = UUID(uuidString: tag) else { return defaultAction }
			return UIAction { [weak self] _ in self?.parent.open(id) }
		}

		func textView(_ view: UITextView, menuConfigurationFor item: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
			if case .tag = item.content { nil } else { UITextItem.MenuConfiguration(menu: defaultMenu) }
		}
	}
}
