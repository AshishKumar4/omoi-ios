import AppKit
import OmpKit
import os
import SwiftUI

/// Where the time goes when a conversation opens, step by step, for Instruments' Points of Interest and `log stream`.
private let signposts = OSSignposter(subsystem: "dev.omp-remote.mac", category: .pointsOfInterest)

/// The rows of a conversation, top to bottom, in the Mac's own list: it scrolls with the system's momentum, bounce and
/// scroller, lays out only the rows in sight, keeps the text under the eye where it is when a page comes in above or the
/// window changes its width, and follows the end while the reader is there.
struct Transcript: NSViewRepresentable {
	let session: Session
	/// The conversation, by which its list is kept when another shows: going back to it shows it as it was left.
	let kept: String
	@Binding var isAtEnd: Bool
	/// Each change goes to the end.
	let jump: Int
	let openAgent: (String) -> Void
	/// The widest a column of text is still easy to read.
	static let column: CGFloat = 860
	/// The margin beside the column: less where the part is narrow, so that the text keeps its room.
	static func side(for width: CGFloat) -> CGFloat { min(28, max(12, (width * 0.06).rounded())) }

	func makeNSView(context _: Context) -> TranscriptView { TranscriptView() }

	func updateNSView(_ list: TranscriptView, context: Context) {
		let isAtEnd = $isAtEnd
		list.show(session, kept: kept, in: context.environment, openAgent: openAgent) { if isAtEnd.wrappedValue != $0 { isAtEnd.wrappedValue = $0 } }
		list.jump(jump)
	}

	static func dismantleNSView(_ list: TranscriptView, coordinator _: ()) { list.isAway = true }
}

/// What the list of each conversation was when it last showed: its rows and their numbers, their heights, and where the
/// reader read. Kept while the app runs.
@MainActor private enum Kept {
	struct List {
		var rows: [String: (row: Row, version: Int)]
		var heights: [String: (version: Int, width: CGFloat, height: CGFloat)]
		/// Nil at the end; else the row the reader saw begin, and how far below the top of the sight.
		var place: TranscriptView.Anchor?
	}

	static var lists: [String: List] = [:]
	/// The last number given to a row, of any list: a number stays with one row only.
	static var versions = 0
}

