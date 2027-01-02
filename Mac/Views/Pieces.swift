import AppKit
import OmpKit
import SwiftUI

/// Where a text of the conversation stands: its row, and its place in the row (the block, and in a table the line and the
/// column). What is selected and what has comments is kept by it, so that it outlives the views that show it.
struct PieceKey: Hashable {
	let row: String
	let path: [Int]

	/// Cells of one line of a table: what is copied over them goes with a tab between.
	func isBeside(_ other: PieceKey) -> Bool { row == other.row && path.count == 3 && other.path.count == 3 && path.dropLast() == other.path.dropLast() }
	/// Lines of one table: what is copied over them goes line by line.
	func isBelow(_ other: PieceKey) -> Bool { row == other.row && path.count == 3 && other.path.count == 3 && path[0] == other.path[0] }
}

/// One text of the conversation as the Mac selects it: a paragraph, a heading, an item, a quote, the lines of a code
/// block, a cell. The conversation's `Selecting` selects over all of them, as one text.
struct TextPiece: NSViewRepresentable {
	let key: PieceKey
	let text: NSAttributedString
	/// Whose text it is, in words to the one who gets the comments.
	var source: String?
	/// Lines break at the edge; code that does not is as wide as its longest line.
	var wraps = true
	/// The lines it shows at most, the last one ending in "…".
	var lineLimit: Int?
	/// A click that selects nothing, opens no link and no comment.
	var clicked: (@MainActor () -> Void)?
	@Environment(\.selecting) private var selecting
	@Environment(\.openURL) private var openURL

	func makeNSView(context: Context) -> PieceView { PieceView() }

	func updateNSView(_ view: PieceView, context: Context) {
		view.clicked = clicked
		view.show(key: key, text: text, source: source, wraps: wraps, lineLimit: lineLimit, in: selecting, opens: openURL)
	}

	func sizeThatFits(_ proposal: ProposedViewSize, nsView view: PieceView, context: Context) -> CGSize? { view.fit(width: proposal.width) }

	static func dismantleNSView(_ view: PieceView, coordinator: ()) { view.leave() }
}

/// Tells how much room a text takes, by one layout for all of them: a layout of its own for each text only to measure it
/// was half of what a table cost. What it told is kept by the text and the width while memory allows.
@MainActor enum Measurer {
	final class Room {
		let size: CGSize
		/// Where its first line stands, from its top.
		let baseline: CGFloat
		fileprivate init(size: CGSize, baseline: CGFloat) { (self.size, self.baseline) = (size, baseline) }
	}

	private nonisolated final class Key: NSObject {
		let text: NSAttributedString
		let width: CGFloat
		let lineLimit: Int

		init(_ text: NSAttributedString, _ width: CGFloat, _ lineLimit: Int) { (self.text, self.width, self.lineLimit) = (text, width, lineLimit) }

		override var hash: Int { text.string.hash ^ width.hashValue ^ lineLimit }
		override func isEqual(_ other: Any?) -> Bool { (other as? Key).map { $0.width == width && $0.lineLimit == lineLimit && $0.text.isEqual(to: text) } ?? false }
	}

	private static let kept: NSCache<Key, Room> = {
		let kept = NSCache<Key, Room>()
		kept.countLimit = 20_000
		return kept
	}()
	private static let content = NSTextContentStorage()
	private static let box = NSTextContainer(size: .zero)
	private static let lines: NSTextLayoutManager = {
		let lines = NSTextLayoutManager()
		box.lineFragmentPadding = 0
		lines.textContainer = box
		content.addTextLayoutManager(lines)
		return lines
	}()

