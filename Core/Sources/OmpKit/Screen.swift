import Foundation
import Observation
import OmoiCore

/// What is typed, pasted or clicked in a screen, for the program in its pane.
public enum ScreenInput: Encodable, Hashable, Sendable {
	case text(String)
	/// tmux's name of a key, such as `S-Enter` or `C-a`.
	case key(String)
	case paste(String)
	/// action, button, row, column, and the modifiers as letters of S, M, C.
	case mouse(String, String, Int, Int, String)

	/// The key with Ctrl, Alt or both held, by tmux's names: `C-c`, `M-f`, `C-M-Left`, `C-Space`. Text of more than one
	/// character, a paste and the mouse stay as they are.
	public func modified(control: Bool, alt: Bool) -> ScreenInput {
		guard control || alt else { return self }
		let prefix = (control ? "C-" : "") + (alt ? "M-" : "")
		switch self {
		case .key(let name): return .key(prefix + name)
		// tmux names a control letter by its small letter, and Space by its name.
		case .text(" "): return .key(prefix + "Space")
		case .text(let text) where text.count == 1: return .key(prefix + (control ? text.lowercased() : text))
		default: return self
		}
	}

	private enum Key: String, CodingKey { case t, k, p, m }

	public func encode(to encoder: any Encoder) throws {
		var object = encoder.container(keyedBy: Key.self)
		switch self {
		case .text(let text): try object.encode(text, forKey: .t)
		case .key(let key): try object.encode(key, forKey: .k)
		case .paste(let text): try object.encode(text, forKey: .p)
		case .mouse(let action, let button, let y, let x, let mods):
			var list = object.nestedUnkeyedContainer(forKey: .m)
			try list.encode(action)
			try list.encode(button)
			try list.encode(y)
			try list.encode(x)
			try list.encode(mods)
		}
	}
}

/// One view of a pane: its screen as the computer keeps it, the history above it, and what the program asked for.
///
/// The computer sends what changed, never the program's bytes; each step is applied as it comes and acknowledged, so
/// the next one comes, and a slow network shows the newest state rather than a backlog.
@MainActor @Observable
public final class Screen {
	/// What a step changed, for whoever draws it.
	public struct Change: Sendable {
		/// Rows of the screen that are new.
		public var rows = IndexSet()
		/// Lines the screen moved up before.
		public var scrolled = 0
		/// Everything is new: another size, or another opening.
		public var all = false
	}

	public private(set) var pane: Terminal.Pane
	/// Its name on the wire; each opening has its own.
	public private(set) var view: String?
	public private(set) var columns = 0
	public private(set) var rows = 0
	@ObservationIgnored public private(set) var lines: [TerminalLine] = []
	@ObservationIgnored public private(set) var styles: [Int: TerminalStyle] = [0: .plain]
	@ObservationIgnored public private(set) var cursor: ScreenStep.Cursor?
	public private(set) var modes = ScreenStep.Modes()
	/// The number of the oldest line kept, and of the first line on the screen.
	public private(set) var first = 0
	public private(set) var top = 0
	/// Lines of history known here, by their number.
	@ObservationIgnored public private(set) var history: [Int: TerminalLine] = [:]
	/// This view gives the window its size; one that does not only looks.
	public private(set) var sizes: Bool
	/// Input that did not arrive: the connection broke as it went, or its pane ended or the connection stayed away while
	/// it waited.
	public private(set) var lost = 0 { didSet { onLost?() } }
	/// Input the computer dropped, since its pane ended as it went.
	public private(set) var dropped = 0 { didSet { onLost?() } }
	/// Goes on with the pane tmux makes active when its own ends, while the window lives (CONTRACT 3b); one that does not
	/// ends with its pane.
	public let follows: Bool
	/// It has shown since it was opened.
	public private(set) var hasShown = false
	/// How the program looked as its terminal was closed: only to look at, until its first picture is here.
	@ObservationIgnored public private(set) var before: Picture?
	/// Why it ended; nothing follows.
	public private(set) var ended: String?
	/// How often the program rang.
	public private(set) var bells = 0
	@ObservationIgnored public var onChange: (@MainActor (Change) -> Void)?
	/// The program copied this.
	@ObservationIgnored public var onClip: (@MainActor (String) -> Void)?
	/// Something typed did not arrive.
	@ObservationIgnored public var onLost: (@MainActor () -> Void)?

