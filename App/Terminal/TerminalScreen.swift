import OmpKit
import SwiftUI
import UIKit

/// What the stage and the screen view tell each other.
@MainActor @Observable final class TerminalScreenModel {
	fileprivate weak var view: TerminalScreenView?
	/// The reader is in the history, away from the live end.
	var isBack = false
	/// A link a tap found, to be asked about before it opens.
	var link: URL?
	/// The keyboard is up for the screen.
	var hasKeyboard = false
	/// Columns and rows that fit the view as it is now.
	var fits: (columns: Int, rows: Int)?
	/// The stage is on the screen: what comes late for it opens only while it is.
	var isOnScreen = false

	func toTheEnd() { view?.followAgain(animated: true) }
	func showKeyboard() { _ = view?.becomeFirstResponder() }
	func hideKeyboard() { _ = view?.resignFirstResponder() }
}

/// The screen of one pane, in UIKit: the history scrolls under the finger with the system's momentum, the keyboard types
/// into it, and a long touch selects.
struct TerminalScreen: UIViewRepresentable {
	let screen: Screen
	let model: TerminalScreenModel
	let fontSize: CGFloat
	/// What was typed on the keyboard, or with a hardware one.
	let typed: (ScreenInput) -> Void
	/// The text size the fingers chose.
	let zoomed: (CGFloat) -> Void

	func makeUIView(context _: Context) -> TerminalScreenView {
		let view = TerminalScreenView(model: model)
		model.view = view
		return view
	}

	func updateUIView(_ view: TerminalScreenView, context _: Context) {
		// Colors come from the theme, and are drawn again when it changes.
		_ = (Look.shared.darkTheme.name, Look.shared.lightTheme.name)
		view.typed = typed
		view.zoomed = zoomed
		view.fontSize = fontSize
		view.screen = screen
		view.redraw()
	}

	static func dismantleUIView(_ view: TerminalScreenView, coordinator _: ()) { view.screen = nil }
}

final class TerminalScreenView: UIScrollView, UIKeyInput, UIScrollViewDelegate, UIEditMenuInteractionDelegate {
	typealias Spot = Screen.Spot

	var screen: Screen? {
		didSet {
			guard screen !== oldValue else { return }
			oldValue?.onChange = nil
			screen?.onChange = { [weak self] in self?.changed($0) }
			(selection, selected, first) = (nil, nil, screen?.first ?? 0)
			isFollowing = true
			setNeedsLayout()
		}
	}
	var typed: (ScreenInput) -> Void = { _ in }
	var zoomed: (CGFloat) -> Void = { _ in }
	var fontSize: CGFloat {
		get { painter.size }
		set {
			guard newValue != painter.size, !isPinching else { return }
			painter.size = newValue
			setNeedsLayout()
		}
	}

