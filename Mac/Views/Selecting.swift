import AppKit
import OmpKit
import SwiftUI

extension EnvironmentValues {
	/// What is selected in the conversation the view is in.
	@Entry var selecting: Selecting?
}

/// What is selected in a conversation: one selection over all of its texts, as the Mac selects in a document. A click and
/// a drag select, two clicks a word, three a line, Shift extends, ⌘A takes the message. The moment a selection stands, a
/// bubble at its end offers to comment on it or copy it, and what is typed then is the comment.
@MainActor @Observable final class Selecting {
	struct Spot: Equatable {
		var piece: PieceKey
		var index: Int
	}

	/// At the end of what is selected: offered, or with the comment being written.
	struct Bubble: Equatable {
		/// Below the last line of it, in the window from its top left, as SwiftUI's global space has it.
		var place: CGPoint
		var writing: String?
		/// The comment it changes.
		var remark: Remarks.Remark.ID?
		/// What a new comment is on, taken when it begins: the rows of it may be gone by the time it is kept.
		var held: Held?
	}

	struct Held: Equatable {
		var quote: String
		var marks: [PieceKey: NSRange]
		var source: String
	}

	/// With none, nothing of the views it stood at is kept.
	private(set) var bubble: Bubble? {
		didSet { if bubble == nil { stopFollowing() } }
	}
	let remarks: Remarks
	/// The session a selection is pinned for (`/keep`), where its texts are read.
	@ObservationIgnored weak var pinsTo: Session?
	/// What is selected can go to the agents as a pin: the session has `/keep`.
	var canPin: Bool { pinsTo?.canPin == true }
	/// Whose texts these are, when a piece does not say.
	@ObservationIgnored let source: String

	@ObservationIgnored private var known: [ObjectIdentifier: Weak] = [:]
	/// The texts seen since the selection began: what is selected in a row stays selected when the row scrolls away, and
	/// its view goes to another.
	@ObservationIgnored private var texts: [PieceKey: Passage] = [:]
	/// How far down the conversation was read when `order` was made.
	@ObservationIgnored private var top: CGFloat = 0
	@ObservationIgnored private var anchor: Spot?
	@ObservationIgnored private var focus: Spot?
	/// The word or line the selection began in, which it keeps whole.
	@ObservationIgnored private var anchorUnit = NSRange()
	@ObservationIgnored private var unit = Unit.letter
	/// The pieces in the order of the conversation, as at the last change.
	@ObservationIgnored private var order: [PieceKey] = []
	@ObservationIgnored private var selection: [PieceKey: NSRange] = [:]
	/// Where the whole of a text is commented on, without a selection.
	@ObservationIgnored private var whole: [PieceKey: NSRange] = [:]
	/// What the bubble stands at, to find it again when the conversation scrolls.
	@ObservationIgnored private var anchored: [PieceKey: NSRange] = [:]
	@ObservationIgnored private var moving: (NSView, [NSObjectProtocol])?

	private enum Unit { case letter, word, line }

	private struct Passage {
		var text: NSAttributedString
		var source: String?
	}

	private final class Weak {
		weak var piece: PieceView?
		init(_ piece: PieceView) { self.piece = piece }
	}

	/// The pointer is over the bubble: a click there is for it.
	@ObservationIgnored var isOverBubble = false
	@ObservationIgnored private var monitor: Any?