	private let remote: Remote
	/// The opening whose picture shows: the history and the styles kept are of it, since each opening numbers its styles.
	private var pictured: String?
	/// The size it was opened with, for opening it again after a lost connection.
	private var wanted: (columns: Int, rows: Int)?
	private var asked: Set<Int> = []
	/// What was typed while the view opens or the connection is away: it goes once the view shows the same process again.
	private var kept: [ScreenInput] = []
	/// When the first of it was typed.
	private var keptSince = ContinuousClock.now
	/// What waited longer is not sent: the user has long given up on it.
	static let patience = Duration.seconds(20)
	/// Where the user saw the cursor when the connection went away: what they type then is for what stands there.
	private var left: Place?
	private var closings = 0
	/// Another program took the pane over since it was opened, and did not show itself yet.
	private var isReplaced = false

	/// What was typed is for: this process, and where its cursor stood in this opening.
	struct Aim {
		fileprivate var view: String
		fileprivate var pane: Terminal.Pane.Named
		/// None before anything of the pane showed: the user typed ahead.
		fileprivate var place: Place?
		/// The picture of that opening was there, and not the one before.
		fileprivate var isOfThis: Bool
		/// How often the screen had been closed: what was typed before that is for nobody.
		fileprivate var closings: Int
	}

	/// Where the cursor stood, and how its line read: in another row, or a window of another size, it can be the next question
	/// in the same words.
	fileprivate struct Place: Equatable {
		var text: String
		var behind: String
		var column: Int
		var row: Int
		var size: [Int]
		var isAlternate: Bool

		/// The same, but for what stands behind the cursor.
		func isBeside(_ other: Place) -> Bool {
			var other = other
			other.behind = behind
			return other == self
		}
	}
	/// What is typed, shown at the cursor before the computer's answer has it: the shared core's rule.
	private var echo = TypedAhead()
	/// How much was typed in this opening: the number of the last input.
	private var typed: UInt64 = 0
	/// Looks again once a guess the computer never answered is over.
	private var looksAgain: Task<Void, Never>?
	/// Frames of this view go out one after another, in the order they were made.
	private var sending: Task<Void, Never>?
	private static var made = 0

	public init(_ pane: Terminal.Pane, in remote: Remote, sizes: Bool, follows: Bool = false) {
		self.pane = pane
		self.remote = remote
		self.sizes = sizes
		self.follows = follows
		before = remote.pictures.first { $0.pane == pane.named }
	}

	/// Shows the pane at this size; with `sizes`, the window takes it.
	public func open(columns: Int, rows: Int) {
		if hasShown { left = place }
		// It shows where there is room for all of it. What the user types then is for what they see there, as after a lost
		// connection.
		if let picture = before {
			if picture.columns <= columns, picture.rows <= rows { left = picture.place } else { before = nil }
		}
		wanted = (columns, rows)
		shut()
		Self.made += 1
		// The numbers begin again, and what was on its way may never have arrived.
		typed = 0
		echo.clear()
		let view = "v\(Self.made)"
		self.view = view
		(ended, hasShown) = (nil, false)
		remote.screens[view] = self
		send(Opening(v: view, pane: pane.named, columns: columns, rows: rows, sizes: sizes, follows: follows ? true : nil))
	}

	/// Opens the pane again, as after a lost connection or once it runs something else. It only looks then: meanwhile the
	/// window can have become another screen's, and it takes this size again only when the user asks (`takeSize`).
	public func reopen(_ pane: Terminal.Pane? = nil) {
		if let pane {
			if pane.named != self.pane.named {
				dropKept()
				forgetPicture()
			}
			self.pane = pane
		}
		guard let wanted else { return }
		sizes = false
		open(columns: wanted.columns, rows: wanted.rows)
	}