	/// - Parameter width: nil for all it wants.
	static func room(of text: NSAttributedString, width: CGFloat?, lineLimit: Int? = nil) -> Room {
		let key = Key(text, width ?? -1, lineLimit ?? 0)
		if let room = kept.object(forKey: key) { return room }
		let lines = lines
		box.maximumNumberOfLines = lineLimit ?? 0
		box.lineBreakMode = lineLimit == nil ? .byWordWrapping : .byTruncatingTail
		box.size = CGSize(width: width ?? .greatestFiniteMagnitude, height: 0)
		content.attributedString = text
		lines.ensureLayout(for: lines.documentRange)
		let used = lines.usageBoundsForTextContainer
		var baseline: CGFloat = 0
		lines.enumerateTextLayoutFragments(from: lines.documentRange.location, options: [.ensuresLayout]) { fragment in
			guard let line = fragment.textLineFragments.first else { return true }
			baseline = fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y
			return false
		}
		let room = Room(size: CGSize(width: min(width ?? .greatestFiniteMagnitude, ceil(used.width)), height: ceil(max(used.height, 1))), baseline: baseline)
		kept.setObject(room, forKey: key)
		return room
	}
}

/// The view of a piece: TextKit lays it out and draws it, with what is selected and what has comments behind the letters.
final class PieceView: NSView, NSMenuItemValidation, NSServicesMenuRequestor {
	private(set) var key = PieceKey(row: "", path: [])
	private(set) var text = NSAttributedString()
	private(set) var source: String?
	var clicked: (@MainActor () -> Void)?
	/// How its links open: as the view it is in opens them, the conversation's or a file's.
	private(set) var opens: OpenURLAction?
	private var wraps = true
	private var lineLimit: Int?
	private(set) weak var selecting: Selecting?
	private let content = NSTextContentStorage()
	private let lines = NSTextLayoutManager()
	private let container = NSTextContainer(size: .zero)
	/// The width it was laid out for.
	private var laid: CGFloat = -1
	/// Dark or light, as its lines were drawn.
	private var drawnIn: NSAppearance.Name?

	override init(frame: NSRect) {
		super.init(frame: frame)
		container.lineFragmentPadding = 0
		lines.textContainer = container
		content.addTextLayoutManager(lines)
		setAccessibilityRole(.staticText)
	}

	required init?(coder: NSCoder) { nil }

	override var isFlipped: Bool { true }
	override var acceptsFirstResponder: Bool { true }

	func show(key: PieceKey, text: NSAttributedString, source: String?, wraps: Bool, lineLimit: Int?, in selecting: Selecting?, opens: OpenURLAction?) {
		self.opens = opens
		if key != self.key || selecting !== self.selecting {
			self.selecting?.forget(self)
			(self.key, self.selecting) = (key, selecting)
			selecting?.know(self)
		}
		self.source = source
		guard wraps != self.wraps || lineLimit != self.lineLimit || !text.isEqual(to: self.text) else { return }
		(self.text, self.wraps, self.lineLimit, laid) = (text, wraps, lineLimit, -1)
		container.maximumNumberOfLines = lineLimit ?? 0
		container.lineBreakMode = lineLimit == nil ? .byWordWrapping : .byTruncatingTail
		content.attributedString = text
		setAccessibilityValue(text.string)
		needsDisplay = true
		window?.invalidateCursorRects(for: self)
	}

	/// Gone from the conversation: it is selected no more.
	func leave() {
		selecting?.forget(self)
		selecting = nil
	}

	// MARK: Layout

	/// Its size for `width`: as wide as its longest line there, so that a text that does not fill the room hugs it, as
	/// SwiftUI's text does. SwiftUI asks for other widths than the one it then gives, so what is drawn is laid out apart.
	func fit(width: CGFloat?) -> CGSize { Measurer.room(of: text, width: width.flatMap { $0.isFinite && wraps ? $0 : nil }, lineLimit: lineLimit).size }

	/// Laid out for the width it has, before anything is drawn or found in it.
	private func layNow() { lay(wraps ? bounds.width : .greatestFiniteMagnitude) }

	private func lay(_ width: CGFloat) {
		guard width != laid else { return }
		laid = width
		container.size = CGSize(width: width, height: 0)
		lines.ensureLayout(for: lines.documentRange)
	}

