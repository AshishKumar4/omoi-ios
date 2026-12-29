import OmpKit
import SwiftUI

/// A conversation, laid out from its newest row upward.
///
/// A lazy list only guesses how tall the rows are that it has not drawn, so one that starts at its far end can land in
/// a hole between them. This one is upside down, and each row in it is too: its near end is the newest row, which is
/// where it opens and where it stays while that row grows.
///
/// Once the reader leaves the end, nothing on screen moves by itself. What comes after that is kept together in the last
/// cell, which holds its height and lets the rest run out of sight below; the list takes it in while the reader rests.
struct Timeline<Tail: View>: View {
	let rows: [Row]
	let context: RowContext
	/// Kept clear for what lies over the ends.
	let top: CGFloat
	let bottom: CGFloat
	let hasMore: Bool
	var loadOlder: () async -> Void = {}
	/// The end is in sight.
	@Binding var isAtEnd: Bool
	/// Each change goes to the end.
	let jump: Int
	/// What is not a row yet, below the newest one.
	@ViewBuilder let tail: Tail
	@State private var position = ScrollPosition()
	/// Set while the reader is away from the end.
	@State private var hold: Hold?
	@State private var place = Place()
	/// The reader opens or closes something.
	@State private var isRevealing = 0
	@State private var isLoading = false

	private struct Hold {
		/// The newest row when the reader left; later ones go in the last cell.
		var row: String?
		/// The height the last cell takes in the list.
		var height: CGFloat
	}

	/// Where the list is. It changes with every frame of a scroll, so no view depends on it.
	private final class Place {
		var offset: CGFloat = 0
		/// The height that all of the last cell needs.
		var tail: CGFloat = 0
		/// The row the reader opened something in last, and where the page and its upper edge were.
		var opened: String?
		var start: (offset: CGFloat, top: CGFloat)?
		var isStill = true
	}

	/// Where a row is among the others, whatever the scroll.
	private nonisolated struct Spot: Equatable, Sendable {
		var top: CGFloat
		var height: CGFloat
	}

	private static var gap: CGFloat { 13 }
	private nonisolated static var space: NamedCoordinateSpace { .named("rows") }

	var body: some View {
		let end = hold.flatMap { hold in rows.lastIndex { $0.id == hold.row } }.map { $0 + 1 } ?? rows.endIndex
		ScrollView {
			LazyVStack(spacing: Self.gap) {
				Color.clear.frame(height: bottom)
				VStack(alignment: .leading, spacing: Self.gap) {
					ForEach(rows[end...]) { RowView(row: $0, context: context) }
					tail
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.fixedSize(horizontal: false, vertical: true)
				.onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
					place.tail = height
					if let hold, place.isStill, height - hold.height > 300 { takeIn() }
				}
				.frame(height: hold?.height, alignment: .top)
				.upright()
				ForEach(rows[..<end].reversed()) { row in
					RowView(row: row, context: context)
						.environment(\.reveal, Reveal(row: row.id, run: open))
						.frame(maxWidth: .infinity, alignment: .leading)
						.onGeometryChange(for: Spot.self) { @Sendable in Spot(top: $0.frame(in: Self.space).maxY, height: $0.size.height) } action: { moved(row.id, from: $0, to: $1) }
						.upright()
				}
				if hasMore { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12).onAppear(perform: load).id(rows.first?.id) }
				Color.clear.frame(height: top)
			}
			.coordinateSpace(Self.space)
			.padding(.horizontal, Stage.side)
		}
		.scrollPosition($position)
		.environment(\.reveal, Reveal(run: open))
		.onScrollGeometryChange(for: CGFloat.self) { @Sendable in $0.contentOffset.y } action: { _, offset in scrolled(to: offset) }
		.onScrollPhaseChange { _, phase in
			place.isStill = phase == .idle
			if place.isStill { takeIn() }
		}
		.onChange(of: jump) { goToEnd() }
		.scrollDismissesKeyboard(.interactively)
		.scrollIndicators(.hidden)
		.scaleEffect(y: -1)
	}

	private func scrolled(to offset: CGFloat) {
		place.offset = offset
		if let hold {
			if offset < 60, place.tail - hold.height < 1, isRevealing == 0 { goToEnd() }
		} else if offset >= 60 {
			hold = Hold(row: rows.last?.id, height: place.tail)
			isAtEnd = false
		}
	}

	private func open(_ row: String?, _ change: @escaping () -> Void) {
		(place.opened, place.start) = (row, nil)
		isRevealing += 1
		withAnimation(.reveal, completionCriteria: .removed) { change() } completion: {
			isRevealing -= 1
			takeIn()
		}
	}

	/// What is opened makes room below itself, also when more of it arrives later: the upper edge of its row stays. A row
	/// that opens tells of every step on the way, and the page takes each with it.
	private func moved(_ row: String, from old: Spot, to new: Spot) {
		guard row == place.opened else { return }
		if isRevealing > 0 {
			let start = place.start ?? (place.offset, old.top)
			place.start = start
			go(to: start.offset + new.top - start.top)
		} else if new.height != old.height { go(to: place.offset + new.height - old.height) }
	}

	private func go(to offset: CGFloat) {
		var still = Transaction()
		still.disablesAnimations = true
		withTransaction(still) { position.scrollTo(y: max(0, offset)) }
	}

	/// Gives the last cell the room it needs. The list grows at its near end and moves by as much, so nothing is seen of it.
	private func takeIn() {
		guard let more = hold.map({ place.tail - $0.height }), more >= 1, isRevealing == 0 else { return }
		hold?.height = place.tail
		go(to: place.offset + more)
	}

	private func goToEnd() {
		hold = nil
		isAtEnd = true
		withAnimation(.smooth) { position.scrollTo(edge: .top) }
	}

	private func load() {
		guard !isLoading else { return }
		isLoading = true
		Task {
			await loadOlder()
			isLoading = false
		}
	}
}

/// Opens or closes a part of a row, so that what the finger is on stays there.
struct Reveal: Equatable {
	var row: String?
	var run: @MainActor (String?, @escaping () -> Void) -> Void = { _, change in withAnimation(.reveal) { change() } }
	@MainActor func callAsFunction(_ change: @escaping () -> Void) { run(row, change) }
	nonisolated static func == (a: Self, b: Self) -> Bool { a.row == b.row }
}

extension EnvironmentValues {
	@Entry var reveal = Reveal()
}

extension View {
	fileprivate func upright() -> some View { scaleEffect(y: -1) }
}