	/// Another program runs in the pane: what shows is not its own, and what is typed before it shows is for nobody.
	private func forgetPicture() {
		(columns, rows, lines, cursor, modes, history, pictured) = (0, 0, [], nil, .init(), [:], nil)
		(left, before, hasShown, echo, isReplaced) = (nil, nil, false, TypedAhead(), true)
		onChange?(Change(all: true))
	}

	/// The view has this much room now: a picture from before that it does not hold whole is gone. What was typed at it is for
	/// what stood there all the same.
	public func hasRoom(columns: Int, rows: Int) {
		guard let before, before.columns > columns || before.rows > rows else { return }
		(self.before, left) = (nil, kept.isEmpty ? nil : left)
		onChange?(Change(all: true))
	}

	public func resize(columns: Int, rows: Int) {
		guard let view, wanted.map({ $0 != (columns, rows) }) ?? true else { return }
		wanted = (columns, rows)
		send(Resize(v: view, size: [columns, rows]))
	}

	/// The window takes this view's size again.
	public func takeSize() {
		guard let view, !sizes else { return }
		sizes = true
		send(Sizing(v: view, sizes: true))
	}

	/// What is typed here has a program to go to, now or once the view shows it.
	public var isOpen: Bool { view != nil && ended == nil }

	/// What is typed reaches the program now: the view shows the program as it is, the program runs, and the computer is
	/// reached.
	public var takesInput: Bool { isOpen && hasShown && remote.state == .online }

	/// Sends what was typed, or keeps it until the view shows the program as it is now: while it opens, and while the
	/// connection is away. The mouse does not wait: it is for what shows. False when nothing takes it, which the user is
	/// to see.
	@discardableResult public func send(_ input: [ScreenInput]) -> Bool {
		guard isOpen, !input.isEmpty else { return false }
		if takesInput {
			go(input)
			return true
		}
		let typed = input.filter { if case .mouse = $0 { false } else { true } }
		guard !typed.isEmpty, !isReplaced else { return false }
		if kept.isEmpty { keptSince = .now }
		kept += typed
		return true
	}

	// MARK: What is typed, before the computer shows it

	/// The time in ms, by which the core tells a letter's round trip. A test sets its own.
	var clock: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

	/// What shows over the screen: what was typed and is still on its way.
	public var ahead: AheadText? { echo.ahead() }

	/// The cursor as the user sees it: behind what they typed.
	public var shownCursor: ScreenStep.Cursor? {
		guard var cursor else { return nil }
		if let ahead, ahead.line == Int64(top + cursor.y) { cursor.x = Int(ahead.cursor) }
		return cursor
	}

	/// The cursor, and the line it stands in.
	private var seen: SeenLine? {
		guard let cursor, columns > 0 else { return nil }
		let line = top + cursor.y
		return SeenLine(line: Int64(line), column: UInt32(max(0, cursor.x)), isVisible: cursor.visible, columns: UInt32(columns), cells: cells(line, concealed: "\u{FFFC}"))
	}

	/// Shows `input`, the one of number `typed`, before the computer's answer, where it is known what comes of it.
	private func show(_ input: [ScreenInput]) {
		let (now, before) = (clock(), ahead)
		for item in input {
			switch item {
			case .text(let text): echo.typed(number: typed, text: text, nowMs: now)
			case .key("BSpace"): echo.erased(number: typed, nowMs: now)
			case .mouse("move", _, _, _, _), .mouse("release", _, _, _, _): break
			case .key, .paste, .mouse: echo.other(number: typed, nowMs: now)
			}
		}
		if ahead != before { onChange?(Change()) }
		guard looksAgain == nil else { return }
		looksAgain = Task { [weak self] in
			while self?.echo.isWaiting() == true {
				try? await Task.sleep(for: .seconds(1))
				guard let self else { return }
				let before = ahead
				echo.expire(nowMs: clock())
				if ahead != before || before == nil { onChange?(Change()) }
			}
			self?.looksAgain = nil
		}
	}