/// The list itself. Each row is a SwiftUI view in a cell, measured once for each width and each change of what it shows.
final class TranscriptView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
	private let table = Table()
	/// Measures the rows that have no view yet. One that has a view is measured by it, so that what shows is what is
	/// measured: a second copy costs as much again, knows nothing of what the reader opened in the row, and drifted from the
	/// end's (44 points for 51 in the runs 52812890638 and 52824840004).
	private let sizer = NSHostingController(rootView: AnyView(EmptyView()))
	/// The end's row, there once.
	private let tailCell = Cell()
	/// The views of rows, in and out of sight, and which request for one was each one's last.
	private var cells: [String: (cell: Cell, asked: Int)] = [:]
	private var asks = 0
	/// Another one with each change of what is around the rows, such as light and dark.
	private var surroundings = 0
	/// The table is asking its delegate now: for the witness of what changes it meanwhile.
	private var asked = 0
	/// The rows from the first that changed let go of their views: see `replace`.
	private var blanks = false
	private var session: Session?
	private var environment = EnvironmentValues()
	private var openAgent: (String) -> Void = { _ in }
	private var tellsEnd: (Bool) -> Void = { _ in }
	private var items: [Item] = []
	/// Heights by item, for the version and width they were measured at; one measured at another serves for a guess.
	private var heights: [String: (version: Int, width: CGFloat, height: CGFloat)] = [:]
	/// What rows not measured yet are taken for: a table given its rows anew asks for all of them.
	private var guesses: [String: (version: Int, width: CGFloat, height: CGFloat)] = [:]
	/// Rows that are guessed are measured soon, a few at a time.
	private var isRefining = false
	/// The list moves itself: who moves it measures what comes into sight, under their own anchor.
	private var isMoving = false
	typealias Anchor = (id: String, offset: CGFloat)
	/// The width the rows are measured for.
	private var width: CGFloat = 0
	/// The reader reads the end: what comes is followed. Only the reader's own scrolling changes it: growth, shrinking,
	/// a new size or a reload never do.
	private var isFollowing = true
	/// The reader has the list in hand: a gesture with what it set going, the scroller, or a wheel a moment ago.
	private var isHeld = false
	/// How far the reader took it up from the end while they hold it: by however little, nothing that comes takes it back
	/// there meanwhile. Let go still near the end, it goes there again.
	private var lifted: CGFloat = 0
	/// The reader's place while the conversation is too short for it.
	private var wished: Anchor?
	/// The row the reader saw begin, and where, when they last moved the list.
	private var place: Anchor?
	/// The row the reader opened or closed something in, where it stood then, until it has its new height.
	private var pressed: Anchor?
	/// Rows that were laid out at another height than the list has for them.
	private var unfit: Set<String> = []
	/// Looks whether a reader the end came to stays there.
	private var stays: Timer?
	/// Where the sight was last, by the reader or by the list.
	private var seen: CGFloat = 0
	/// Ends the hold a moment after a wheel, a key or the last of a gesture.
	private var rests: Timer?
	/// Whose conversation it shows.
	var shows: Session? { session }
	/// Whether it follows the end: when it does not, the conversation shows "Live" or "Latest".
	var followsEnd: Bool { isFollowing }
	/// How high what the end's row shows was laid out last, in the row itself: more than the row is cut off.
	private(set) var tailLaidOut: CGFloat = 0
	/// A jump to the end under way: where it began, and when. Each of its frames aims at where the end is then.
	private var glide: (from: CGFloat, start: ContinuousClock.Instant, timer: Timer)?
	private var jumped = 0
	private var isObserving = false
	/// Out of sight it takes nothing in and moves nothing; back again, it shows all that came since at once.
	fileprivate(set) var isAway = false {
		didSet {
			guard isAway != oldValue else { return }
			guard isAway else {
				if !isObserving, session != nil {
					observe()
					refresh()
				}
				return
			}
			keep()
			stopGlide()
			rests?.invalidate()
			stays?.invalidate()
			(isHeld, lifted, rests, stays) = (false, 0, nil, nil)
		}
	}

	override func viewDidHide() {
		super.viewDidHide()
		isAway = true
	}

	override func viewDidUnhide() {
		super.viewDidUnhide()
		isAway = false
	}
	/// From the session given to the rows in sight measured and laid out.
	private var opening: OSSignpostIntervalState?
	private var loadingOlder: Task<Void, Never>?

	private static let tailID = "tail"

	/// What a line of the list is.
	private enum Item {
		case older
		/// A row, and a number given to it once for what it shows: it changes only when that does.
		case row(Row, version: Int)
		case tail(Int)

		var id: String {
			switch self {
			case .older: "older"
			case .row(let row, _): row.id
			case .tail: TranscriptView.tailID
			}
		}

		var version: Int {
			switch self {
			case .older: 0
			case .row(_, let version): version
			case .tail(let version): version
			}
		}
	}

	/// The rows made last, and what of.
	private var made: (of: ObjectIdentifier, version: Int, isWorking: Bool, rows: [Row])?
	/// The conversation it shows, by which its list is kept.
	private var kept: String?
	/// Rows and their numbers as the list was left, until it shows them again.
	private var remembered: [String: (row: Row, version: Int)] = [:]
	/// Where the reader was when the list was left, until it shows again.
	private var restored: Anchor?
	/// Shown before its width was known: it shows once the list has laid itself out.
	private var waitsForWidth = false

	init() {
		super.init(frame: .zero)
		sizer.safeAreaRegions = []
		table.isAsking = { [weak self] in (self?.asked ?? 0) > 0 }
		table.pressed = { [weak self] event in
			guard let self else { return }
			environment.selecting?.track(event, beside: self)
		}
		let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("rows"))
		column.resizingMask = .autoresizingMask
		table.addTableColumn(column)
		table.headerView = nil
		table.style = .plain
		table.selectionHighlightStyle = .none
		table.backgroundColor = .clear
		table.intercellSpacing = NSSize(width: 0, height: 13)
		table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
		table.focusRingType = .none
		table.dataSource = self
		table.delegate = self
		documentView = table
		(drawsBackground, hasVerticalScroller, hasHorizontalScroller, autohidesScrollers) = (false, true, false, true)
		(verticalLineScroll, verticalPageScroll) = (24, 40)
		automaticallyAdjustsContentInsets = false
		contentInsets = NSEdgeInsets(top: 22, left: 0, bottom: 12, right: 0)
		contentView.postsBoundsChangedNotifications = true
		NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
		// The scroller, dragged by the reader.
		NotificationCenter.default.addObserver(self, selector: #selector(readerTook), name: NSScrollView.willStartLiveScrollNotification, object: self)
		NotificationCenter.default.addObserver(self, selector: #selector(readerDragged), name: NSScrollView.didLiveScrollNotification, object: self)
		NotificationCenter.default.addObserver(self, selector: #selector(readerLet), name: NSScrollView.didEndLiveScrollNotification, object: self)
	}

	/// The width a row is laid out at: its column's, which follows the table's when the list lays itself out.
	private var rowWidth: CGFloat { table.tableColumns.first?.width ?? table.bounds.width }

	required init?(coder: NSCoder) { nil }

	func show(_ session: Session, kept: String, in environment: EnvironmentValues, openAgent: @escaping (String) -> Void, tellsEnd: @escaping (Bool) -> Void) {
		let isAnother = self.session !== session || self.kept != kept
		if isAnother {
			keep()
			stopGlide()
			// As it was left, if it showed before: its rows keep their numbers and heights, and the reader their place.
			let list = Kept.lists[kept]
			(self.session, self.kept, items, heights) = (session, kept, [], list?.heights ?? [:])
			// What the reader opened in the rows of another conversation is not open in this one's.
			cells = cells.filter { !$0.value.cell.isPressed }
			(pressed, unfit) = (nil, [])
			(remembered, restored, isFollowing, lifted) = (list?.rows ?? [:], list?.place, list.map { $0.place == nil } ?? true, 0)
			stays?.invalidate()
			(wished, place, stays) = (nil, nil, nil)
			loadingOlder?.cancel()
			opening = signposts.beginInterval("open", "\(session.entryCount) entries kept")
		}
		// Another conversation in the same session (a fork, a resume) has selections and comments of its own, also where
		// its rows are the same: the rows in sight show again with it.
		// Both are read in each update: SwiftUI tells a view only of what its last update read, and a list that had not read
		// the light kept the dark's colors.
		let (selecting, light) = (environment.selecting, environment.colorScheme)
		let isAnotherConversation = selecting !== self.environment.selecting || light != self.environment.colorScheme
		(self.environment, self.openAgent, self.tellsEnd) = (environment, openAgent, tellsEnd)
		if isAnotherConversation { showAgain() }
		// Its button knows nothing yet of a list shown again where the reader left it; told outside of the update.
		tell()
		// What changes in the session the list takes in by itself, once. Taken in here as well, each word was laid out and
		// handed to Core Animation twice.
		let isUpToDate = isObserving && !isAnother && !isAnotherConversation && !waitsForWidth && !items.isEmpty
		if !isObserving { observe() }
		// Nothing shows before its width is known: rows measured at another one would move once it is. A column that was
		// never laid out says 100.
		guard contentView.bounds.width > 1 else { return waitsForWidth = true }
		if !isUpToDate, !isAway { refresh() }
	}

	/// Each jump goes to the end: it glides there from further up. A reader at the end is there: what the jump brings, as
	/// a message just sent, goes there at once, as all that comes at the end does; a glide showed it a quarter of a second
	/// late (the send in the numbers, 145–195 ms).
	func jump(_ count: Int) {
		guard count != jumped else { return }
		jumped = count
		let isThere = isFollowing && lifted == 0 && glide == nil
		follow(true)
		toEnd(animated: !isThere)
	}

	// MARK: What it shows

	/// The session tells of each change: the list follows it once for all that changed at once.
	private func observe() {
		guard let session else { return }
		isObserving = true
		withObservationTracking {
			_ = (session.turns, session.status.working)
			_ = tail(of: session)
			_ = (session.hasMore, session.isCurrent)
		} onChange: { [weak self] in
			// In the pass of the run loop that brought the change, after it: a task would come a pass, and a frame, later.
			RunLoop.main.perform(inModes: [.common]) {
				MainActor.assumeIsolated {
					guard let self else { return }
					self.isObserving = false
					guard !self.isAway else { return }
					self.refresh()
					self.observe()
				}
			}
		}
	}

	/// Made anew only when the turns changed: with every word of a reply this is asked, and the words are not in them.
	private func rows(of session: Session) -> [Row] {
		let isWorking = session.status.working == true
		if let made, made.of == ObjectIdentifier(session), made.version == session.version, made.isWorking == isWorking { return made.rows }
		let rows = session.rows
		made = (ObjectIdentifier(session), session.version, isWorking, rows)
		return rows
	}

	/// What the end of the list shows now, as a number that changes with it.
	/// All that LiveTail reads: "Thinking" once a tool's result came, the newest notice, and where each waiting message
	/// stands and what can be done with it. One left out showed in run 52818432755: the end's row 14 points high for the
	/// 31 of "Thinking", until its own height told it a turn later.
	private func tail(of session: Session) -> Int {
		var hasher = Hasher()
		hasher.combine(session.reply)
		hasher.combine(session.outbox)
		hasher.combine(session.status.working)
		hasher.combine(session.status.compacting)
		hasher.combine(LiveTail.isWaiting(in: session))
		hasher.combine(session.notices.last?.text)
		hasher.combine(session.notices.last?.isProblem)
		hasher.combine(session.status.waiting)
		hasher.combine(session.status.taken)
		hasher.combine(session.canEditWaiting)
		hasher.combine(session.canRemoveWaiting)
		return hasher.finalize()
	}

	private func refresh() {
		guard let session, !waitsForWidth else { return }
		let refreshing = signposts.beginInterval("rows")
		defer { signposts.endInterval("rows", refreshing) }
		// A row the same as before keeps its number; comparing is cheap where nothing changed, as the values share storage.
		// A list made anew knows the rows it showed when it was left.
		var known = items.isEmpty ? remembered : [:]
		remembered = [:]
		for case .row(let row, let version) in items { known[row.id] = (row, version) }
		var next: [Item] = session.hasMore ? [.older] : []
		for row in rows(of: session) {
			if let same = known[row.id], same.row == row {
				next.append(.row(row, version: same.version))
			} else {
				Kept.versions += 1
				next.append(.row(row, version: Kept.versions))
			}
		}
		next.append(.tail(tail(of: session)))
		apply(next)
		fitSoon(Self.tailID)
		loadOlderInSight()
	}

	/// What changed in place is shown and measured again where it is. Where rows came or went, those before the first that
	/// differs stay as they are, views and all, and from there on each row takes what it shows where a row stands: no row
	/// view changes its row, so none moves. Rows the table took out and put in itself were left at the edges of the sight,
	/// drawn over the others: its row views move then, and one that leaves the sight goes only once that move is done,
	/// which the next heights or move of the sight overtook. A list whose first row is another, as one made anew, is taken
	/// anew whole. The row at the top of the sight stays where it is, unless the reader reads the end.
	private func apply(_ next: [Item]) {
		// A list made anew goes back to where the reader was.
		if let restored, !isFollowing { place = restored }
		let anchor = holds
		restored = nil
		let before = items
		// The rows that stand where they stood, as the same rows.
		let start = zip(before, next).prefix { $0.id == $1.id }.count
		let isSame = start == before.count && start == next.count
		// Those of them that show something else.
		let changed = IndexSet((0..<start).filter { before[$0].version != next[$0].version })
		if isSame, changed.isEmpty { return }
		// The text the reader selected in keeps the keys.
		let holder = (window?.firstResponder as? NSView).flatMap { $0.isDescendant(of: table) ? $0 : nil }
		if isSame {
			items = next
		} else if start == 0 {
			items = next
			byItself {
				table.reloadData()
				// As high as its rows before the sight goes to one of them, or to the end.
				table.tile()
			}
		} else {
			replace(from: start, of: before.count, with: next)
		}
		refit(changed)
		if let holder, holder.window != nil, holder.window === window, window?.firstResponder !== holder { window?.makeFirstResponder(holder) }
		settle(anchor)
		measureSight(anchor)
		followAtEnd()
		if let opening, !items.isEmpty {
			signposts.endInterval("open", opening, "\(self.items.count) rows")
			self.opening = nil
		}
	}

	/// From `start` on, of the `count` rows there were, each row takes what it shows where a row stands, and its height.
	/// First the rows there let go of their views: a row's view can be another of these rows' now, which, given it before
	/// its own turn came, would lose it again then.
	private func replace(from start: Int, of count: Int, with next: [Item]) {
		still {
			blanks = true
			table.reloadData(forRowIndexes: IndexSet(start..<count), columnIndexes: [0])
			blanks = false
			items = next
			table.noteNumberOfRowsChanged()
			table.reloadData(forRowIndexes: IndexSet(start..<next.count), columnIndexes: [0])
			table.noteHeightOfRows(withIndexesChanged: IndexSet(start..<next.count))
			// As high as its rows before the sight goes to one of them, or to the end.
			table.tile()
		}
	}

	/// Rows that stand where they stood and show something else, shown again where they are. Most of what an agent does
	/// changes a row that keeps its height: the table hears only of the others.
	private func refit(_ changed: IndexSet) {
		guard !changed.isEmpty else { return }
		let sight = table.rows(in: contentView.bounds)
		let resized = changed.filteredIndexSet { row in
			guard NSLocationInRange(row, sight) || row == items.count - 1 else {
				showAgain(row)
				return true
			}
			let before = heights[items[row].id]
			let height = measure(row)
			return before.map { $0.width != rowWidth || abs($0.height - height) > 0.5 } ?? true
		}
		if !resized.isEmpty { still { table.noteHeightOfRows(withIndexesChanged: resized) } }
	}

	/// Every row takes what it shows anew: those the table holds now, the others when it asks for them.
	private func showAgain() {
		surroundings += 1
		table.enumerateAvailableRowViews { _, row in if row < items.count { showAgain(row) } }
	}

	private func showAgain(_ row: Int) {
		if case .tail = items[row] { return fill(tailCell, with: items[row]) }
		if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? Cell { fill(cell, with: items[row]) }
	}

	/// Nothing where it shows that already, in the same width and surroundings.
	private func fill(_ cell: Cell, with item: Item) {
		cell.show(Cell.Shown(of: session.map { ObjectIdentifier($0) }, id: item.id, version: item.version, width: rowWidth, surroundings: surroundings)) { content(of: item) }
	}

	/// The view of a row: its own, as long as it has one. A new one takes that of a row the table has let go of the longest
	/// ago, once there are enough; never one the reader opened something in, which is kept in the view.
	private func cell(of item: Item) -> Cell {
		if case .tail = item { return tailCell }
		let id = item.id
		asks += 1
		if let known = cells[id] {
			cells[id] = (known.cell, asks)
			return known.cell
		}
		let spare = cells.count < 48 ? nil : cells.filter { !$0.value.cell.isPressed && table.row(for: $0.value.cell) < 0 }.min { $0.value.asked < $1.value.asked }
		if let spare { cells[spare.key] = nil }
		let cell = spare?.value.cell ?? Cell()
		cells[id] = (cell, asks)
		return cell
	}

	private func content(of item: Item) -> AnyView {
		let shown: AnyView
		switch item {
		case .older: shown = AnyView(ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 8))
		case .row(let row, _): shown = AnyView(RowView(row: row, context: context))
		case .tail(let version):
			guard let session else { return AnyView(EmptyView()) }
			shown = AnyView(LiveTail(session: session, isAtEnd: isFollowing, version: version).id(ObjectIdentifier(session)))
		}
		// Something in it can still change its height later, as what the reader opens or a picture that has loaded: it tells
		// the list then.
		var surroundings = environment
		surroundings.reveal = Reveal(row: item.id) { [weak self] row, change in
			guard let self, let row else { return change() }
			open(row, change)
		}
		return AnyView(
			shown
				.frame(maxWidth: Transcript.column, alignment: .leading)
				.fixedSize(horizontal: false, vertical: true)
				.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self, id = item.id] in self?.laidOut(id, $0) }
				.padding(.horizontal, Transcript.side(for: rowWidth))
				.frame(maxWidth: .infinity)
				.environment(\.self, surroundings))
	}

	private var context: RowContext {
		RowContext(
			whole: { [session] in
				guard let session else { throw CancellationError() }
				return try await session.whole($0)
			},
			unfold: { [session] in
				guard let session else { throw CancellationError() }
				try await session.unfold($0)
			},
			openAgent: openAgent)
	}

	// MARK: The table

	func numberOfRows(in tableView: NSTableView) -> Int { items.count }

	func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
		// A row that lets go of its view, as the rows after a change take theirs.
		if blanks { return NSView() }
		asked += 1
		defer { asked -= 1 }
		let cell = cell(of: items[row])
		fill(cell, with: items[row])
		return cell
	}

	/// Rows are measured where the reader is: in sight at once, the others a few at a time; until then a row's height is
	/// guessed. The end is always measured.
	func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
		asked += 1
		defer { asked -= 1 }
		let item = items[row]
		if let known = heights[item.id], known.version == item.version, known.width == rowWidth { return known.height }
		if case .tail = item { return measure(row) }
		refineSoon()
		return guess(item, width: rowWidth)
	}

	/// What a row shows was laid out at another height than before.
	private func laidOut(_ id: String, _ height: CGFloat) {
		let height = max(1, ceil(height))
		if id == Self.tailID {
			tailLaidOut = height
			noteTail("laid out \(height)")
		} else if let known = heights[id], known.width != rowWidth || abs(known.height - height) <= 0.5 { return }
		fitSoon(id)
	}

	/// A row is measured once more when what it shows is laid out: on the next turn, outside any layout of the table or its
	/// rows. Measured as it changes, a view can still tell the height of before, and what it is laid out at then is told
	/// only where that differs from the last time.
	private func fitSoon(_ id: String) {
		guard unfit.insert(id).inserted, unfit.count == 1 else { return }
		DispatchQueue.main.async { [weak self] in self?.fit() }
	}

	private func fit() {
		let rows = IndexSet(items.indices.filter { unfit.contains(items[$0].id) })
		let opened = pressed.flatMap { unfit.contains($0.id) ? $0 : nil }
		unfit = []
		guard rowWidth > 1 else { return }
		let anchor = opened ?? holds
		let changed = rows.filteredIndexSet { row in
			// A row's place has the space between two rows in it.
			let stands = table.rect(ofRow: row).height - table.intercellSpacing.height
			return abs(measure(row) - stands) > 0.5
		}
		guard !changed.isEmpty else { return }
		if opened != nil { (pressed, place) = (nil, nil) }
		still { table.noteHeightOfRows(withIndexesChanged: changed) }
		settle(anchor)
		measureSight(anchor)
		// What the reader opened at the end took it out of sight: they read there now.
		if opened != nil, isFollowing, !isNearEnd { follow(false) } else { followAtEnd() }
	}

	/// The reader opens or closes a part of a row: the row stays where they pressed it, and what is below makes room.
	private func open(_ id: String, _ change: () -> Void) {
		pressed = offset(of: id).map { (id, $0) }
		(id == Self.tailID ? tailCell : cells[id]?.cell)?.isPressed = true
		change()
		fitSoon(id)
	}

	#if DEBUG
		/// What was measured and laid out of the end's row last, for the check that finds it cut off.
		private(set) var tailNotes: [String] = []
		private func noteTail(_ note: String) { tailNotes = tailNotes.suffix(11) + [note] }
		/// Where the list put the sight last, and by which row, for the check that finds the reader's row moved.
		private(set) var placeNotes: [String] = []
		private func notePlace(_ note: String) { placeNotes = placeNotes.suffix(15) + [note] }
	#else
		private func noteTail(_: @autoclosure () -> String) {}
		private func notePlace(_: @autoclosure () -> String) {}
	#endif

	/// - Parameter isInSight: it shows next, so it gets its view here.
	private func measure(_ row: Int, isInSight: Bool = false) -> CGFloat {
		let item = items[row]
		let width = rowWidth
		let height: CGFloat
		if isInSight || item.id == Self.tailID || cells[item.id] != nil {
			let cell = cell(of: item)
			fill(cell, with: item)
			height = cell.height(for: width)
		} else {
			sizer.rootView = content(of: item)
			height = max(1, ceil(sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height))
		}
		if item.id == Self.tailID { noteTail("measured \(height)") }
		heights[item.id] = (item.version, width, height)
		return height
	}

	private func isMeasured(_ row: Int) -> Bool {
		guard let known = heights[items[row].id] else { return false }
		return known.version == items[row].version && known.width == rowWidth
	}

	/// What a row is likely to take: its height at another width, by the share of the width, or else by its text.
	private func guess(_ item: Item, width: CGFloat) -> CGFloat {
		if let known = heights[item.id], known.width > 0 { return known.height * min(2, max(0.5, known.width / max(width, 1))) }
		let text: String
		switch item {
		case .older: return 32
		case .tail: return 40
		case .row(.prompt(_, let prompt), _): text = prompt.text
		case .row(.text(_, let said), _): text = said
		case .row(.thoughts, _): return 52
		case .row(.work, _): return Look.shared.detail == .everything ? 200 : 26
		}
		if let made = guesses[item.id], made.version == item.version, made.width == width { return made.height }
		let column = max(120, min(width, Transcript.column) - Transcript.side(for: width) * 2)
		let lines = text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, Int(ceil(CGFloat($1.count) * 8.5 / column))) }
		let height = CGFloat(lines) * 25 + 12
		guesses[item.id] = (item.version, width, height)
		return height
	}

	/// The rows in sight are measured before they are drawn, under the anchor from before the change: one taken from
	/// guessed heights could be a row above the reader's that grows once it is measured. The sight can move as they get
	/// their heights, so twice.
	private func measureSight(_ anchor: Anchor?) {
		for _ in 0..<2 {
			let rows = table.rows(in: contentView.bounds)
			let guessed = (rows.location..<NSMaxRange(rows)).filter { $0 < items.count && !isMeasured($0) }
			guard !guessed.isEmpty else { return }
			let measuring = signposts.beginInterval("measure", "\(guessed.count) rows in sight")
			for row in guessed { _ = measure(row, isInSight: true) }
			signposts.endInterval("measure", measuring)
			still { table.noteHeightOfRows(withIndexesChanged: IndexSet(guessed)) }
			settle(anchor)
		}
	}

	private func refineSoon() {
		guard !isRefining else { return }
		isRefining = true
		// While the reader scrolls, a frame comes between two passes.
		DispatchQueue.main.asyncAfter(deadline: .now() + (isHeld ? 1.0 / 60 : 0)) { [weak self] in MainActor.assumeIsolated { self?.refine() } }
	}

	/// Guessed rows, nearest to the sight first and above it before below, for 4 ms of each pass, so that a frame is never
	/// late; measured under the anchor: the reader sees nothing move.
	private func refine() {
		isRefining = false
		measureSight(holds)
		let sight = table.rows(in: contentView.bounds)
		guard sight.length > 0 else { return }
		let measuring = signposts.beginInterval("measure", "beyond sight")
		let start = ContinuousClock.now
		var (above, below) = (sight.location - 1, NSMaxRange(sight))
		var batch = IndexSet()
		while above >= 0 || below < items.count, ContinuousClock.now - start < .milliseconds(4) {
			let isAbove = above >= 0 && (below >= items.count || sight.location - above <= below - NSMaxRange(sight) + 1)
			let row = isAbove ? above : below
			if isAbove { above -= 1 } else { below += 1 }
			guard !isMeasured(row) else { continue }
			_ = measure(row)
			batch.insert(row)
		}
		signposts.endInterval("measure", measuring, "\(batch.count) rows")
		if !batch.isEmpty {
			let anchor = holds
			still { table.noteHeightOfRows(withIndexesChanged: batch) }
			settle(anchor)
		}
		if above >= 0 || below < items.count { refineSoon() }
	}

	func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

	/// Fills the room it is given, with what it holds at the top; asked for its size in endless room, it tells that of what
	/// it holds.
	private struct AtTop: Layout {
		func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
			// The room is known: what it holds is measured once, where it is placed.
			if let width = proposal.width, let height = proposal.height, height < 1_000_000 { return CGSize(width: width, height: height) }
			return subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
		}

		func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
			subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
		}
	}

	/// A row of the list: a SwiftUI view, given again whenever what it shows changes. It has no identifier: the table would
	/// give it to any row.
	private final class Cell: NSView {
		struct Shown: Equatable {
			let of: ObjectIdentifier?
			let id: String
			let version: Int
			let width: CGFloat
			let surroundings: Int
		}

		private var shown: Shown?
		/// The reader opened or closed something in it.
		var isPressed = false
		private let host = NSHostingController(rootView: AnyView(EmptyView()))

		init() {
			super.init(frame: .zero)
			host.sizingOptions = []
			// A row needs no safe area; asking for it goes up through the table, which lays itself out then, also while
			// it asks its delegate (AppKit's "reentrant operation in its NSTableView delegate").
			host.safeAreaRegions = []
			host.view.autoresizingMask = [.width, .height]
			addSubview(host.view)
		}

		required init?(coder: NSCoder) { nil }

		/// At the top of the row: should the row be taller than what it shows for a moment, the text stays where the row
		/// begins.
		func show(_ next: Shown, _ view: () -> AnyView) {
			guard next != shown else { return }
			shown = next
			host.rootView = AnyView(AtTop { view() })
		}

		func height(for width: CGFloat) -> CGFloat { max(1, ceil(host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height)) }

		override func layout() {
			super.layout()
			host.view.frame = bounds
		}
	}

	/// The list's table. It tells while it tiles or lays itself out, so that the list's answer to what that moves waits
	/// until it is done. In a Debug build it also says once, with the stack, what lays it out or changes it while it asks
	/// its delegate or lays itself out.
	private final class Table: NSTableView {
		var isAsking: () -> Bool = { false }
		/// A press that nothing in a row answers comes here: beside the texts, between two rows. What a table makes of it
		/// would keep the drag that follows for itself.
		var pressed: (NSEvent) -> Void = { _ in }
		/// It tiles or lays itself out now.
		private(set) var busy = 0

		override func mouseDown(with event: NSEvent) { pressed(event) }

		override func tile() {
			witness("tile")
			busy += 1
			defer { busy -= 1 }
			super.tile()
		}

		override func layout() {
			witness("layout")
			busy += 1
			defer { busy -= 1 }
			super.layout()
		}

		#if DEBUG
			private static var isWitnessed = false

			private func witness(_ what: String, whileBusy: Bool = false) {
				guard isAsking() || (whileBusy && busy > 0), !Self.isWitnessed else { return }
				Self.isWitnessed = true
				print("transcript table: \(what) while it \(isAsking() ? "asks its delegate" : "lays itself out")\n" + Thread.callStackSymbols.prefix(48).joined(separator: "\n"))
			}

			override func setFrameSize(_ size: NSSize) {
				witness("a new size")
				super.setFrameSize(size)
			}

			override func noteHeightOfRows(withIndexesChanged indexes: IndexSet) {
				witness("heights noted", whileBusy: true)
				super.noteHeightOfRows(withIndexesChanged: indexes)
			}

			override func reloadData() {
				witness("reload", whileBusy: true)
				super.reloadData()
			}

			override func reloadData(forRowIndexes rowIndexes: IndexSet, columnIndexes: IndexSet) {
				witness("rows reloaded", whileBusy: true)
				super.reloadData(forRowIndexes: rowIndexes, columnIndexes: columnIndexes)
			}

			override func noteNumberOfRowsChanged() {
				witness("rows counted anew", whileBusy: true)
				super.noteNumberOfRowsChanged()
			}
		#else
			private func witness(_ what: String) {}
		#endif
	}

	// MARK: Where it is

	/// Near the end: what comes is followed.
	private var isNearEnd: Bool { contentView.bounds.maxY >= table.bounds.height + contentInsets.bottom - 40 }

	/// The row the reader sees begin, and how far below the top of the sight: what holds the place.
	var readerRow: Anchor? { top() }

	/// What the table shows that is not one view for each row, where the row stands and as high as it is: rows drawn over
	/// each other. For the checks.
	var piled: [String] {
		var seen: Set<Int> = []
		return table.subviews.compactMap { view in
			guard view is NSTableRowView, !view.isHidden else { return nil }
			let row = table.row(for: view)
			guard row >= 0, row < items.count else { return "a view of no row at \(Int(view.frame.minY)), \(Int(view.frame.height)) high" }
			guard seen.insert(row).inserted else { return "row \(row) has two views" }
			let place = table.rect(ofRow: row)
			if abs(place.minY - view.frame.minY) > 1 || abs(place.height - view.frame.height) > 1 { return "row \(row) is drawn at \(Int(view.frame.minY)), \(Int(view.frame.height)) high, and stands at \(Int(place.minY)), \(Int(place.height)) high" }
			guard place.intersects(contentView.bounds) else { return nil }
			if !isMeasured(row) { return "row \(row) in sight has a guessed height" }
			let (needs, has) = (cell(of: items[row]).height(for: rowWidth), place.height - table.intercellSpacing.height)
			if needs > has + 1 { return "row \(row) shows \(Int(needs)) points in \(Int(has))" }
			return nil
		}
	}

	/// How far below the top of the sight a row begins.
	func offset(of id: String) -> CGFloat? { items.firstIndex { $0.id == id }.map { table.rect(ofRow: $0).minY - contentView.bounds.minY } }

	/// The row the reader sees begin: the first measured one that begins in sight, or the one that fills it. A row whose
	/// top is out of sight grows above the eye as it wraps anew, and a guessed one as it is measured, so neither holds
	/// the place. Nor does the spinner above the first row: the page it stands for comes in below it, and a reader held
	/// at the spinner was at the top again, which asked for the next page, and so on to the beginning.
	private func top() -> Anchor? {
		let sight = contentView.bounds
		let rows = table.rows(in: sight)
		guard rows.length > 0, rows.location < items.count else { return nil }
		var first = rows.location
		if case .older = items[first] { first += 1 }
		guard first < items.count else { return nil }
		let begins = (first..<max(first, min(NSMaxRange(rows), items.count))).filter { table.rect(ofRow: $0).minY >= sight.minY }
		var row = begins.first(where: isMeasured) ?? begins.first ?? first
		// Reading in the reply being written, which fills the sight: once it is written it is rows of its own, where it
		// stood. The row above it stays, and holds the place.
		if case .tail = items[row], row > 0, table.rect(ofRow: row).minY < sight.minY, case .row = items[row - 1] { row -= 1 }
		return (items[row].id, table.rect(ofRow: row).minY - sight.minY)
	}

	/// What holds the place while the list changes: nothing where the end is followed, which goes to the end instead. It is
	/// where the reader put the list, until they move it: read anew at each change, what each one rounds would add up.
	private var holds: Anchor? {
		guard !isFollowing || lifted > 0 else { return nil }
		if let wished { return wished }
		if place == nil { place = top() }
		return place
	}

	private func settle(_ anchor: Anchor?) {
		guard let anchor else { return isFollowing ? toEnd(animated: false) : () }
		guard let row = items.firstIndex(where: { $0.id == anchor.id }) else { return (wished, place) = (nil, nil) }
		let goal = table.rect(ofRow: row).minY - anchor.offset
		// What was below the reader can go for a moment, as a reply does before its entry comes or as it begins anew: there
		// is no room for their place then, and they get it back with the room.
		// By the rows, not the table's own height, which it learns later.
		let last = max(-contentInsets.top, table.rect(ofRow: items.count - 1).maxY + contentInsets.bottom - contentView.bounds.height)
		wished = !isFollowing && goal > last + 1 ? anchor : nil
		move(to: min(goal, last))
		notePlace("settled \(anchor.id) at \(anchor.offset) by \(place?.id == anchor.id ? "its place" : wished?.id == anchor.id ? "its wish" : "the top"): \(goal) of \(last), at \(contentView.bounds.minY), width \(rowWidth)")
	}

	/// Where the sight is at the end.
	private var end: CGFloat { max(-contentInsets.top, table.bounds.height + contentInsets.bottom - contentView.bounds.height) }

	/// At the end means pinned: growth goes there at once, never animated. A jump glides there in a quarter of a second,
	/// each frame to where the end is then, not where it was when the jump began; growth meanwhile is the glide's.
	private func toEnd(animated: Bool) {
		table.layoutSubtreeIfNeeded()
		if animated, !environment.accessibilityReduceMotion {
			stopGlide()
			let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.glideOn() } }
			RunLoop.main.add(timer, forMode: .common)
			glide = (contentView.bounds.minY, .now, timer)
		} else if glide == nil {
			move(to: end)
		}
	}

	private func glideOn() {
		guard let glide else { return }
		let done = min(1, (ContinuousClock.now - glide.start) / .milliseconds(250))
		table.layoutSubtreeIfNeeded()
		move(to: glide.from + (end - glide.from) * (1 - pow(1 - done, 3)))
		if done >= 1 { stopGlide() }
	}

	/// The glide ends: it reached the end, or the reader moved, or another session shows.
	private func stopGlide() {
		glide?.timer.invalidate()
		glide = nil
	}

	/// A table moves its rows to their new heights; here they are there at once.
	private func still(_ change: () -> Void) {
		witness("heights noted")
		NSAnimationContext.beginGrouping()
		NSAnimationContext.current.duration = 0
		byItself(change)
		NSAnimationContext.endGrouping()
	}

	/// Changes of the list or its room, which can move the sight, as where it gets shorter than the reader was far down:
	/// no move of the reader's, also with their hand on it.
	private func byItself(_ change: () -> Void) {
		let was = isMoving
		isMoving = true
		change()
		isMoving = was
		seen = contentView.bounds.minY
	}

	private func move(to y: CGFloat) {
		witness("the list moved itself")
		isMoving = true
		defer { isMoving = false }
		contentView.scroll(to: NSPoint(x: 0, y: y))
		reflectScrolledClipView(contentView)
		seen = contentView.bounds.minY
	}

	/// The sight moved, by the reader or by the list: an earlier page may be in sight now.
	#if DEBUG
		/// Once, where the table or its sight changes while the table asks its delegate: AppKit only warns that it
		/// happened ("reentrant operation in its NSTableView delegate"), not where.
		private static var isWitnessed = false

		private func witness(_ what: String) {
			guard asked > 0, !Self.isWitnessed else { return }
			Self.isWitnessed = true
			print("transcript: \(what) while the table asks its delegate\n" + Thread.callStackSymbols.prefix(40).joined(separator: "\n"))
		}
	#else
		private func witness(_ what: String) {}
	#endif

	@objc private func scrolled() {
		witness("the sight moved")
		notePlace("moved to \(contentView.bounds.minY)\(table.busy > 0 ? " by the table" : isMoving ? " by the list" : isHeld ? " by the reader" : ""), its place \(place.map { "\($0.id) at \($0.offset)" } ?? "none")")
		loadOlderInSight()
		// Moved by the table as it tiles: the rows that came into sight are measured once it is done, in the list's layout.
		if table.busy > 0 { return needsLayout = true }
		guard !isMoving else { return }
		// First whose move it was: the end, still followed, would take the reader back to it.
		// Moved otherwise, as by a selection dragged past the edge: the reader reads on there.
		if isHeld { readerMoved() } else { (seen, place) = (contentView.bounds.minY, nil) }
		measureSight(holds)
		followAtEnd()
	}

	/// Who is at the end reads what comes, however they came there: a conversation that got shorter, or more room for it,
	/// brings the end to a reader who had left it. Only once it stays there: what went can come back in the next frame,
	/// and the reader reads on in it. A hand on the list says itself where it goes.
	private func followAtEnd(now: Bool = false) {
		guard !isFollowing, !isHeld, glide == nil, !items.isEmpty, isNearEnd else {
			// Not all the while: the next time counts from its own beginning.
			stays?.invalidate()
			return stays = nil
		}
		if now { return follow(true) }
		guard stays == nil else { return }
		let timer = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.stays = nil
				self?.followAtEnd(now: true)
			}
		}
		RunLoop.main.add(timer, forMode: .common)
		stays = timer
	}

	/// The reader takes the list in hand. A wheel and a key do not tell when they are done: a moment without another does.
	private func take(briefly: Bool) {
		stopGlide()
		isHeld = true
		// The end of a gesture can go to another view: a hand that does nothing for a while is none.
		rest(after: briefly ? 0.3 : 2)
	}

	private func rest(after seconds: TimeInterval = 0.3) {
		rests?.invalidate()
		let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.letGo() } }
		RunLoop.main.add(timer, forMode: .common)
		rests = timer
	}

	private func letGo() {
		// The scroller, held still.
		if NSEvent.pressedMouseButtons != 0 { return rest() }
		let wasLifted = lifted > 0
		(isHeld, lifted, rests) = (false, 0, nil)
		if isFollowing, wasLifted { toEnd(animated: true) }
		followAtEnd(now: true)
	}

	/// The reader moved it, by wheel, trackpad, keys or scroller: away from the end they read on where they are, at the
	/// end they follow it again.
	@objc private func readerMoved() {
		// A glide still under way: the reader did not move, only touched (their own move ends it first).
		guard glide == nil else { return }
		let now = contentView.bounds.minY
		defer { seen = now }
		if abs(now - seen) > 0.5 { (wished, place, pressed) = (nil, nil, nil) }
		if isFollowing {
			// What comes makes the way to the end longer too: only how far they went themselves counts.
			lifted = now >= end - 1 ? 0 : max(0, lifted + seen - now)
			if lifted > 40 { follow(false) }
		} else if isNearEnd {
			follow(true)
		}
	}

	private func follow(_ follows: Bool) {
		(isFollowing, lifted, wished, place) = (follows, 0, nil, nil)
		tell()
	}

	/// Outside of the layout or update that brought it about: what hears it is drawn anew.
	private func tell() { DispatchQueue.main.async { [weak self] in self.map { $0.tellsEnd($0.isFollowing) } } }

	/// The scroller, or a gesture, begins to move the sight, moves it, and is done.
	@objc private func readerTook() {
		seen = contentView.bounds.minY
		isHeld = true
		rest(after: 2)
	}

	@objc private func readerDragged() {
		stopGlide()
		if isHeld { rest(after: 2) }
		readerMoved()
	}

	@objc private func readerLet() { rest() }

	override func scrollWheel(with event: NSEvent) {
		// The reader's own move goes from where the sight is now; a resting hand moves nothing.
		let isTouched = !event.phase.isDisjoint(with: [.mayBegin, .began, .stationary, .changed])
		if event.scrollingDeltaY != 0 { take(briefly: !isTouched) } else if isHeld, !isTouched { rest() }
		super.scrollWheel(with: event)
		readerMoved()
	}

	// The keys move it as a document: NSScrollView itself answers none of these, they come to it from the responder chain.
	override func scrollPageUp(_ sender: Any?) { keyScroll(by: -page) }
	override func scrollPageDown(_ sender: Any?) { keyScroll(by: page) }
	override func pageUp(_ sender: Any?) { keyScroll(by: -page) }
	override func pageDown(_ sender: Any?) { keyScroll(by: page) }
	override func scrollLineUp(_ sender: Any?) { keyScroll(by: -verticalLineScroll) }
	override func scrollLineDown(_ sender: Any?) { keyScroll(by: verticalLineScroll) }
	override func scrollToBeginningOfDocument(_ sender: Any?) { keyScroll(by: -.greatestFiniteMagnitude) }
	override func scrollToEndOfDocument(_ sender: Any?) { keyScroll(by: .greatestFiniteMagnitude) }

	/// A page keeps a little of the one before in sight.
	private var page: CGFloat { contentView.bounds.height - verticalPageScroll }

	private func keyScroll(by distance: CGFloat) {
		take(briefly: true)
		let from = contentView.bounds.minY
		move(to: min(end, max(-contentInsets.top, from + distance)))
		seen = from
		readerMoved()
		measureSight(holds)
	}

	/// Who follows the end goes on following it when the list gets less room, and the row under the eye stays where it is.
	override func setFrameSize(_ size: NSSize) {
		// One put back in place has no room for a moment: it stays laid out as it was.
		if size.width < 1, !items.isEmpty { return }
		let anchor = holds
		notePlace("sized \(size.width)x\(size.height), reader's row \(top().map { "\($0.id) at \($0.offset)" } ?? "none"), held by \(anchor.map { "\($0.id) at \($0.offset)" } ?? "the end")")
		byItself { super.setFrameSize(size) }
		// The list of a conversation just opened learns its width here, before anything is drawn: its first frame shows it.
		// The table itself would learn it as it lays itself out, a frame later.
		if waitsForWidth, contentView.bounds.width > 1 {
			table.setFrameSize(NSSize(width: contentView.bounds.width, height: table.frame.height))
			table.sizeLastColumnToFit()
			width = rowWidth
			return showNow()
		}
		settle(anchor)
		measureSight(anchor)
		followAtEnd()
	}

	private func showNow() {
		guard contentView.bounds.width > 1 else { return }
		waitsForWidth = false
		refresh()
	}

	/// The table got a new width: every row's height is a guess now, those in sight are measured at once, and the row under
	/// the eye stays where it is, as its rows still stand at their old heights here.
	/// A new width is seen here, once the table has laid itself out for it: its frame's notification came from within its
	/// own tile, where the list's new heights made AppKit warn of a reentrant operation.
	override func layout() {
		super.layout()
		resized()
		if waitsForWidth { showNow() }
		measureSight(holds)
	}

	/// The list as it is now, for when this conversation shows again.
	func keep() {
		guard let kept, !items.isEmpty else { return }
		var rows: [String: (row: Row, version: Int)] = [:]
		for case .row(let row, let version) in items { rows[row.id] = (row, version) }
		Kept.lists[kept] = Kept.List(rows: rows, heights: heights, place: holds)
	}

	private func resized() {
		witness("the table changed its frame")
		guard rowWidth != width else { return }
		width = rowWidth
		guard !items.isEmpty else { return }
		let anchor = holds
		notePlace("rows \(rowWidth) wide, held by \(anchor.map { "\($0.id) at \($0.offset)" } ?? "the end")")
		still { table.noteHeightOfRows(withIndexesChanged: IndexSet(items.indices)) }
		settle(anchor)
		measureSight(anchor)
	}

	// MARK: Earlier pages

	/// The page above loads before the reader comes to its spinner, three screens away: its rows are measured by the time
	/// they come into sight. Only while the session is current; a call that failed is tried again a moment later, as long
	/// as the reader is still there.
	private func loadOlderInSight() {
		guard let session, session.isCurrent, loadingOlder == nil, case .older? = items.first, contentView.bounds.minY < 3 * contentView.bounds.height else { return }
		loadingOlder = Task { [weak self] in
			do {
				try await session.loadOlder()
			} catch is CancellationError {
			} catch {
				try? await Task.sleep(for: .seconds(2))
			}
			guard let self else { return }
			self.loadingOlder = nil
			if !Task.isCancelled { self.loadOlderInSight() }
		}
	}
}