	private init(remarks: Remarks, source: String) {
		(self.remarks, self.source) = (remarks, source)
		// A click beside the texts lets go of what is selected, as in any document; a comment being written is kept. The
		// click goes on to what lies there.
		monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
			MainActor.assumeIsolated { self?.pressed(event) }
			return event
		}
	}

	private func pressed(_ event: NSEvent) {
		guard hasSelection || !whole.isEmpty || bubble != nil, !isOverBubble, let hit = event.window?.contentView?.superview?.hitTest(event.locationInWindow), !(hit is PieceView) else { return }
		keepWriting()
		letGo()
	}

	/// A selection begins at the letter nearest a point of the window.
	func begin(at point: CGPoint, in scroller: NSScrollView) {
		texts = [:]
		let pieces = ordered(in: scroller)
		guard let start = spot(at: point, in: pieces) else { return }
		(anchor, anchorUnit, unit) = (start, NSRange(location: start.index, length: 0), .letter)
		scroller.window?.makeFirstResponder(pieces.first { $0.key == start.piece })
	}

	/// It goes on to the letter nearest `point`, among the rows that show now.
	func drag(to point: CGPoint, in scroller: NSScrollView?) {
		let pieces = ordered(in: scroller)
		focus = spot(at: point, in: pieces)
		select(in: pieces)
	}

	private static var conversations: [String: Selecting] = [:]

	/// That of a conversation, on whichever computer it is; `source` names its texts to the one who gets the comments.
	static func of(_ conversation: String, source: String) -> Selecting {
		if let found = conversations[conversation] { return found }
		let made = Selecting(remarks: Remarks.of(conversation), source: source)
		conversations[conversation] = made
		return made
	}

	func know(_ piece: PieceView) { known[ObjectIdentifier(piece)] = Weak(piece) }

	/// A text left the conversation. Once none of it shows anywhere, what was selected goes: this lives as long as the
	/// app, and keeps no view, text or window of a conversation closed.
	func forget(_ piece: PieceView) {
		known[ObjectIdentifier(piece)] = nil
		known = known.filter { $0.value.piece != nil }
		if known.isEmpty { (anchor, focus, bubble, isOverBubble, whole, texts, selection, order, anchored) = (nil, nil, nil, false, [:], [:], [:], [], [:]) }
	}

	var hasSelection: Bool { selection.values.contains { $0.length > 0 } }

	/// What is selected, as it is copied: a tab between the cells of a line, a line between the lines of a table, an empty
	/// line between texts.
	var selected: String { text(of: selection) }

	/// What to paint behind the letters of a piece: its comments, and what is selected or being commented on.
	func paint(of key: PieceKey) -> [(NSRange, NSColor)] {
		var paint = remarks.all.compactMap { remark in remark.marks[key].map { ($0, NSColor(Color.attention.opacity(remark.id == bubble?.remark ? 0.45 : 0.28))) } }
		if let range = selection[key] ?? whole[key] { paint.append((range, NSColor(Color.accent.opacity(0.3)))) }
		return paint
	}

	// MARK: The hand

	func track(_ event: NSEvent, from piece: PieceView) {
		guard let window = piece.window else { return }
		keepWriting()
		window.makeFirstResponder(piece)
		let scroller = piece.outermostScrollView
		let extends = event.modifierFlags.contains(.shift) && anchor != nil
		if !extends { texts = [:] }
		let pieces = ordered(in: scroller)
		let start = Spot(piece: piece.key, index: piece.index(at: piece.convert(event.locationInWindow, from: nil)))
		unit = event.clickCount >= 3 ? .line : event.clickCount == 2 ? .word : .letter
		if !extends {
			anchor = start
			anchorUnit = self.unit(of: start, in: piece)
		}
		focus = start
		whole = [:]
		select(in: pieces)
		let moved = followHand(from: event, in: scroller, of: window)
		guard moved || unit != .letter || extends else { return click(at: start, in: piece, link: piece.link(at: piece.convert(event.locationInWindow, from: nil))) }
		offer()
	}

	/// A press beside the texts of a conversation: dragged from there, it selects as one that begins on a letter does.
	func track(_ event: NSEvent, beside scroller: NSScrollView) {
		guard let window = scroller.window, followHand(from: event, in: scroller, of: window, starts: { self.begin(at: event.locationInWindow, in: scroller) }) else { return }
		if hasSelection { offer() } else { letGo() }
	}

	/// A press on a trackpad moves the pointer by a point or two: nearer than this it is still a click.
	private static let slack: CGFloat = 4

	/// Selects to where the hand is until it lets go; true once it moved. Held beyond the edge, the conversation scrolls
	/// on. That is the reader's own scrolling, and the list is told so: one that follows the end would else go back there.
	private func followHand(from event: NSEvent, in scroller: NSScrollView?, of window: NSWindow, starts: () -> Void = {}) -> Bool {
		func tell(_ name: Notification.Name) { if let scroller { NotificationCenter.default.post(name: name, object: scroller) } }
		var (last, moved) = (event, false)
		NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.05)
		defer { NSEvent.stopPeriodicEvents() }
		while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]), next.type != .leftMouseUp {
			if next.type == .leftMouseDragged {
				if !moved {
					guard hypot(next.locationInWindow.x - event.locationInWindow.x, next.locationInWindow.y - event.locationInWindow.y) >= Self.slack else { continue }
					starts()
					tell(NSScrollView.willStartLiveScrollNotification)
				}
				(moved, last) = (true, next)
			}
			guard moved else { continue }
			if scroller?.contentView.autoscroll(with: last) == true { tell(NSScrollView.didLiveScrollNotification) }
			drag(to: last.locationInWindow, in: scroller)
		}
		if moved { tell(NSScrollView.didEndLiveScrollNotification) }
		return moved
	}

	/// A click without a drag: a comment opens, a link opens, and anything else lets go of what was selected.
	private func click(at spot: Spot, in piece: PieceView, link: URL?) {
		if let remark = remarks.all.first(where: { $0.marks[spot.piece].map { NSLocationInRange(spot.index, $0) } == true }) { return open(remark) }
		letGo()
		if let link {
			// As the conversation's view opens links: a file of the computer beside it, the web in the browser.
			piece.opens?(link)
		} else {
			piece.clicked?()
		}
	}

	/// The letter at a point of the window: in the text there or nearest beside it, on the line at that height; between
	/// texts, where the one above ends.
	private func spot(at point: CGPoint, in pieces: [PieceView]) -> Spot? {
		let frames = pieces.map { ($0, $0.convert($0.bounds, to: nil)) }
		func away(_ frame: NSRect) -> CGFloat { max(frame.minX - point.x, point.x - frame.maxX, 0) }
		let level = frames.filter { $0.1.minY <= point.y && point.y <= $0.1.maxY }
		if let (piece, _) = level.min(by: { away($0.1) < away($1.1) }) {
			return Spot(piece: piece.key, index: piece.index(at: piece.convert(point, from: nil)))
		}
		if let (piece, _) = frames.last(where: { $0.1.minY > point.y }) { return Spot(piece: piece.key, index: piece.text.length) }
		return frames.first.map { Spot(piece: $0.0.key, index: 0) }
	}

	private func unit(of spot: Spot, in piece: PieceView?) -> NSRange {
		guard unit != .letter, let piece else { return NSRange(location: spot.index, length: 0) }
		return piece.unit(at: spot.index, lines: unit == .line)
	}

	/// The views of texts that show: a list keeps the cells it will use again in its window, hidden.
	private func mounted() -> [PieceView] { known.values.compactMap(\.piece).filter { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor } }

	/// The pieces that show, in `scroller` alone where one conversation shows in two, from top to bottom and left to right
	/// on a line. What they hold is kept, and `order` is theirs, with what scrolled away above and below them.
	@discardableResult private func ordered(in scroller: NSScrollView? = nil) -> [PieceView] {
		// Rows in sight, each whole. A list keeps the row with the keyboard, the one a drag began in, wherever it scrolled to:
		// taken for one that shows, it would stand next to those in sight, and all between them be lost.
		let there = mounted().filter { scroller == nil || $0.outermostScrollView === scroller }
		let rows = Set(there.filter(\.isInSight).map(\.key.row))
		let pieces = there.filter { rows.contains($0.key.row) }
		let frames = Dictionary(uniqueKeysWithValues: pieces.map { (ObjectIdentifier($0), $0.convert($0.bounds, to: nil)) })
		let sorted = pieces.sorted { a, b in
			let (one, two) = (frames[ObjectIdentifier(a)] ?? .zero, frames[ObjectIdentifier(b)] ?? .zero)
			return abs(one.maxY - two.maxY) > 0.5 ? one.maxY > two.maxY : one.minX < two.minX
		}
		for piece in sorted { texts[piece.key] = Passage(text: piece.text, source: piece.source) }
		let keys = sorted.map(\.key)
		let shown = Set(keys)
		let kept = order.filter { texts[$0] != nil }
		let now = (scroller ?? sorted.first?.outermostScrollView)?.contentView.bounds.minY ?? 0
		if let first = kept.firstIndex(where: shown.contains), let last = kept.lastIndex(where: shown.contains) {
			order = Array(kept[..<first]) + keys + Array(kept[(last + 1)...])
		} else {
			order = now < top ? keys + kept : kept + keys
		}
		top = now
		return sorted
	}

	/// The piece of `key` that shows: one measured for a list's rows outside it has the same key.
	private func piece(_ key: PieceKey) -> PieceView? { mounted().first { $0.key == key } }

	/// From the anchor to the focus, each piece between them whole.
	private func select(in pieces: [PieceView]) {
		var next: [PieceKey: NSRange] = [:]
		if let anchor, let focus, let from = order.firstIndex(of: anchor.piece), let to = order.firstIndex(of: focus.piece) {
			let focusUnit = unit(of: focus, in: pieces.first { $0.key == focus.piece })
			let backwards = to < from || to == from && focusUnit.location < anchorUnit.location
			let (first, last) = backwards ? (to, from) : (from, to)
			let start = backwards ? focusUnit.location : anchorUnit.location
			let end = backwards ? NSMaxRange(anchorUnit) : NSMaxRange(focusUnit)
			for index in first...last {
				let key = order[index]
				let length = texts[key]?.text.length ?? 0
				let lower = index == first ? start : 0
				let upper = index == last ? end : length
				if upper > lower { next[key] = NSRange(location: lower, length: upper - lower) }
			}
		}
		let changed = Set(selection.keys).union(next.keys)
		selection = next
		for piece in pieces where changed.contains(piece.key) { piece.needsDisplay = true }
	}

	private func repaint() { for piece in known.values.compactMap(\.piece) { piece.needsDisplay = true } }

	// MARK: Keys

	/// What is typed while a selection stands is a comment on it; Esc lets go of it.
	func type(_ event: NSEvent) -> Bool {
		guard hasSelection || !whole.isEmpty || bubble != nil else { return false }
		if event.keyCode == 53 {
			letGo()
			return true
		}
		if event.modifierFlags.intersection([.command, .control]).isEmpty, event.specialKey == nil, let letters = event.characters, !letters.isEmpty,
			letters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
		{
			write(letters)
			return true
		}
		if event.keyCode == 36 {
			write("")
			return true
		}
		return false
	}

	func selectAll(of row: String) {
		let pieces = ordered()
		let mine = pieces.filter { $0.key.row == row }
		guard let first = mine.first, let last = mine.last else { return }
		(anchor, focus, unit) = (Spot(piece: first.key, index: 0), Spot(piece: last.key, index: last.text.length), .letter)
		anchorUnit = NSRange(location: 0, length: 0)
		whole = [:]
		select(in: pieces)
		offer()
	}

	/// What a drag from one letter to another selects, with its bubble.
	func select(from start: (piece: PieceView, index: Int), to end: (piece: PieceView, index: Int)) {
		let pieces = ordered()
		(anchor, focus, unit, whole) = (Spot(piece: start.piece.key, index: start.index), Spot(piece: end.piece.key, index: end.index), .letter, [:])
		anchorUnit = NSRange(location: start.index, length: 0)
		select(in: pieces)
		offer()
	}

	func copy() { Platform.copy(selected) }

	/// Nothing is selected any more, and nothing is being written.
	func letGo() {
		(anchor, focus, bubble, isOverBubble) = (nil, nil, nil, false)
		(whole, texts) = ([:], [:])
		select(in: ordered())
		repaint()
	}

	// MARK: The bubble

	/// The bubble at the end of what is selected.
	private func offer() {
		anchored = selection.isEmpty ? whole : selection
		guard let place = end(of: anchored) else { return bubble = nil }
		bubble = Bubble(place: place)
	}

	/// Below the last line of `ranges`, in the window from its top left. The bubble moves with it while the conversation
	/// scrolls, grows or takes another width.
	private func end(of ranges: [PieceKey: NSRange]) -> CGPoint? {
		guard let key = order.last(where: { (ranges[$0]?.length ?? 0) > 0 && piece($0) != nil }), let range = ranges[key], let piece = piece(key),
			let line = piece.rects(of: range).last, let root = sequence(first: piece as NSView, next: \.superview).first(where: { $0 is ConversationHost })
		else { return nil }
		follow(piece.outermostScrollView?.contentView)
		let rect = root.convert(line, from: piece)
		return CGPoint(x: rect.maxX, y: root.isFlipped ? rect.maxY : root.bounds.height - rect.minY)
	}

	/// The bubble goes where its text went.
	private func follow(_ clip: NSView?) {
		guard let clip, moving?.0 !== clip else { return }
		stopFollowing()
		clip.postsBoundsChangedNotifications = true
		var watched = [NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated { self?.moveBubble() }
		}]
		for view in [clip, (clip as? NSClipView)?.documentView].compactMap(\.self) {
			view.postsFrameChangedNotifications = true
			watched.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self] _ in
				// The rows take their places after the paper took its size.
				Task { @MainActor in self?.moveBubble() }
			})
		}
		moving = (clip, watched)
	}

	private func stopFollowing() {
		for watching in moving?.1 ?? [] { NotificationCenter.default.removeObserver(watching) }
		moving = nil
	}

	private func moveBubble() {
		guard bubble != nil, let place = end(of: anchored), place != bubble?.place else { return }
		bubble?.place = place
	}

	/// The comment begins with what was typed.
	func write(_ letters: String = "") {
		if bubble == nil { offer() }
		if bubble?.writing == nil, bubble?.remark == nil { bubble?.held = hold() }
		let before = bubble?.writing ?? ""
		bubble?.writing = before + letters
	}

	/// The whole of these pieces, as one text: a message, a code block, a table.
	func comment(onWhole keys: [PieceKey]) {
		keepWriting()
		(anchor, focus) = (nil, nil)
		let pieces = ordered()
		selection = [:]
		whole = Dictionary(uniqueKeysWithValues: keys.compactMap { key in pieces.first { $0.key == key }.map { (key, NSRange(location: 0, length: $0.text.length)) } })
		repaint()
		offer()
		bubble?.held = hold()
		bubble?.writing = ""
	}

	func change(_ text: String) { bubble?.writing = text }

	/// Return: the comment is kept, and marks what it is on.
	func keep() {
		guard let bubble, let writing = bubble.writing else { return }
		let comment = writing.trimmingCharacters(in: .whitespacesAndNewlines)
		if let id = bubble.remark {
			comment.isEmpty ? remarks.remove(id) : remarks.change(id, to: comment)
		} else if !comment.isEmpty {
			let held = bubble.held ?? hold()
			remarks.add(Remarks.Remark(quote: held.quote, comment: comment, marks: held.marks, source: held.source))
		}
		letGo()
	}

	/// What is selected now, by value: what a comment that begins now is on.
	private func hold() -> Held {
		let marks = selection.isEmpty ? whole : selection
		let source = order.first { marks[$0] != nil }.flatMap { texts[$0]?.source } ?? self.source
		return Held(quote: text(of: marks), marks: marks, source: source)
	}

	/// What is selected goes to the agents as a pin (`/keep`), word for word, at once, and the selection goes.
	func pin() {
		let text = selected
		guard canPin, !text.allSatisfy(\.isWhitespace) else { return }
		pinsTo?.pin(text)
		letGo()
	}

	/// A click elsewhere while a comment is written keeps it, as Return does.
	private func keepWriting() { if bubble?.writing?.isEmpty == false { keep() } }

	/// A comment opens again where it is.
	func open(_ remark: Remarks.Remark) {
		(anchor, focus, selection, whole) = (nil, nil, [:], [:])
		ordered()
		anchored = remark.marks
		guard let place = end(of: remark.marks) else { return }
		bubble = Bubble(place: place, writing: remark.comment, remark: remark.id)
		repaint()
	}

	private func text(of ranges: [PieceKey: NSRange]) -> String {
		var result = ""
		var previous: PieceKey?
		for key in order {
			guard let range = ranges[key], range.length > 0, let text = texts[key]?.text, NSMaxRange(range) <= text.length else { continue }
			if let previous { result += key.isBeside(previous) ? "\t" : key.isBelow(previous) ? "\n" : "\n\n" }
			result += (text.string as NSString).substring(with: range)
			previous = key
		}
		return result
	}

	// MARK: The menu

	/// The menu of the system for what is selected.
	func menu(for event: NSEvent, in piece: PieceView) -> NSMenu? {
		if !hasSelection {
			let point = piece.convert(event.locationInWindow, from: nil)
			let spot = Spot(piece: piece.key, index: piece.index(at: point))
			(anchor, focus, unit) = (spot, spot, .word)
			anchorUnit = piece.unit(at: spot.index, lines: false)
			select(in: ordered())
		}
		guard hasSelection else { return nil }
		let menu = NSMenu()
		menu.addItem(withTitle: "Comment", action: #selector(Actions.comment), keyEquivalent: "").target = actions
		if canPin { menu.addItem(withTitle: "Pin for the Agents", action: #selector(Actions.pin), keyEquivalent: "").target = actions }
		menu.addItem(withTitle: "Copy", action: #selector(PieceView.copy(_:)), keyEquivalent: "")
		menu.addItem(.separator())
		let words = selected.count > 24 ? selected.prefix(21) + "…" : Substring(selected)
		menu.addItem(withTitle: "Look Up “\(words)”", action: #selector(Actions.lookUp), keyEquivalent: "").target = actions
		menu.addItem(NSSharingServicePicker(items: [selected]).standardShareMenuItem)
		return menu
	}

	@ObservationIgnored private lazy var actions = Actions(self)

	private final class Actions: NSObject {
		unowned let selecting: Selecting

		init(_ selecting: Selecting) { self.selecting = selecting }

		@MainActor @objc func comment() { selecting.write() }
		@MainActor @objc func pin() { selecting.pin() }

		/// The dictionary's panel, at the first selected words.
		@MainActor @objc func lookUp() {
			guard let key = selecting.order.first(where: { (selecting.selection[$0]?.length ?? 0) > 0 }), let range = selecting.selection[key], let piece = selecting.piece(key) else { return }
			let first = piece.rects(of: range).first ?? .zero
			piece.showDefinition(for: piece.text.attributedSubstring(from: range), at: CGPoint(x: first.minX, y: first.maxY - 4))
		}
	}
}

/// Comments on what was read in one conversation, for as long as the app runs: marked where they are, listed in the
/// message field's box, and sent with the next message.
@MainActor @Observable final class Remarks {
	struct Remark: Identifiable, Equatable {
		let id = UUID()
		var quote: String
		var comment: String
		var marks: [PieceKey: NSRange]
		var source: String
	}

	private(set) var all: [Remark] = []

	private static var conversations: [String: Remarks] = [:]

	/// Those of a conversation, on whichever computer it is.
	static func of(_ conversation: String) -> Remarks {
		if let found = conversations[conversation] { return found }
		let made = Remarks()
		conversations[conversation] = made
		return made
	}

	func add(_ remark: Remark) { all.append(remark) }
	func change(_ id: Remark.ID, to comment: String) { if let index = all.firstIndex(where: { $0.id == id }) { all[index].comment = comment } }
	func remove(_ id: Remark.ID) { all.removeAll { $0.id == id } }

	/// They go out with `text`, as one message, and are gone from here; nil where they stay, as beside a command.
	func message(with text: String) -> String? {
		guard let message = all.map({ Note(quote: $0.quote, text: $0.comment, source: $0.source) }).message(with: text) else { return nil }
		all = []
		return message
	}
}

/// The bubble at what is selected: Comment and Copy, or the comment being written.
struct SelectionBubble: View {
	@Environment(\.selecting) private var selecting
	@State private var caret: TextSelection?
	@State private var width: CGFloat = 0
	@FocusState private var isWriting: Bool

	var body: some View {
		GeometryReader { space in
			Color.clear.overlay(alignment: .topLeading) {
				if let selecting, let bubble = selecting.bubble {
					let origin = space.frame(in: .named(ConversationHost.space)).origin
					let place = CGPoint(x: bubble.place.x - origin.x, y: bubble.place.y - origin.y)
					// Out of sight once its text is scrolled away; back with it.
					if (0...space.size.height).contains(place.y) {
						// Its end at the end of the selection, inside the conversation.
						shown(bubble, in: selecting).offset(x: min(max(8, place.x - width), space.size.width - width - 8), y: place.y + 6)
					}
				}
			}
		}
	}

	private func shown(_ bubble: Selecting.Bubble, in selecting: Selecting) -> some View {
		Group {
			if let writing = bubble.writing {
				HStack(spacing: 8) {
					Image(systemName: "text.bubble").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.attention)
					TextField("Comment", text: Binding(get: { writing }, set: { selecting.change($0) }), selection: $caret)
						.textFieldStyle(.plain)
						.font(.system(size: 13))
						.frame(width: 260)
						.focused($isWriting)
						.onSubmit(selecting.keep)
						.onExitCommand(perform: selecting.letGo)
					Button(bubble.remark == nil ? "Keep" : "Save", action: selecting.keep).buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accent)
				}
				.padding(.horizontal, 12)
				.frame(height: 34)
				.onAppear {
					caret = TextSelection(insertionPoint: writing.endIndex)
					isWriting = true
				}
			} else {
				HStack(spacing: 0) {
					Button { selecting.write() } label: { Label("Comment", systemImage: "text.bubble").padding(.horizontal, 11).frame(height: 28) }
					Rectangle().fill(Color.hair).frame(width: 0.7, height: 16)
					if selecting.canPin {
						Button(action: selecting.pin) { Label("Pin", systemImage: "pin").padding(.horizontal, 11).frame(height: 28) }
							.help("Pin for the agents: it stays word for word before the agent and all its subagents")
						Rectangle().fill(Color.hair).frame(width: 0.7, height: 16)
					}
					Button(action: selecting.copy) { Label("Copy", systemImage: "square.on.square").padding(.horizontal, 11).frame(height: 28) }
				}
				.buttonStyle(.plain)
				.labelStyle(TightLabel())
				.font(.system(size: 12, weight: .semibold))
				.foregroundStyle(Color.ink)
			}
		}
		.background(Color.card, in: .rect(cornerRadius: 10, style: .continuous))
		.overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.hair, lineWidth: 0.7) }
		.shadow(color: .black.opacity(0.18), radius: 10, y: 3)
		.fixedSize()
		.onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
		.onHover { selecting.isOverBubble = $0 }
		.transition(Passing())
	}

	/// Comes and goes softly. As it goes, a press where it stood is for the text already.
	private struct Passing: Transition {
		func body(content: Content, phase: TransitionPhase) -> some View {
			content
				.opacity(phase.isIdentity ? 1 : 0)
				.scaleEffect(phase.isIdentity ? 1 : 0.96, anchor: .topTrailing)
				.allowsHitTesting(phase.isIdentity)
		}
	}
}