	/// What something typed now is for; none when nothing takes it.
	var aim: Aim? { isOpen && !isReplaced ? view.map { Aim(view: $0, pane: pane.named, place: left ?? (hasShown ? place : nil), isOfThis: hasShown, closings: closings) } : nil }

	/// Whether something typed then, and held since, may still go: to the same process, and, if another picture came since
	/// than the one it was typed at, only where the cursor reads as it did. Before that picture it may: it waits for it here.
	func stillMeets(_ aim: Aim) -> Bool {
		guard isOpen, pane.named == aim.pane, closings == aim.closings else { return false }
		return !hasShown || aim.place == nil || (view == aim.view && aim.isOfThis) || place == aim.place
	}

	private func sendKept() {
		guard !kept.isEmpty, takesInput else { return }
		// A question that is gone, a program that ended or wrote on: what was typed was not for this. A password, sent to
		// the shell its prompt left behind, would stand in its history.
		guard keptSince.duration(to: .now) < Self.patience, left == nil || isStill(left) else { return dropKept() }
		go(kept)
		kept = []
	}

	/// The cursor stands where it did. What stands behind it can be what a program asks, so it counts; a session of omp
	/// shows its proposals there, which come and go: letters go to it all the same, and nothing that sends them.
	private func isStill(_ left: Place?) -> Bool {
		guard let left, let place, left != place else { return left == place }
		guard left.isBeside(place), showsSession else { return false }
		return kept.allSatisfy { if case .text(let text) = $0 { !text.contains(where: \.isNewline) } else { false } }
	}

	/// A session of omp is on the pane's terminal, and it is omp that runs in front there: a suspended one leaves the terminal
	/// to the shell and what that starts.
	private var showsSession: Bool {
		guard !pane.tty.isEmpty, remote.sessions.contains(where: { $0.tty == pane.tty }) else { return false }
		return remote.terminals.contains { terminal in ["omp", "omoi"].contains(terminal.command) && terminal.panes.contains { $0.active && $0.named == pane.named } }
	}

	/// What waited was for something else, or waited too long.
	private func dropKept() {
		guard !kept.isEmpty else { return }
		kept = []
		lost += 1
	}

	private var place: Place? {
		guard let cursor else { return nil }
		let cells = cells(top + cursor.y)
		return Place(
			text: cells.prefix(cursor.x).joined(), behind: cells.dropFirst(cursor.x).joined().replacing(/\s+$/, with: ""), column: cursor.x, row: cursor.y,
			size: [columns, rows], isAlternate: modes.alternate == true
		)
	}

	private func go(_ input: [ScreenInput]) {
		guard let view else { return }
		typed += 1
		show(input)
		// A view that follows names the pane the user saw: what was on its way when the pane changed is dropped there.
		send(Typed(v: view, pane: follows ? pane.named : nil, input: input, typed: typed)) { [weak self] in self?.lost += 1 }
	}

	/// A tmux command of the user's keys, on this pane while it runs this process; answers where tmux has the keys after
	/// it. Commands and keys of a window are to become one stream the computer routes (contract 3b): this is the one
	/// place that changes then.
	public func run(_ command: String) async throws -> Commanded {
		try await remote.ask(.command(command, on: pane), for: Commanded.self)
	}

	/// Closes it. What was typed and still waits is not sent, and the computer's news says so: nobody looks here any more.
	public func close() {
		if !kept.isEmpty { remote.typingLost = .init(pane: pane) }
		kept = []
		closings += 1
		// One left before it showed anything keeps the picture from before; one that ended has none.
		if ended != nil || columns > 0 { remote.pictures.removeAll { $0.pane == pane.named } }
		if ended == nil, columns > 0 {
			remote.pictures = remote.pictures.suffix(Self.picturesKept - 1) + [Picture(pane: pane.named, columns: columns, lines: lines, styles: styles, place: left ?? place)]
		}
		shut()
	}

