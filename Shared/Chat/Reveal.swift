import SwiftUI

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
