import SwiftUI

/// Words that go with the clock, as Elapsed and Clock are. A tick changes only what its own small hosting view shows, and
/// only when the words changed: the window around it is laid out again only when they take another size, as 59s becoming
/// 1m. One clock ticks for all of them, on the whole second, and only while they are seen (as a loop is): nothing while
/// the window is hidden or long in the back.
struct Ticking: View {
	let words: @MainActor (Date) -> String
	/// The words its place is made for: those of now, until a tick's words take another size.
	@State private var shape: String?
	@Environment(\.self) private var environment

	var body: some View {
		// The place is a text of the same words, unseen: it has the size and the baselines a row aligns by. The ticks show
		// over it.
		Text(shape ?? words(.now)).monospacedDigit().hidden()
			.overlay(alignment: .leading) {
				Loop { TickView() } update: { $0.show(words, in: environment) { shape = $0 } }
			}
	}
}

/// The view of a ticking text: its own hosting view over the place made for it. That view has no size of its own for the
/// window to ask about (no sizing options): what it shows is measured here, and only a new size goes further.
final class TickView: LoopView {
	#if os(iOS)
		private let host = UIHostingController(rootView: AnyView(EmptyView()))
	#else
		private let host = NSHostingController(rootView: AnyView(EmptyView()))
	#endif
	private var words: @MainActor (Date) -> String = { _ in "" }
	/// Words of another size than those before: their place has to be made anew.
	private var resized: @MainActor (String) -> Void = { _ in }
	private var environment = EnvironmentValues()
	private var shown: String?
	private var size = CGSize.zero

	override init() {
		super.init()
		host.sizingOptions = []
		#if os(iOS)
			host.view.backgroundColor = .clear
		#endif
		addSubview(host.view)
	}

	required init?(coder: NSCoder) { nil }

	/// What to show, in the look around it: shown at once, then at each tick.
	func show(_ words: @escaping @MainActor (Date) -> String, in environment: EnvironmentValues, resized: @escaping @MainActor (String) -> Void) {
		(self.words, self.environment, self.resized, shown) = (words, environment, resized, nil)
		tick(.now)
	}

	func tick(_ now: Date) {
		let next = words(now)
		guard next != shown else { return }
		shown = next
		host.rootView = AnyView(Text(next).monospacedDigit().environment(\.self, environment))
		let fits = host.sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
		guard fits != size else { return }
		let isFirst = size == .zero
		size = fits
		if !isFirst { resized(next) }
	}

	override func arrange(_ bounds: CGRect) { host.view.frame = bounds }

	override func animate() { Ticks.shared.add(self) }

	override func halt() { Ticks.shared.remove(self) }
}

/// The one clock of every ticking text that is seen, on the whole second.
@MainActor final class Ticks {
	static let shared = Ticks()
	private var views: [ObjectIdentifier: TickView] = [:]
	private var timer: Timer?

	func add(_ view: TickView) {
		views[ObjectIdentifier(view)] = view
		guard timer == nil else { return }
		let next = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down) + 1)
		let timer = Timer(fire: next, interval: 1, repeats: true) { _ in MainActor.assumeIsolated { Ticks.shared.fire() } }
		timer.tolerance = 0.05
		RunLoop.main.add(timer, forMode: .common)
		self.timer = timer
	}

	func remove(_ view: TickView) {
		views[ObjectIdentifier(view)] = nil
		guard views.isEmpty else { return }
		timer?.invalidate()
		timer = nil
	}

	private func fire() {
		let now = Date.now
		for view in views.values { view.tick(now) }
	}
}