	/// What a terminal showed of a program.
	public struct Picture {
		let pane: Terminal.Pane.Named
		let columns: Int
		public let lines: [TerminalLine]
		public let styles: [Int: TerminalStyle]
		fileprivate let place: Place?
		var rows: Int { lines.count }
	}

	private static let picturesKept = 16

	/// Gives the size back while the app is in the background; what waits goes once it is open again.
	public func rest() { shut() }

	private func shut() {
		// Nothing tells any more what became of what is on its way.
		echo.clear()
		guard let view else { return }
		self.view = nil
		remote.screens[view] = nil
		send(Closing(v: view))
	}

	/// The lines of history in `[from, to)` that are not known here, at most 500 at a time.
	public func loadHistory(from: Int, to: Int) async {
		guard let view else { return }
		let from = max(from, first)
		let to = min(to, top, from + 500)
		guard from < to, !asked.contains(from) else { return }
		asked.insert(from)
		defer { asked.remove(from) }
		guard let answer = try? await remote.ask(.lines(of: view, from: from, to: to), for: HistoryLines.self), self.view == view else { return }
		add(answer.styles)
		for placed in answer.rows where placed.at >= first { history[placed.at] = placed.line }
		onChange?(Change())
	}

	func apply(_ step: ScreenStep) {
		guard step.v == view else { return }
		var change = Change()
		let wasAlternate = modes.alternate == true
		// Its pane ended, and it goes on with the one tmux made active, whose screen comes in this step: the history kept
		// was the other one's. The styles stay: the view numbers them once for all its panes.
		if let next = step.pane, next != pane.named {
			dropKept()
			pane = remote.terminals.lazy.flatMap(\.panes).first { $0.named == next } ?? Terminal.Pane(id: next.id, pid: next.pid, tty: "", active: true)
			(history, asked, echo) = ([:], [], TypedAhead())
			change.all = true
		}
		if step.lost == true { dropped += 1 }
		// The picture from before goes, also where an opening that is refused brings no other.
		if before != nil { change.all = true }
		if pictured != view {
			(history, first, top) = ([:], 0, 0)
			// Its first picture comes whole. An opening that is refused brings none: what was kept is not the program's any more.
			if step.size == nil { (columns, rows, lines, cursor) = (0, 0, [], nil) }
			(styles, pictured) = ([0: .plain], view)
		}
		if let size = step.size, size.count == 2 {
			(columns, rows) = (size[0], size[1])
			lines = Array(repeating: TerminalLine(), count: rows)
			change.all = true
		}
		add(step.styles)
		// The screen is in these modes now, the alternate one too.
		if let modes = step.modes { self.modes = modes }
		if let scroll = step.scroll, scroll > 0, !lines.isEmpty {
			let moved = min(scroll, lines.count)
			// On the normal screen they became history; the alternate screen only moved.
			if modes.alternate != true { for (index, line) in lines.prefix(moved).enumerated() { history[top + index] = line } }
			lines.removeFirst(moved)
			lines += Array(repeating: TerminalLine(), count: moved)
			change.scrolled = moved
		}
		for placed in step.rows ?? [] where lines.indices.contains(placed.at) {
			lines[placed.at] = placed.line
			change.rows.insert(placed.at)
		}
		if let cursor = step.cursor { self.cursor = cursor }
		if let numbers = step.lines, numbers.count == 2 {
			// What was kept below the oldest line is gone; the numbers are never used again for something else.
			if numbers[0] > first { history = history.filter { $0.key >= numbers[0] } }
			(first, top) = (numbers[0], numbers[1])
		}
		if change.all || wasAlternate != (modes.alternate == true) { echo.changed() }
		if let seen { echo.stepped(seen: seen, done: step.typed, nowMs: clock()) }
		if let clip = step.clip { onClip?(clip) }
		if step.bell == true { bells += 1 }
		if let sizes = step.sizes { self.sizes = sizes }
		(hasShown, isReplaced, before) = (true, false, nil)
		if let end = step.end {
			echo.clear()
			if let view { remote.screens[view] = nil }
			view = nil
			// The computer heard no acknowledgement for a while and let the view go: it is opened again. What was typed
			// meanwhile is not sent again, since nothing tells whether it arrived.
			if end == "stalled" {
				reopen()
			} else {
				ended = end
				dropKept()
			}
		} else if let view {
			send(Acknowledged(v: view, ack: step.n))
			sendKept()
			left = nil
		}
		onChange?(change)
	}