	/// Its baselines, for the marks of a list and the cells of a line to stand on.
	override var firstBaselineOffsetFromTop: CGFloat { baseline(ofFirst: true) }
	override var lastBaselineOffsetFromBottom: CGFloat { bounds.height - baseline(ofFirst: false) }

	private func baseline(ofFirst first: Bool) -> CGFloat {
		layNow()
		var found: CGFloat = 0
		let from = first ? lines.documentRange.location : lines.documentRange.endLocation
		lines.enumerateTextLayoutFragments(from: from, options: first ? [.ensuresLayout] : [.ensuresLayout, .reverse]) { fragment in
			guard let line = first ? fragment.textLineFragments.first : fragment.textLineFragments.last else { return true }
			found = fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y
			return false
		}
		return found
	}

	// MARK: Drawing

	/// A line keeps the colors it was first drawn in: in another light it is laid out anew.
	override func viewDidChangeEffectiveAppearance() {
		super.viewDidChangeEffectiveAppearance()
		guard let drawnIn, drawnIn != light else { return }
		content.attributedString = text
		(self.drawnIn, laid) = (nil, -1)
		needsDisplay = true
	}

	private var light: NSAppearance.Name? { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) }

	override func draw(_ dirty: NSRect) {
		guard let context = NSGraphicsContext.current?.cgContext else { return }
		drawnIn = light
		layNow()
		for (range, color) in selecting?.paint(of: key) ?? [] {
			color.setFill()
			for rect in rects(of: range) { NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 0), xRadius: 3, yRadius: 3).fill() }
		}
		lines.enumerateTextLayoutFragments(from: lines.documentRange.location, options: [.ensuresLayout]) { fragment in
			let frame = fragment.layoutFragmentFrame
			if frame.minY > dirty.maxY { return false }
			if frame.maxY >= dirty.minY { fragment.draw(at: frame.origin, in: context) }
			return true
		}
	}

	/// Some of it is where the conversation shows now.
	var isInSight: Bool {
		guard let clip = outermostScrollView?.contentView else { return true }
		return clip.bounds.intersects(convert(bounds, to: clip))
	}

	/// Where the letters of `range` are, line by line.
	func rects(of range: NSRange) -> [CGRect] {
		layNow()
		guard range.length > 0, let start = content.location(content.documentRange.location, offsetBy: range.location), let end = content.location(start, offsetBy: range.length),
			let part = NSTextRange(location: start, end: end)
		else { return [] }
		var rects: [CGRect] = []
		lines.enumerateTextSegments(in: part, type: .selection, options: [.rangeNotRequired]) { _, rect, _, _ in
			rects.append(rect)
			return true
		}
		return rects
	}

	/// The letter at `point`, on its line where it is beside it, or the start or the end where it is above or below all.
	func index(at point: CGPoint) -> Int {
		if point.y < 0 { return 0 }
		if point.y > bounds.height { return text.length }
		layNow()
		let point = CGPoint(x: min(max(point.x, 0), max(bounds.width - 0.5, 0)), y: point.y)
		let found = lines.textSelectionNavigation.textSelections(interactingAt: point, inContainerAt: lines.documentRange.location, anchors: [], modifiers: [], selecting: false, bounds: bounds)
		guard let location = found.first?.textRanges.first?.location else { return 0 }
		return content.offset(from: content.documentRange.location, to: location)
	}

	/// The word at `index`, or its line.
	func unit(at index: Int, lines byLine: Bool) -> NSRange {
		guard text.length > 0 else { return NSRange(location: 0, length: 0) }
		let at = min(index, text.length - 1)
		if !byLine { return text.doubleClick(at: at) }
		let line = (text.string as NSString).paragraphRange(for: NSRange(location: at, length: 0))
		let ends = line.length > 0 && (text.string as NSString).character(at: NSMaxRange(line) - 1) == 10
		return NSRange(location: line.location, length: line.length - (ends ? 1 : 0))
	}

	/// The link whose letters are at `point`. The letter nearest it is the next one from the middle of each on, also past the
	/// last of a link.
	func link(at point: CGPoint) -> URL? {
		var found: URL?
		text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { link, range, stop in
			guard let url = link as? URL, rects(of: range).contains(where: { $0.insetBy(dx: -1, dy: 0).contains(point) }) else { return }
			(found, stop.pointee) = (url, true)
		}
		return found
	}

	// MARK: The hand

	override func resetCursorRects() {
		addCursorRect(bounds, cursor: .iBeam)
		text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { link, range, _ in
			guard link != nil else { return }
			for rect in rects(of: range) { addCursorRect(rect, cursor: .pointingHand) }
		}
	}

	override func mouseDown(with event: NSEvent) {
		guard let selecting else { return super.mouseDown(with: event) }
		selecting.track(event, from: self)
	}

	override func menu(for event: NSEvent) -> NSMenu? {
		guard let selecting else { return nil }
		return selecting.menu(for: event, in: self)
	}

	/// A key that is not a comment moves the conversation, as the system binds it: Page Up and Down, Home and End,
	/// ⌘↑ and ⌘↓, the arrows, Space and Shift-Space.
	override func keyDown(with event: NSEvent) {
		if selecting?.type(event) != true { interpretKeyEvents([event]) }
	}

	override func insertText(_ text: Any) {
		guard (text as? String) == " " else { return super.insertText(text) }
		forward(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? #selector(NSResponder.scrollPageUp(_:)) : #selector(NSResponder.scrollPageDown(_:)), nil)
	}

	override func moveUp(_ sender: Any?) { forward(#selector(NSResponder.scrollLineUp(_:)), sender) }
	override func moveDown(_ sender: Any?) { forward(#selector(NSResponder.scrollLineDown(_:)), sender) }
	override func moveToBeginningOfDocument(_ sender: Any?) { forward(#selector(NSResponder.scrollToBeginningOfDocument(_:)), sender) }
	override func moveToEndOfDocument(_ sender: Any?) { forward(#selector(NSResponder.scrollToEndOfDocument(_:)), sender) }
	override func scrollPageUp(_ sender: Any?) { forward(#selector(NSResponder.scrollPageUp(_:)), sender) }
	override func scrollPageDown(_ sender: Any?) { forward(#selector(NSResponder.scrollPageDown(_:)), sender) }
	override func pageUp(_ sender: Any?) { forward(#selector(NSResponder.scrollPageUp(_:)), sender) }
	override func pageDown(_ sender: Any?) { forward(#selector(NSResponder.scrollPageDown(_:)), sender) }
	override func scrollToBeginningOfDocument(_ sender: Any?) { forward(#selector(NSResponder.scrollToBeginningOfDocument(_:)), sender) }
	override func scrollToEndOfDocument(_ sender: Any?) { forward(#selector(NSResponder.scrollToEndOfDocument(_:)), sender) }

	/// The keys move what the piece is in, not the piece: the conversation's list where it is one, else whoever on the
	/// responder chain answers. A plain scroll view answers none of these.
	private func forward(_ action: Selector, _ sender: Any?) { _ = outermostScrollView?.tryToPerform(action, with: sender) }

	@objc func copy(_ sender: Any?) { selecting?.copy() }

	override func selectAll(_ sender: Any?) { selecting?.selectAll(of: key.row) }

	func validateMenuItem(_ item: NSMenuItem) -> Bool {
		switch item.action {
		case #selector(copy(_:)): selecting?.hasSelection == true
		default: true
		}
	}

	override func validRequestor(forSendType send: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
		if send == .string, returnType == nil, selecting?.hasSelection == true { return self }
		return super.validRequestor(forSendType: send, returnType: returnType)
	}

	func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
		guard let selected = selecting?.selected, !selected.isEmpty else { return false }
		pasteboard.clearContents()
		return pasteboard.setString(selected, forType: .string)
	}
}
