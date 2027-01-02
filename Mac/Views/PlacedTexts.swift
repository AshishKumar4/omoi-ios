import AppKit
import SwiftUI

/// Where the texts of a reply, a table or a block of code stand, with the marks and lines between them: worked out from
/// the words alone, before there is a view.
final class Placement {
	struct Cell {
		let key: PieceKey
		let text: NSAttributedString
		/// What it is, to the one who gets a comment on it.
		var source: String? = "the table"
		var frame: CGRect
	}

	/// What is drawn beside the texts and is none: the dot or number of an item, the bar of a quote, a rule.
	enum Mark {
		case dot(CGRect, Color)
		case bar(CGRect, Color)
		case label(NSAttributedString, CGPoint)
	}

	let cells: [Cell]
	let marks: [Mark]
	/// The tops of its hairlines.
	let lines: [CGFloat]
	/// How high the ground of its first line is.
	let head: CGFloat
	let size: CGSize
	/// What is too wide for the room scrolls: from where, and what. Beside the first column, or all of a block of code.
	let rest: (from: CGFloat, layout: Placement)?

	init(cells: [Cell], marks: [Mark] = [], lines: [CGFloat] = [], head: CGFloat = 0, size: CGSize, rest: (from: CGFloat, layout: Placement)? = nil) {
		(self.cells, self.marks, self.lines, self.head, self.size, self.rest) = (cells, marks, lines, head, size, rest)
	}
}

/// Texts as one view, which places them and draws their marks and lines itself. Stacks of a view for each
/// cell, line and ground took a table 54 ms to measure and 24 to show (run 52827270596), three frames each.
struct PlacedTexts: NSViewRepresentable {
	/// Where all stands in the room it gets.
	let layout: (CGFloat) -> Placement
	/// A click on a text that selects nothing.
	var clicked: (@MainActor () -> Void)?
	@Environment(\.selecting) private var selecting
	@Environment(\.openURL) private var openURL

	init(clicked: (@MainActor () -> Void)? = nil, layout: @escaping (CGFloat) -> Placement) { (self.clicked, self.layout) = (clicked, layout) }

	func makeNSView(context _: Context) -> PlacedTextsView { PlacedTextsView() }
	func updateNSView(_ view: PlacedTextsView, context _: Context) { view.show(layout, clicked: clicked, in: selecting, opens: openURL) }
	func sizeThatFits(_ proposal: ProposedViewSize, nsView view: PlacedTextsView, context _: Context) -> CGSize? { view.fit(proposal.width) }
	static func dismantleNSView(_ view: PlacedTextsView, coordinator _: ()) { view.leave() }
}

final class PlacedTextsView: NSView {
	private var make: ((CGFloat) -> Placement)?
	private var clicked: (@MainActor () -> Void)?
	private weak var selecting: Selecting?
	private var opens: OpenURLAction?
	/// What it told SwiftUI last.
	private var fitted: Placement?
	private var placed: Placement?
	private var pieces: [PieceView] = []
	private var side: SideScroll?

	override var isFlipped: Bool { true }

	func show(_ make: @escaping (CGFloat) -> Placement, clicked: (@MainActor () -> Void)?, in selecting: Selecting?, opens: OpenURLAction) {
		(self.make, self.clicked, self.selecting, self.opens, fitted, placed) = (make, clicked, selecting, opens, nil, nil)
		needsLayout = true
	}

	func fit(_ width: CGFloat?) -> CGSize? {
		fitted = make?(max(120, width.flatMap { $0.isFinite ? $0 : nil } ?? 640))
		return fitted?.size
	}

	func leave() {
		pieces.forEach { $0.leave() }
		side?.grid.leave()
	}

	// One that is only measured never comes into a window, and makes no texts.
	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		needsLayout = true
	}

	override func layout() {
		super.layout()
		guard window != nil, let make else { return }
		// The room it was given is as wide as what it asked for, but for a rounding.
		place(fitted.flatMap { abs($0.size.width - bounds.width) < 1.5 ? $0 : nil } ?? make(max(120, bounds.width)))
	}

	fileprivate func place(_ layout: Placement) {
		guard layout !== placed else { return }
		placed = layout
		while pieces.count > layout.cells.count {
			let piece = pieces.removeLast()
			piece.leave()
			piece.removeFromSuperview()
		}
		while pieces.count < layout.cells.count {
			let piece = PieceView()
			pieces.append(piece)
			addSubview(piece)
		}
		for (piece, cell) in zip(pieces, layout.cells) {
			piece.show(key: cell.key, text: cell.text, source: cell.source, wraps: true, lineLimit: nil, in: selecting, opens: opens)
			piece.clicked = clicked
			if piece.frame != cell.frame { piece.frame = cell.frame }
		}
		if let (from, rest) = layout.rest {
			let side = side ?? SideScroll()
			if side.superview == nil { addSubview(side) }
			self.side = side
			side.frame = CGRect(x: from, y: 0, width: max(0, bounds.width - from), height: layout.size.height)
			(side.grid.selecting, side.grid.opens) = (selecting, opens)
			side.grid.frame = CGRect(origin: .zero, size: rest.size)
			side.grid.place(rest)
		} else {
			side?.grid.leave()
			side?.removeFromSuperview()
			side = nil
		}
		needsDisplay = true
	}

	override func draw(_: NSRect) {
		guard let placed else { return }
		if placed.head > 0 {
			NSColor(Color.raised).setFill()
			CGRect(x: 0, y: 0, width: bounds.width, height: placed.head).fill()
		}
		NSColor(Color.hair).setFill()
		for y in placed.lines { CGRect(x: 0, y: y, width: bounds.width, height: 0.7).fill(using: .sourceOver) }
		for mark in placed.marks {
			switch mark {
			case .dot(let rect, let color):
				NSColor(color).setFill()
				NSBezierPath(ovalIn: rect).fill()
			case .bar(let rect, let color):
				NSColor(color).setFill()
				let round = min(rect.width, rect.height) / 2
				NSBezierPath(roundedRect: rect, xRadius: round, yRadius: round).fill()
			case .label(let text, let point): text.draw(at: point)
			}
		}
		NSColor(Color.hair).setFill()
		if let rest = placed.rest { CGRect(x: rest.from - 1, y: 0, width: 1, height: bounds.height).fill(using: .sourceOver) }
	}
}

/// Moves sideways what is wider than the room; up and down is the conversation's.
final class SideScroll: NSScrollView {
	fileprivate let grid = PlacedTextsView()

	init() {
		super.init(frame: .zero)
		(drawsBackground, hasVerticalScroller, hasHorizontalScroller, autohidesScrollers, scrollerStyle) = (false, false, true, true, .overlay)
		(horizontalScrollElasticity, verticalScrollElasticity) = (.allowed, .none)
		documentView = grid
	}

	required init?(coder _: NSCoder) { nil }

	override func scrollWheel(with event: NSEvent) {
		if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
	}
}