	/// The connection is back: the computer has forgotten the view.
	func connected() {
		if ended == nil { reopen() }
	}

	/// The connection is gone: what shows is the last known screen, and what is typed waits until it is back.
	func disconnected() {
		if hasShown { left = place }
		hasShown = false
		// What the program does with letters meanwhile, nobody here knows: what waits shows once it is there.
		echo.clear()
		onChange?(Change())
	}

	private func add(_ styles: [String: TerminalStyle]?) {
		for (id, style) in styles ?? [:] { if let id = Int(id) { self.styles[id] = style } }
	}

	private func send(_ frame: some Encodable & Sendable, failed: @escaping @MainActor () -> Void = {}) {
		let before = sending
		sending = Task { [remote] in
			await before?.value
			do { try await remote.send(frame) } catch { failed() }
		}
	}

	private struct Opening: Encodable, Sendable {
		var v: String
		var op = "view"
		var pane: Terminal.Pane.Named
		var columns: Int
		var rows: Int
		var sizes: Bool
		/// Only when it does: a computer before it knows no such field.
		var follows: Bool?
	}

	private struct Resize: Encodable, Sendable {
		var v: String
		var size: [Int]
	}

	private struct Sizing: Encodable, Sendable {
		var v: String
		var sizes: Bool
	}

	private struct Typed: Encodable, Sendable {
		var v: String
		var pane: Terminal.Pane.Named?
		var input: [ScreenInput]
		var typed: UInt64
	}

	private struct Closing: Encodable, Sendable {
		var v: String
		var close = true
	}

	private struct Acknowledged: Encodable, Sendable {
		var v: String
		var ack: Int
	}
}

/// The text of a screen: what each column shows, as it is selected, copied and found.
extension Screen {
	/// A place in the text: the number of a line, as the computer counts them, and a column.
	public struct Spot: Comparable, Hashable, Sendable {
		public var line: Int
		public var column: Int

		public init(line: Int, column: Int) {
			self.line = line
			self.column = column
		}

		public static func < (a: Self, b: Self) -> Bool { (a.line, a.column) < (b.line, b.column) }
	}

	/// The line of that number: on the screen, or in the history known here.
	public func line(_ number: Int) -> TerminalLine? {
		if number >= top { return lines.indices.contains(number - top) ? lines[number - top] : nil }
		return history[number]
	}