/// The comments that go with the next message, in the box it is written in: each can be opened, changed or removed.
struct RemarksBar: View {
	let remarks: Remarks
	@Environment(\.selecting) private var selecting

	var body: some View {
		ScrollView(.horizontal) {
			HStack(spacing: 6) {
				ForEach(remarks.all) { remark in
					HStack(spacing: 6) {
						Image(systemName: "text.quote").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.attention)
						Text(remark.comment).font(.system(size: 12)).foregroundStyle(Color.ink).lineLimit(1).frame(maxWidth: 220, alignment: .leading).fixedSize()
						Button("Remove comment", systemImage: "xmark") { remarks.remove(remark.id) }
							.labelStyle(.iconOnly).font(.system(size: 9, weight: .bold)).foregroundStyle(Color.faint).buttonStyle(.plain)
					}
					.padding(.horizontal, 10)
					.frame(height: 26)
					.background(Color.attention.opacity(0.14), in: .capsule)
					.contentShape(.capsule)
					.onTapGesture { selecting?.open(remark) }
					.help(remark.quote)
				}
			}
		}
		.scrollIndicators(.never)
	}
}

extension NSView {
	/// The scroll view the conversation scrolls in, around those of code and tables.
	var outermostScrollView: NSScrollView? {
		var found: NSScrollView?
		var view = superview
		while let next = view {
			if let scroll = next as? NSScrollView { found = scroll }
			view = next.superview
		}
		return found
	}
}

