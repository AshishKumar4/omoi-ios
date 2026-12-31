import SwiftUI

/// Words that go with the clock, as Elapsed and Clock are. A tick changes only what its own small hosting view shows, and
/// only when the words changed: the window around it is laid out again only when they take another size, as 59s becoming
/// 1m. One clock ticks for all of them, on the whole second, and only while they are seen (as a loop is): nothing while
/// the window is hidden or long in the back.
struct Ticking<Subject: Hashable>: View {
	/// What the words are of: those of another one get a place of their own.
	let of: Subject
	/// Off, the words of now stand there as a text. The view that ticked stays, unseen, for the next time (as a shimmer's).
	var isOn = true
	let words: @MainActor (Date) -> String
	/// The words its place is made for: those of now, until a tick's words take another size.
	@State private var shape: (of: Subject, words: String)?
	@State private var ticked = false
	@Environment(\.self) private var environment

	var body: some View {
		let placed = shape.flatMap { isOn && $0.of == of ? $0.words : nil } ?? words(.now)
		// The place is a text of the same words, unseen: it has the size and the baselines a row aligns by. The ticks show
		// over it.
		Text(placed).monospacedDigit()
			.opacity(isOn ? 0 : 1)
			.accessibilityHidden(isOn)
			.overlay(alignment: .leading) {
				if isOn || ticked {
					Loop { TickView() } update: { $0.show(isOn ? words : nil, of: of, in: environment) { shape = (of, $0) } }
				}
			}
			.onChange(of: isOn, initial: true) { if isOn { ticked = true } }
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
	private var subject: AnyHashable?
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

	/// What to show, in the look around it: shown at once, then at each tick; nothing while it rests.
	func show(_ words: (@MainActor (Date) -> String)?, of subject: AnyHashable, in environment: EnvironmentValues, resized: @escaping @MainActor (String) -> Void) {
		(host.view.isHidden, isStill) = (words == nil, words == nil)
		guard let words else { return }
		// The place around it is made for the words of this one already.
		if subject != self.subject { size = .zero }
		(self.subject, self.words, self.environment, self.resized, shown) = (subject, words, environment, resized, nil)
		tick(.now)
	}

	func tick(_ now: Date) {
		let next = words(now)
		guard next != shown else { return }
		shown = next
		host.rootView = AnyView(Text(next).monospacedDigit().surrounded(by: environment))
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

extension View {
	/// In a hosting view of its own, with what is around the view it stands in. Light or dark is not of that copy: its own
	/// window tells it, at once, also where nothing else changes.
	func surrounded(by environment: EnvironmentValues) -> some View { modifier(Surroundings(environment: environment)) }
}

private struct Surroundings: ViewModifier {
	let environment: EnvironmentValues
	@Environment(\.colorScheme) private var light

	func body(content: Content) -> some View { content.environment(\.colorScheme, light).environment(\.self, environment) }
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