	/// The web address at a place, as a program writes it: from `http://` or `https://` to the next space, without the
	/// marks that end a sentence or close what opened before it.
	public func link(at spot: Spot) -> URL? {
		let cells = cells(spot.line)
		guard cells.indices.contains(spot.column) else { return nil }
		let text = cells.joined()
		// The column as a place in the joined text: a cell can hold several characters, or none.
		let offset = cells.prefix(spot.column).reduce(0) { $0 + $1.count }
		for match in text.matches(of: /https?:\/\/[^\s<>"'`]+/) {
			var address = text[match.range]
			while let last = address.last, ".,;:!?".contains(last) || (last == ")" && address.count(where: { $0 == "(" }) < address.count(where: { $0 == ")" })) {
				address = address.dropLast()
			}
			let from = text.distance(from: text.startIndex, to: address.startIndex)
			guard (from..<(from + address.count)).contains(offset) else { continue }
			return URL(string: String(address))
		}
		return nil
	}

	/// What each column of a line shows; a wide cell takes two columns, the second empty.
	/// - Parameter concealed: stands for what the program hides.
	public func cells(_ number: Int, concealed: String? = nil) -> [String] {
		guard let line = line(number) else { return [] }
		var columns: [String] = []
		for run in line.runs {
			let width = styles[run.style]?.width ?? 1
			let hides = concealed != nil && styles[run.style]?.traits.contains(.hidden) == true
			var scalars = run.text.unicodeScalars.makeIterator()
			for count in run.clusters ?? Array(repeating: 1, count: run.text.unicodeScalars.count) {
				var cell = ""
				for _ in 0..<count { if let scalar = scalars.next() { cell.unicodeScalars.append(scalar) } }
				columns.append(hides ? concealed ?? cell : cell)
				if width > 1 { columns += Array(repeating: "", count: width - 1) }
			}
		}
		return columns
	}

	/// The text between two places: a line that goes on in the next joins it, others end with a line break, and no spaces
	/// trail at their end.
	public func text(from: Spot, to: Spot) -> String {
		let (start, end) = from < to ? (from, to) : (to, from)
		var out = ""
		for number in start.line...end.line {
			let cells = cells(number)
			let first = number == start.line ? min(start.column, cells.count) : 0
			let last = number == end.line ? min(end.column, cells.count) : cells.count
			let piece = first < last ? cells[first..<last].joined() : ""
			// `wrapped` marks a line that goes on from the one above it.
			if number > start.line, line(number)?.wrapped != true { out += "\n" }
			let goesOn = number == end.line || line(number + 1)?.wrapped == true
			out += goesOn ? piece : piece.replacing(/\s+$/, with: "")
		}
		return out
	}

	/// The word at a place, as a double click or a long touch takes it: a path, an address or a name stays whole.
	public func word(at spot: Spot) -> (from: Spot, to: Spot) {
		let cells = cells(spot.line)
		let isWord = { (index: Int) in cells.indices.contains(index) && cells[index].contains { $0.isLetter || $0.isNumber || "-_./~:@".contains($0) } }
		guard isWord(spot.column) else { return (spot, Spot(line: spot.line, column: spot.column + 1)) }
		var (start, end) = (spot.column, spot.column)
		while isWord(start - 1) { start -= 1 }
		while isWord(end + 1) { end += 1 }
		return (Spot(line: spot.line, column: start), Spot(line: spot.line, column: end + 1))
	}

	/// The whole line at a place, to its last column.
	public func wholeLine(at spot: Spot) -> (from: Spot, to: Spot) { (Spot(line: spot.line, column: 0), Spot(line: spot.line, column: columns)) }

	/// Every place of `text` in the lines known here, regardless of case, with how many columns it takes.
	public func find(_ text: String) -> [Spot: Int] {
		guard !text.isEmpty else { return [:] }
		var found: [Spot: Int] = [:]
		for number in first..<(top + rows) {
			let cells = cells(number)
			// The characters of the line, each with the column it stands in.
			var joined = ""
			var columnOf: [Int] = []
			for (column, cell) in cells.enumerated() {
				for character in cell {
					joined.append(character)
					columnOf.append(column)
				}
			}
			var from = joined.startIndex
			while let range = joined.range(of: text, options: .caseInsensitive, range: from..<joined.endIndex) {
				let (start, end) = (joined.distance(from: joined.startIndex, to: range.lowerBound), joined.distance(from: joined.startIndex, to: range.upperBound))
				let column = columnOf[start]
				let after = end < columnOf.count ? columnOf[end] : cells.count
				found[Spot(line: number, column: column)] = max(1, after - column)
				from = range.upperBound
			}
		}
		return found
	}

	/// The screen as it shows now, line by line, for VoiceOver.
	public var shownText: String {
		(top..<(top + rows)).map { cells($0).joined().replacing(/\s+$/, with: "") }.joined(separator: "\n")
	}
}