	private let model: TerminalScreenModel
	private let painter = ScreenPainter(size: 12)
	private let canvas = Canvas()
	private lazy var menu = UIEditMenuInteraction(delegate: self)
	/// The live end is in sight, and the view goes with the program: its last rows and its cursor.
	private var isFollowing = true
	private var isPinching = false
	private var laidOut = CGSize.zero
	private var laidOutContent = CGSize.zero
	private var pinchedFrom: CGFloat = 12
	/// The oldest line kept when the content was laid out last: lines dropped above move what is read.
	private var first = 0
	private var selection: (from: Spot, to: Spot)?
	/// The text of the selection as it showed when it was made: what is copied is what was selected.
	private var selected: String?
	/// Where a long touch began, a word.
	private var anchor: (from: Spot, to: Spot)?
	/// A finger that moves over a program that asked for the mouse turns its wheel, as vi with the mouse on or a pager
	/// wants; the history scrolls only otherwise.
	private lazy var wheel = UIPanGestureRecognizer(target: self, action: #selector(wheeled(_:)))
	/// How far the finger went since the last turn of the wheel.
	private var wheelRest: CGFloat = 0
	private static let margin: CGFloat = 6

	init(model: TerminalScreenModel) {
		self.model = model
		super.init(frame: .zero)
		delegate = self
		backgroundColor = TerminalColors.background
		alwaysBounceVertical = true
		keyboardDismissMode = .none
		contentInsetAdjustmentBehavior = .never
		canvas.host = self
		addSubview(canvas)
		addInteraction(menu)
		addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
		let long = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
		long.minimumPressDuration = 0.35
		addGestureRecognizer(long)
		addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
		wheel.maximumNumberOfTouches = 1
		wheel.isEnabled = false
		addGestureRecognizer(wheel)
		isAccessibilityElement = true
		accessibilityLabel = "Terminal"
		accessibilityIdentifier = "screen"
		accessibilityTraits = [.allowsDirectInteraction, .updatesFrequently]
	}

	@available(*, unavailable) required init?(coder _: NSCoder) { nil }

	private var cell: CGSize { painter.cell }

	// MARK: Layout

	override func layoutSubviews() {
		super.layoutSubviews()
		guard let screen else { return }
		let fits = painter.fitting(CGSize(width: bounds.width - Self.margin * 2, height: bounds.height - Self.margin * 2))
		if model.fits.map({ $0 != fits }) ?? true { model.fits = fits }
		// Opened at the size it has here; a view that gives the window its size keeps giving it.
		if screen.view == nil, screen.ended == nil, !screen.hasShown, bounds.height > 0 {
			screen.open(columns: fits.columns, rows: fits.rows)
		} else if screen.sizes, screen.view != nil {
			screen.resize(columns: fits.columns, rows: fits.rows)
		}
		let size = contentSizeFor(screen)
		if contentSize != size { contentSize = size }
		// The keyboard came or went, or the text has another size: the live end stays in sight.
		if bounds.size != laidOut || size != laidOutContent {
			(laidOut, laidOutContent) = (bounds.size, size)
			follow()
		}
		canvas.frame = CGRect(origin: contentOffset, size: bounds.size)
		canvas.setNeedsDisplay()
		accessibilityValue = screen.shownText
	}

	private func contentSizeFor(_ screen: Screen) -> CGSize {
		let lines = screen.top - screen.first + screen.rows
		return CGSize(width: max(bounds.width, CGFloat(screen.columns) * cell.width + Self.margin * 2), height: max(bounds.height, CGFloat(lines) * cell.height + Self.margin * 2))
	}

	/// Where line `number` begins, in the content.
	private func y(of number: Int) -> CGFloat { Self.margin + CGFloat(number - (screen?.first ?? 0)) * cell.height }

	private func spot(at point: CGPoint) -> Spot {
		let row = Int(floor((point.y - Self.margin) / cell.height))
		let column = Int(floor((point.x - Self.margin) / cell.width))
		return Spot(line: (screen?.first ?? 0) + max(0, row), column: min(max(0, column), screen?.columns ?? 0))
	}

	func redraw() {
		setNeedsLayout()
		canvas.setNeedsDisplay()
	}

	private func changed(_: Screen.Change) {
		guard let screen else { return }
		// Lines dropped at the top of the history: what is read stays where it is.
		if screen.first != first, !isFollowing {
			contentOffset.y = max(0, contentOffset.y - CGFloat(screen.first - first) * cell.height)
		}
		first = screen.first
		// The program takes the finger's moves while it wants the mouse, and the live end is in sight.
		let wheels = screen.modes.mouse != nil && isFollowing
		if wheel.isEnabled != wheels { (wheel.isEnabled, isScrollEnabled) = (wheels, !wheels) }
		let size = contentSizeFor(screen)
		if contentSize != size { contentSize = size }
		follow()
		canvas.setNeedsDisplay()
		accessibilityValue = screen.shownText
		UIAccessibility.post(notification: .layoutChanged, argument: nil)
	}

	// MARK: Following

	/// The live end in sight: the last rows, and the cursor where a window wider or taller than the phone has it.
	private func follow(animated: Bool = false) {
		guard let screen, isFollowing, !isDragging, !isDecelerating, bounds.height > 0 else { return }
		let most = CGPoint(x: max(0, contentSize.width - bounds.width), y: max(0, contentSize.height - bounds.height))
		var target = CGPoint(x: min(contentOffset.x, most.x), y: most.y)
		if let cursor = screen.cursor {
			let x = Self.margin + CGFloat(cursor.x) * cell.width
			if x < target.x + cell.width * 2 { target.x = max(0, x - bounds.width / 3) }
			if x > target.x + bounds.width - cell.width * 3 { target.x = min(most.x, x - bounds.width * 2 / 3) }
			let y = y(of: screen.top + cursor.y)
			if y < target.y { target.y = max(0, y - cell.height) }
		}
		if target != contentOffset { setContentOffset(target, animated: animated) }
	}

	func followAgain(animated: Bool) {
		isFollowing = true
		model.isBack = false
		follow(animated: animated)
	}

	func scrollViewWillBeginDragging(_: UIScrollView) {
		isFollowing = false
		model.isBack = true
	}

	func scrollViewDidEndDragging(_: UIScrollView, willDecelerate: Bool) { if !willDecelerate { settle() } }
	func scrollViewDidEndDecelerating(_: UIScrollView) { settle() }

	/// Back at the live end, the view goes with the program again.
	private func settle() {
		let bottom = max(0, contentSize.height - bounds.height)
		if contentOffset.y >= bottom - cell.height { followAgain(animated: false) }
	}

	// MARK: Drawing

	fileprivate func draw(in context: CGContext, _ dirty: CGRect) {
		context.setFillColor(TerminalColors.background.cgColor)
		context.fill(dirty)
		guard let screen, cell.height > 0 else { return }
		painter.beginWhole()
		context.saveGState()
		defer { context.restoreGState() }
		// From the content to the canvas, which stands where the content is in sight.
		context.translateBy(x: Self.margin - contentOffset.x, y: -contentOffset.y)
		if screen.columns == 0, let before = screen.before {
			context.translateBy(x: 0, y: Self.margin)
			return painter.draw(before, rows: painter.fitting(CGSize(width: 0, height: bounds.height - Self.margin * 2)).rows, in: context)
		}
		let firstShown = screen.first + max(0, Int(floor((contentOffset.y - Self.margin) / cell.height)))
		let count = Int(ceil(bounds.height / cell.height)) + 1
		var missing: Int?
		for number in firstShown..<min(firstShown + count, screen.top + screen.rows) {
			let top = y(of: number)
			if let line = screen.line(number) {
				painter.draw(line, styles: screen.styles, at: top, in: context)
			} else if number < screen.top {
				missing = missing ?? number
			}
			if let selection { painter.select(number, from: selection.from, to: selection.to, width: screen.columns, at: top, in: context) }
		}
		if let ahead = screen.ahead { painter.draw(ahead, at: y(of: Int(ahead.line)), in: context) }
		if let cursor = screen.shownCursor, cursor.visible, screen.ended == nil {
			let column = min(cursor.x, max(0, screen.columns - 1))
			let rect = CGRect(x: CGFloat(column) * cell.width, y: y(of: screen.top + cursor.y), width: cell.width, height: cell.height)
			painter.cursor(cursor, in: rect, isActive: isFirstResponder, composing: "", in: context)
		}
		if let missing { Task { await screen.loadHistory(from: max(screen.first, missing - 200), to: missing + 300) } }
	}

	// MARK: Keys

	override var canBecomeFirstResponder: Bool { true }

	override func becomeFirstResponder() -> Bool {
		let became = super.becomeFirstResponder()
		if became { model.hasKeyboard = true }
		canvas.setNeedsDisplay()
		return became
	}

	override func resignFirstResponder() -> Bool {
		let resigned = super.resignFirstResponder()
		if resigned { model.hasKeyboard = false }
		canvas.setNeedsDisplay()
		return resigned
	}

	// A terminal takes what is typed as it is: nothing corrects, completes or capitalizes it.
	var autocorrectionType = UITextAutocorrectionType.no
	var autocapitalizationType = UITextAutocapitalizationType.none
	var spellCheckingType = UITextSpellCheckingType.no
	var smartQuotesType = UITextSmartQuotesType.no
	var smartDashesType = UITextSmartDashesType.no
	var smartInsertDeleteType = UITextSmartInsertDeleteType.no
	var inlinePredictionType = UITextInlinePredictionType.no
	var keyboardType = UIKeyboardType.asciiCapable

	var hasText: Bool { true }

	func insertText(_ text: String) {
		switch text {
		case "\n": type(.key("Enter"))
		case "\t": type(.key("Tab"))
		default: type(.text(text))
		}
	}

	func deleteBackward() { type(.key("BSpace")) }

	private func type(_ input: ScreenInput) {
		clearSelection()
		followAgain(animated: false)
		typed(input)
	}

	/// A hardware keyboard's keys that are no text: tmux's names, as on the Mac.
	override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
		var rest: Set<UIPress> = []
		for press in presses {
			if let key = press.key, let name = Self.name(of: key) { type(.key(name)) } else { rest.insert(press) }
		}
		if !rest.isEmpty { super.pressesBegan(rest, with: event) }
	}