extension View {
	/// The pointer resting at its left edge offers a comment on all of it: a message, a code block, a table. `paths` are
	/// where its texts stand in the row; `behind` lets the edges of what is in it come first.
	func commentsOnWhole(_ paths: [[Int]], behind: Bool = false) -> some View { modifier(WholeComment(paths: paths, behind: behind)) }
}

private struct WholeComment: ViewModifier {
	let paths: [[Int]]
	let behind: Bool
	@Environment(\.selecting) private var selecting
	@Environment(\.row) private var row
	@State private var isNear = false
	@State private var resting: Task<Void, Never>?

	func body(content: Content) -> some View {
		if behind { content.background(alignment: .topLeading) { edge } } else { content.overlay(alignment: .topLeading) { edge } }
	}

	/// A strip beside the text, in the margin of the conversation.
	private var edge: some View {
		Color.clear
			.frame(width: 22)
			.frame(maxHeight: .infinity)
			.contentShape(.rect)
			.overlay(alignment: .top) {
				if isNear, let selecting {
					Button("Comment on all of it", systemImage: "text.bubble") { selecting.comment(onWhole: paths.map { PieceKey(row: row ?? "", path: $0) }) }
						.labelStyle(.iconOnly)
						.font(.system(size: 10.5, weight: .bold))
						.foregroundStyle(Color.attention)
						.frame(width: 20, height: 20)
						.background(Color.card, in: .circle)
						.overlay { Circle().strokeBorder(Color.hair, lineWidth: 0.7) }
						.buttonStyle(.plain)
						.help("Comment on all of it")
						.transition(.opacity)
				}
			}
			.onHover { inside in
				resting?.cancel()
				guard inside else { return isNear = false }
				resting = Task {
					try? await Task.sleep(for: .milliseconds(350))
					if !Task.isCancelled { withAnimation(.easeOut(duration: 0.12)) { isNear = true } }
				}
			}
			.offset(x: -26)
	}
}
