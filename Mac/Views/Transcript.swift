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
	@Binding var isAtEnd: Bool
	/// Each change goes to the end.
	let jump: Int
	let openAgent: (String) -> Void
	@Environment(\.accessibilityReduceMotion) private var still

	/// The widest a column of text is still easy to read.
	static let column: CGFloat = 860
	/// The margin beside the column: less where the part is narrow, so that the text keeps its room.
	static func side(for width: CGFloat) -> CGFloat { min(28, max(12, (width * 0.06).rounded())) }

	func makeNSView(context: Context) -> TranscriptView { TranscriptView() }

	func updateNSView(_ view: TranscriptView, context: Context) {
		var environment = context.environment
		environment.reveal = still ? Reveal(run: { _, change in change() }) : Reveal()
		let isAtEnd = $isAtEnd
		view.show(session, in: environment, openAgent: openAgent) { if isAtEnd.wrappedValue != $0 { isAtEnd.wrappedValue = $0 } }
		view.jump(jump)
	}
}

/// The list itself. Each row is a SwiftUI view in a cell, measured once for each width and each change of what it shows.
final class TranscriptView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
	private let table = Table()
	private let sizer = NSHostingController(rootView: AnyView(EmptyView()))
	/// The end's row, there once: what shows is what is measured. A second copy to measure drifted from the one in the
	/// row, whichever way it was made (44 points for 51 in the runs 52812890638 and 52824840004).
	private let tailCell = TailCell()
	/// The table is asking its delegate now: for the witness of what changes it meanwhile.
	private var asked = 0
	private var session: Session?
	private var environment = EnvironmentValues()
	private var openAgent: (String) -> Void = { _ in }
	private var tellsEnd: (Bool) -> Void = { _ in }
	private var items: [Item] = []
	/// Heights by item, for the version and width they were measured at; one measured at another serves for a guess.
	private var heights: [String: (version: Int, width: CGFloat, height: CGFloat)] = [:]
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
	/// Where the sight was last, by the reader or by the list.
	private var seen: CGFloat = 0
	/// Ends the hold a moment after a wheel, a key or the last of a gesture.
	private var rests: Timer?
	/// Whether it follows the end: when it does not, the conversation shows "Live" or "Latest".
	var followsEnd: Bool { isFollowing }
	/// How high what the end's row shows was laid out last, in the row itself: more than the row is cut off.
	private(set) var tailLaidOut: CGFloat = 0
	/// A jump to the end under way: where it began, and when. Each of its frames aims at where the end is then.
	private var glide: (from: CGFloat, start: ContinuousClock.Instant, timer: Timer)?
	private var jumped = 0
	private var isObserving = false
	/// From the session given to the rows in sight measured and laid out.
	private var opening: OSSignpostIntervalState?
	private var loadingOlder: Task<Void, Never>?

	/// What a line of the list is.
	private enum Item {
		case older
		case row(Row)
		case tail(Int)

		var id: String {
			switch self {
			case .older: "older"
			case .row(let row): row.id
			case .tail: "tail"
			}
		}

		/// Changes with what it shows.
		var version: Int {
			switch self {
			case .older: 0
			case .row(let row): row.hashValue
			case .tail(let version): version
			}
		}
	}

	init() {
		super.init(frame: .zero)
		sizer.safeAreaRegions = []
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
		table.postsFrameChangedNotifications = true
		NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: table)
		NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSTableView.columnDidResizeNotification, object: table)
	}

	/// The width a row is laid out at: its column's, which follows the table's when the list lays itself out.
	private var rowWidth: CGFloat { table.tableColumns.first?.width ?? table.bounds.width }

	required init?(coder: NSCoder) { nil }

	func show(_ session: Session, in environment: EnvironmentValues, openAgent: @escaping (String) -> Void, tellsEnd: @escaping (Bool) -> Void) {
		if self.session !== session {
			stopGlide()
			(self.session, items, heights, isFollowing, lifted) = (session, [], [:], true, 0)
			loadingOlder?.cancel()
			opening = signposts.beginInterval("open", "\(session.entries.count) entries kept")
		}
		// Another conversation in the same session (a fork, a resume) has selections and comments of its own, also where
		// its rows are the same: the rows in sight show again with it.
		let isAnotherConversation = environment.selecting !== self.environment.selecting
		(self.environment, self.openAgent, self.tellsEnd) = (environment, openAgent, tellsEnd)
		if isAnotherConversation { showAgain() }
		refresh()
		if !isObserving { observe() }
	}

	/// Each jump goes to the end.
	func jump(_ count: Int) {
		guard count != jumped else { return }
		jumped = count
		follow(true)
		toEnd(animated: true)
	}

	// MARK: What it shows

	/// The session tells of each change: the list follows it once for all that changed at once.
	private func observe() {
		guard let session else { return }
		isObserving = true
		withObservationTracking {
			_ = rows(of: session)
			_ = tail(of: session)
			_ = (session.hasMore, session.isCurrent)
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self else { return }
				self.isObserving = false
				self.refresh()
				self.observe()
			}
		}
	}

	private func rows(of session: Session) -> [Row] { Row.rows(of: session.turns, isWorking: session.status.working == true) }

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
		guard let session else { return }
		let refreshing = signposts.beginInterval("rows")
		defer { signposts.endInterval("rows", refreshing) }
		var next: [Item] = session.hasMore ? [.older] : []
		next += rows(of: session).map(Item.row)
		next.append(.tail(tail(of: session)))
		apply(next)
		fitTailSoon()
		loadOlderInSight()
	}

	/// What changed in place is measured again where it is; anything else is laid out anew. The row at the top of the
	/// sight stays where it is, unless the reader reads the end.
	private func apply(_ next: [Item]) {
		let anchor = holds
		let before = items
		items = next
		if before.map(\.id) == next.map(\.id) {
			let changed = IndexSet(next.indices.filter { before[$0].version != next[$0].version })
			guard !changed.isEmpty else { return }
			for row in changed { showAgain(row) }
			still { table.noteHeightOfRows(withIndexesChanged: changed) }
		} else {
			table.reloadData()
		}
		settle(anchor)
		measureSight(anchor)
		if let opening, !items.isEmpty {
			signposts.endInterval("open", opening, "\(self.items.count) rows")
			self.opening = nil
		}
	}

	/// Every row the table holds takes what it shows anew; the others do when they are made.
	private func showAgain() {
		table.enumerateAvailableRowViews { _, row in if row < items.count { showAgain(row) } }
	}

	private func showAgain(_ row: Int) {
		if case .tail = items[row] { return tailCell.show(content(of: items[row])) }
		(table.view(atColumn: 0, row: row, makeIfNecessary: false) as? Cell)?.show(content(of: items[row]))
	}

	private func content(of item: Item) -> AnyView {
		let shown: AnyView
		switch item {
		case .older: shown = AnyView(ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 8))
		case .row(let row): shown = AnyView(RowView(row: row, context: context))
		case .tail(let version):
			guard let session else { return AnyView(EmptyView()) }
			// Something in it can still change its height later, as a picture that has loaded: it tells the row then.
			shown = AnyView(
				VStack(alignment: .leading, spacing: 13) { LiveTail(session: session, isAtEnd: isFollowing, version: version) }
					.fixedSize(horizontal: false, vertical: true)
					.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] in self?.tailMeasured($0) }
					.id(ObjectIdentifier(session)))
		}
		return AnyView(
			shown
				.frame(maxWidth: Transcript.column, alignment: .leading)
				.padding(.horizontal, Transcript.side(for: rowWidth))
				.frame(maxWidth: .infinity)
				.environment(\.self, environment))
	}

	private var context: RowContext {
		RowContext(
			whole: { [session] in
				guard let session else { throw CancellationError() }
				return try await session.whole($0)
			},
			openAgent: openAgent)
	}

	// MARK: The table

	func numberOfRows(in tableView: NSTableView) -> Int { items.count }

	func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
		asked += 1
		defer { asked -= 1 }
		if case .tail = items[row] {
			showAgain(row)
			return tailCell
		}
		let cell = tableView.makeView(withIdentifier: Cell.name, owner: self) as? Cell ?? Cell()
		cell.show(content(of: items[row]))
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

	/// What the end's row shows was laid out at another height than before.
	private func tailMeasured(_ height: CGFloat) {
		tailLaidOut = ceil(height)
		noteTail("laid out \(tailLaidOut)")
		fitTailSoon()
	}

	/// The end is measured once more when what it shows is laid out: on the next turn, outside any layout of the table or
	/// its rows. Measured as it changes, a view can still tell the height of before, and what it is laid out at then is
	/// told only where that differs from the last time.
	private func fitTailSoon() { DispatchQueue.main.async { [weak self] in self?.fitTail() } }

	private func fitTail() {
		guard let last = items.indices.last, case .tail(let version) = items[last], rowWidth > 1 else { return }
		let height = max(1, ceil(tailCell.size(for: rowWidth).height))
		guard abs(table.rect(ofRow: last).height - height) > 0.5 else { return }
		noteTail("fitted \(height)")
		let anchor = holds
		heights[items[last].id] = (version, rowWidth, height)
		still { table.noteHeightOfRows(withIndexesChanged: [last]) }
		settle(anchor)
	}

	#if DEBUG
		/// What was measured and laid out of the end's row last, for the check that finds it cut off.
		private(set) var tailNotes: [String] = []
		private func noteTail(_ note: String) { tailNotes = tailNotes.suffix(11) + [note] }
	#else
		private func noteTail(_: @autoclosure () -> String) {}
	#endif

	private func measure(_ row: Int) -> CGFloat {
		let item = items[row]
		let width = rowWidth
		let fits: CGSize
		if case .tail = item {
			showAgain(row)
			fits = tailCell.size(for: width)
		} else {
			sizer.rootView = content(of: item)
			fits = sizer.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
		}
		let height = max(1, ceil(fits.height))
		if case .tail = item { noteTail("measured \(height)") }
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
		case .row(.prompt(_, let prompt)): text = prompt.text
		case .row(.text(_, let said)): text = said
		case .row(.thoughts): return 52
		case .row(.work): return Look.shared.detail == .everything ? 200 : 26
		}
		let column = max(120, min(width, Transcript.column) - Transcript.side(for: width) * 2)
		let lines = text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, Int(ceil(CGFloat($1.count) * 8.5 / column))) }
		return CGFloat(lines) * 25 + 12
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
			for row in guessed { _ = measure(row) }
			signposts.endInterval("measure", measuring)
			still { table.noteHeightOfRows(withIndexesChanged: IndexSet(guessed)) }
			settle(anchor)
		}
	}

	private func refineSoon() {
		guard !isRefining else { return }
		isRefining = true
		DispatchQueue.main.async { [weak self] in self?.refine() }
	}

	/// Guessed rows, nearest to the sight first, for 4 ms of each pass, so that a frame is never late; measured under the
	/// anchor: the reader sees nothing move.
	private func refine() {
		isRefining = false
		measureSight(holds)
		let sight = table.rows(in: contentView.bounds)
		let middle = sight.location + sight.length / 2
		let guessed = items.indices.filter { !isMeasured($0) }.sorted { abs($0 - middle) < abs($1 - middle) }
		guard !guessed.isEmpty else { return }
		let anchor = holds
		let measuring = signposts.beginInterval("measure", "beyond sight, \(guessed.count) guessed")
		let start = ContinuousClock.now
		var batch: [Int] = []
		for row in guessed {
			_ = measure(row)
			batch.append(row)
			if ContinuousClock.now - start >= .milliseconds(4) { break }
		}
		signposts.endInterval("measure", measuring, "\(batch.count) rows")
		still { table.noteHeightOfRows(withIndexesChanged: IndexSet(batch)) }
		settle(anchor)
		if guessed.count > batch.count { refineSoon() }
	}

	func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

	/// The list's table. A press that nothing in a row answers comes here: beside the texts, between two rows. What a table
	/// makes of it would keep the drag that follows for itself.
	private final class Table: NSTableView {
		var pressed: (NSEvent) -> Void = { _ in }

		override func mouseDown(with event: NSEvent) { pressed(event) }
	}

	/// The row of the end: one view, which shows what is said now and tells how high that is.
	private final class TailCell: NSView {
		private let host = NSHostingController(rootView: AnyView(EmptyView()))

		init() {
			super.init(frame: .zero)
			host.sizingOptions = []
			host.safeAreaRegions = []
			addSubview(host.view)
		}

		required init?(coder _: NSCoder) { nil }

		func show(_ view: AnyView) { host.rootView = AnyView(AtTop { view }) }
		func size(for width: CGFloat) -> CGSize { host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)) }

		override func layout() {
			super.layout()
			host.view.frame = bounds
		}
	}

	/// Fills the room it is given, with what it holds at the top; asked for its size in endless room, it tells that of what
	/// it holds.
	private struct AtTop: Layout {
		func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
			let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
			guard let height = proposal.height, height < 1_000_000 else { return size }
			return CGSize(width: size.width, height: height)
		}

		func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
			subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
		}
	}

	/// A row of the list: a SwiftUI view, given again whenever what it shows changes.
	private final class Cell: NSView {
		static let name = NSUserInterfaceItemIdentifier("row")
		private let host = NSHostingView(rootView: AnyView(EmptyView()))

		init() {
			super.init(frame: .zero)
			identifier = Self.name
			host.sizingOptions = []
			// A row needs no safe area; asking for it goes up through the table, which lays itself out then, also while
			// it asks its delegate (AppKit's "reentrant operation in its NSTableView delegate").
			host.safeAreaRegions = []
			host.autoresizingMask = [.width, .height]
			addSubview(host)
		}

		required init?(coder: NSCoder) { nil }

		/// At the top of the row: should the row be taller than what it shows for a moment, the text stays where the row
		/// begins.
		func show(_ view: AnyView) { host.rootView = AnyView(view.frame(maxHeight: .infinity, alignment: .top)) }

		override func layout() {
			super.layout()
			host.frame = bounds
		}
	}

	// MARK: Where it is

	/// Near the end: what comes is followed.
	private var isNearEnd: Bool { contentView.bounds.maxY >= table.bounds.height + contentInsets.bottom - 40 }

	/// The row the reader sees begin, and how far below the top of the sight: what holds the place.
	var readerRow: Anchor? { top() }

	/// How far below the top of the sight a row begins.
	func offset(of id: String) -> CGFloat? { items.firstIndex { $0.id == id }.map { table.rect(ofRow: $0).minY - contentView.bounds.minY } }

	/// The row the reader sees begin: the first measured one that begins in sight, or the one that fills it. A row whose
	/// top is out of sight grows above the eye as it wraps anew, and a guessed one as it is measured, so neither holds
	/// the place.
	private func top() -> Anchor? {
		let sight = contentView.bounds
		let rows = table.rows(in: sight)
		guard rows.length > 0, rows.location < items.count else { return nil }
		let begins = (rows.location..<min(NSMaxRange(rows), items.count)).filter { table.rect(ofRow: $0).minY >= sight.minY }
		let row = begins.first(where: isMeasured) ?? begins.first ?? rows.location
		return (items[row].id, table.rect(ofRow: row).minY - sight.minY)
	}

	/// What holds the place while the list changes: nothing where the end is followed, which goes to the end instead.
	private var holds: Anchor? { isFollowing && lifted == 0 ? nil : top() }

	private func settle(_ anchor: Anchor?) {
		guard let anchor else { return isFollowing ? toEnd(animated: false) : () }
		guard let row = items.firstIndex(where: { $0.id == anchor.id }) else { return }
		move(to: table.rect(ofRow: row).minY - anchor.offset)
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
		change()
		NSAnimationContext.endGrouping()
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
		loadOlderInSight()
		guard !isMoving else { return }
		// First whose move it was: the end, still followed, would take the reader back to it.
		if isHeld { readerMoved() }
		measureSight(holds)
	}

	/// The reader takes the list in hand. A wheel and a key do not tell when they are done: a moment without another does.
	private func take(briefly: Bool) {
		stopGlide()
		isHeld = true
		rests?.invalidate()
		if briefly { rest() }
	}

	private func rest() {
		rests?.invalidate()
		let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.letGo() } }
		RunLoop.main.add(timer, forMode: .common)
		rests = timer
	}

	private func letGo() {
		let wasLifted = lifted > 0
		(isHeld, lifted, rests) = (false, 0, nil)
		if isFollowing, wasLifted { toEnd(animated: true) }
	}

	/// The reader moved it, by wheel, trackpad, keys or scroller: away from the end they read on where they are, at the
	/// end they follow it again.
	@objc private func readerMoved() {
		// A glide still under way: the reader did not move, only touched (their own move ends it first).
		guard glide == nil else { return }
		let now = contentView.bounds.minY
		defer { seen = now }
		if isFollowing {
			// What comes makes the way to the end longer too: only how far they went themselves counts.
			lifted = now >= end - 1 ? 0 : max(0, lifted + seen - now)
			if lifted > 40 { follow(false) }
		} else if isNearEnd {
			follow(true)
		}
	}

	private func follow(_ follows: Bool) {
		(isFollowing, lifted) = (follows, 0)
		tellsEnd(follows)
	}

	/// The scroller, or a gesture, begins to move the sight, moves it, and is done.
	@objc private func readerTook() {
		isHeld = true
		rests?.invalidate()
	}

	@objc private func readerDragged() {
		stopGlide()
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
		let anchor = holds
		super.setFrameSize(size)
		settle(anchor)
		measureSight(anchor)
	}

	/// The table got a new width: every row's height is a guess now, those in sight are measured at once, and the row under
	/// the eye stays where it is, as its rows still stand at their old heights here.
	@objc private func resized() {
		witness("the table changed its frame")
		guard rowWidth != width else { return }
		width = rowWidth
		guard !items.isEmpty else { return }
		let anchor = holds
		still { table.noteHeightOfRows(withIndexesChanged: IndexSet(items.indices)) }
		settle(anchor)
		measureSight(anchor)
	}

	// MARK: Earlier pages

	/// The page above loads while its spinner is in sight and the session is current; a call that failed is tried again
	/// a moment later, as long as the spinner is still there.
	private func loadOlderInSight() {
		guard let session, session.isCurrent, loadingOlder == nil, case .older? = items.first, table.rows(in: contentView.bounds).location == 0 else { return }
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