	static func name(of key: UIKey) -> String? {
		let flags = key.modifierFlags.intersection([.control, .shift, .command])
		guard !flags.contains(.command) else { return nil }
		let special: [UIKeyboardHIDUsage: String] = [
			.keyboardReturnOrEnter: "Enter", .keypadEnter: "Enter", .keyboardTab: "Tab", .keyboardDeleteOrBackspace: "BSpace", .keyboardEscape: "Escape",
			.keyboardDeleteForward: "DC", .keyboardInsert: "IC", .keyboardLeftArrow: "Left", .keyboardRightArrow: "Right", .keyboardDownArrow: "Down",
			.keyboardUpArrow: "Up", .keyboardHome: "Home", .keyboardEnd: "End", .keyboardPageUp: "PPage", .keyboardPageDown: "NPage",
			.keyboardF1: "F1", .keyboardF2: "F2", .keyboardF3: "F3", .keyboardF4: "F4", .keyboardF5: "F5", .keyboardF6: "F6",
			.keyboardF7: "F7", .keyboardF8: "F8", .keyboardF9: "F9", .keyboardF10: "F10", .keyboardF11: "F11", .keyboardF12: "F12",
		]
		let prefix = flags.contains(.control) ? "C-" : ""
		if let name = special[key.keyCode] {
			if name == "Tab", flags.contains(.shift) { return prefix + "BTab" }
			return prefix + (flags.contains(.shift) ? "S-" : "") + name
		}
		// C-a for a letter; Option writes characters, as on the Mac.
		guard flags.contains(.control), let letter = key.charactersIgnoringModifiers.lowercased().first else { return nil }
		return "C-\(letter)"
	}

	override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
		switch action {
		case #selector(paste(_:)): UIPasteboard.general.hasStrings
		case #selector(copy(_:)): selected != nil
		default: super.canPerformAction(action, withSender: sender)
		}
	}

	override func paste(_: Any?) {
		guard let text = UIPasteboard.general.string else { return }
		type(.paste(text))
	}

	override func copy(_: Any?) {
		guard let selected else { return }
		UIPasteboard.general.string = selected
		clearSelection()
	}

	// MARK: Touch

	@objc private func tapped(_ tap: UITapGestureRecognizer) {
		guard let screen else { return }
		if selection != nil { return clearSelection() }
		let spot = spot(at: tap.location(in: self))
		if let link = screen.link(at: spot) { return model.link = link }
		_ = becomeFirstResponder()
		// A program that asked for the mouse gets the tap as a click where it was.
		if screen.modes.mouse != nil, isFollowing {
			let y = min(max(spot.line - screen.top, 0), max(screen.rows - 1, 0))
			let x = min(max(spot.column, 0), max(screen.columns - 1, 0))
			typed(.mouse("press", "left", y, x, ""))
			typed(.mouse("release", "left", y, x, ""))
		}
	}

	/// A cell's height of the finger's move is one turn of the wheel where it is: down shows what is above, as the
	/// history would.
	@objc private func wheeled(_ pan: UIPanGestureRecognizer) {
		guard let screen, screen.modes.mouse != nil, cell.height > 0 else { return }
		if pan.state == .began { wheelRest = 0 }
		wheelRest += pan.translation(in: self).y
		pan.setTranslation(.zero, in: self)
		let spot = spot(at: pan.location(in: self))
		let y = min(max(spot.line - screen.top, 0), max(screen.rows - 1, 0))
		let x = min(max(spot.column, 0), max(screen.columns - 1, 0))
		while abs(wheelRest) >= cell.height {
			let up = wheelRest > 0
			typed(.mouse("press", up ? "wheel-up" : "wheel-down", y, x, ""))
			wheelRest += up ? -cell.height : cell.height
		}
	}

	@objc private func held(_ press: UILongPressGestureRecognizer) {
		guard let screen else { return }
		let spot = spot(at: press.location(in: self))
		switch press.state {
		case .began:
			let word = screen.word(at: spot)
			anchor = word
			select(word)
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
		case .changed:
			guard let anchor else { return }
			let word = screen.word(at: spot)
			select((min(anchor.from, word.from), max(anchor.to, word.to)))
		case .ended:
			anchor = nil
			guard let selection else { return }
			let point = CGPoint(x: Self.margin + CGFloat(selection.from.column) * cell.width, y: y(of: selection.from.line))
			menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
		default: anchor = nil
		}
	}

	@objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
		switch pinch.state {
		case .began:
			isPinching = true
			pinchedFrom = painter.size
		case .changed:
			let size = min(max((pinchedFrom * pinch.scale).rounded(), 7), 26)
			guard size != painter.size else { return }
			painter.size = size
			setNeedsLayout()
			canvas.setNeedsDisplay()
		default:
			isPinching = false
			zoomed(painter.size)
		}
	}

	/// A selection keeps its text as it shows now.
	private func select(_ range: (from: Spot, to: Spot)?) {
		selection = range
		selected = range.flatMap { range in screen.map { $0.text(from: range.from, to: range.to) } }
		canvas.setNeedsDisplay()
	}

	private func clearSelection() {
		guard selection != nil else { return }
		menu.dismissMenu()
		select(nil)
	}

	func editMenuInteraction(_: UIEditMenuInteraction, menuFor _: UIEditMenuConfiguration, suggestedActions _: [UIMenuElement]) -> UIMenu? {
		var actions = [UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.copy(nil) }]
		if let screen {
			actions.append(UIAction(title: "Select All", image: UIImage(systemName: "selection.pin.in.out")) { [weak self] _ in
				guard let self else { return }
				select((Spot(line: screen.first, column: 0), Spot(line: screen.top + screen.rows - 1, column: screen.columns)))
				DispatchQueue.main.async { self.menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: self.bounds.midX, y: self.contentOffset.y + 40))) }
			})
		}
		return UIMenu(children: actions)
	}
}

/// Stands where the content is in sight, and draws only that.
private final class Canvas: UIView {
	weak var host: TerminalScreenView?

	override init(frame: CGRect) {
		super.init(frame: frame)
		isOpaque = true
		isUserInteractionEnabled = false
		contentMode = .redraw
	}

	@available(*, unavailable) required init?(coder _: NSCoder) { nil }

	override func draw(_ rect: CGRect) {
		guard let context = UIGraphicsGetCurrentContext() else { return }
		host?.draw(in: context, rect)
	}
}
