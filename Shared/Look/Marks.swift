import SwiftUI

extension Animation {
	static let reveal = Animation.spring(duration: 0.34, bounce: 0.12)
	static let island = Animation.spring(duration: 0.46, bounce: 0.22)
}

/// Muted text with a light that sweeps over it while something happens. Core Animation moves the light: the text is drawn
/// once, and nothing is drawn again for the light.
struct Shimmer<Content: View>: View {
	/// Off, the content stands as it is. A light that swept once stays, unseen, for the next time: each step of an agent
	/// turns some on and off, and to make their views anew took longer than all else the step changed.
	var isOn = true
	@ViewBuilder let content: Content
	@State private var swept = false
	@Environment(\.accessibilityReduceMotion) private var still
	@Environment(\.font) private var font
	@Environment(\.lineLimit) private var lineLimit

	var body: some View {
		let sweeps = isOn && !still
		content
			.opacity(sweeps ? 0.55 : isOn ? 0.85 : 1)
			.overlay {
				if sweeps || swept {
					// What the light shows is the same text, set as the one below it.
					let lit = AnyView(content.font(font).lineLimit(lineLimit))
					Loop { SweepView(lit) } update: { $0.show(sweeps ? lit : nil) }
				}
			}
			.onChange(of: sweeps, initial: true) { if sweeps { swept = true } }
	}
}

/// A small mark that breathes while a session works.
struct Pulse: View {
	var size: CGFloat = 9
	@Environment(\.accessibilityReduceMotion) private var still
	@Environment(\.self) private var environment

	var body: some View {
		let color = Color.accent.resolve(in: environment).cgColor
		Circle().fill(.alive)
			.frame(width: size, height: size)
			.background {
				Loop { GlowView(side: size) } update: { glow in
					glow.tint(color)
					glow.isStill = still
				}
				// Room for the light at its largest; behind the mark, it takes no room.
				.frame(width: size * 1.8 + 20, height: size * 1.8 + 20)
			}
			.accessibilityLabel("Working")
	}
}

/// What is left of a limit, as a ring.
struct Ring: View {
	let left: Double
	var width: CGFloat = 3
	/// Little of it is no warning.
	var isPlain = false

	var body: some View {
		Circle().stroke(Color.ink.opacity(0.14), lineWidth: width)
			.overlay {
				Circle().trim(from: 0, to: left / 100)
					.stroke(isPlain ? Color.accent : left < 10 ? .bad : left < 25 ? .attention : .good, style: StrokeStyle(lineWidth: width, lineCap: .round))
					.rotationEffect(.degrees(-90))
			}
	}
}

/// What kind of thing a row is: its color and its sign. A ring turns around it while it runs.
struct IconTile: View {
	let icon: String
	let color: Color
	var isRunning = false
	var size: CGFloat = 27

	var body: some View {
		Image(systemName: icon)
			.font(.system(size: size * 0.46, weight: .bold))
			.foregroundStyle(color)
			.frame(width: size, height: size)
			.background(color.opacity(0.17), in: .rect(cornerRadius: size * 0.33, style: .continuous))
			.overlay { if isRunning { Running(color: color, radius: size * 0.33) } }
			.accessibilityHidden(true)
	}

	/// The ring turns by Core Animation: nothing is drawn again for it.
	private struct Running: View {
		let color: Color
		let radius: CGFloat
		@Environment(\.accessibilityReduceMotion) private var still
		@Environment(\.self) private var environment

		var body: some View {
			let tint = color.resolve(in: environment).cgColor
			Loop { RingView(radius: radius) } update: { ring in
				ring.tint(tint)
				ring.isStill = still
			}
		}
	}
}

/// The face of an agent: made of its name, so that it is the same everywhere and unlike the others.
struct Face: View {
	let name: String
	var isWorking = false
	var size: CGFloat = 30

	var body: some View {
		let color = Color.own(name)
		let bits = name.stableHash
		// SwiftUI may draw it on a thread of its own, where code of the main actor ends the app.
		Canvas { @Sendable context, space in
			let cell = space.width / 6.4
			for row in 0..<5 {
				for column in 0..<3 where bits >> UInt64(row * 3 + column) & 1 == 1 || (row == 2 && column == 1) {
					for x in Set([column, 4 - column]) {
						let square = CGRect(x: cell * (CGFloat(x) + 0.7), y: cell * (CGFloat(row) + 0.7), width: cell + 0.25, height: cell + 0.25)
						context.fill(Path(square), with: .color(color))
					}
				}
			}
		}
		.frame(width: size, height: size)
		.background(color.opacity(0.2), in: .rect(cornerRadius: size * 0.32, style: .continuous))
		.overlay(alignment: .bottomTrailing) {
			if isWorking { Pulse(size: size * 0.24).padding(1.5).background(Color.page, in: .circle).offset(x: 2, y: 2) }
		}
		.accessibilityHidden(true)
	}
}

/// Words and figures in a tinted pill.
struct Tag: View {
	let text: String
	var icon: String?
	var color: Color = .quiet

	var body: some View {
		HStack(spacing: 4) {
			if let icon { Image(systemName: icon).font(.system(size: 9.5, weight: .bold)) }
			Text(text).font(.mono(11.5, .semibold)).lineLimit(1)
		}
		.foregroundStyle(color)
		.padding(.horizontal, 7)
		.frame(height: 21)
		.background(color.opacity(0.14), in: .rect(cornerRadius: 7, style: .continuous))
	}
}

/// How much was added and removed.
struct Delta: View {
	let added: Int
	let removed: Int

	var body: some View {
		HStack(spacing: 6) {
			if added > 0 { Text("+\(added)").foregroundStyle(Color.of(.added)) }
			if removed > 0 { Text("−\(removed)").foregroundStyle(Color.of(.removed)) }
		}
		.font(.mono(12, .semibold))
	}
}

/// Things side by side, on as many lines as they need.
struct Flow: Layout {
	var spacing: CGFloat = 7

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
		let width = proposal.width ?? .infinity
		let places = places(width, subviews)
		return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
	}

	func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
		for (view, place) in zip(subviews, places(bounds.width, subviews)) {
			view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
		}
	}

	private func places(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
		var (x, y, height): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
		return subviews.map { view in
			var size = view.sizeThatFits(.unspecified)
			size.width = min(size.width, width)
			if x > 0, x + size.width > width { (x, y, height) = (0, y + height + spacing, 0) }
			defer { (x, height) = (x + size.width + spacing, max(height, size.height)) }
			return CGRect(origin: CGPoint(x: x, y: y), size: size)
		}
	}
}

extension View {
	/// Floats above the page: with a shadow as deep as the dark page takes, and a light one on the light page.
	func floats() -> some View { modifier(Floating()) }

	/// The surface work lies on: raised from the page, with an edge that takes the color of its kind.
	func surface(_ color: Color? = nil, radius: CGFloat = 18) -> some View { modifier(Surface(color: color, radius: radius)) }
}

private struct Surface: ViewModifier {
	let color: Color?
	let radius: CGFloat

	func body(content: Content) -> some View {
		let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
		content
			.background { shape.fill(Color.card).overlay { if let color { shape.fill(LinearGradient(colors: [color.opacity(0.1), color.opacity(0)], startPoint: .top, endPoint: .center)) } } }
			.clipShape(shape)
			.overlay { shape.strokeBorder(color?.opacity(0.24) ?? .hair, lineWidth: 0.8) }
	}
}

struct OmoiMark: View {
	var body: some View { Image("Mark").resizable().frame(width: 72, height: 72).accessibilityHidden(true) }
}

struct PressDown: ButtonStyle {
	func makeBody(configuration: Configuration) -> some View {
		configuration.label.scaleEffect(configuration.isPressed ? 0.975 : 1).opacity(configuration.isPressed ? 0.8 : 1).animation(.spring(duration: 0.22), value: configuration.isPressed)
	}
}

struct ProminentButton: ButtonStyle {
	@Environment(\.isEnabled) private var enabled

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.font(.text(17, .semibold))
			.frame(maxWidth: .infinity, minHeight: 50)
			.foregroundStyle(Color.inverse)
			.background(Color.accent, in: .rect(cornerRadius: 17, style: .continuous))
			.opacity(!enabled ? 0.35 : configuration.isPressed ? 0.75 : 1)
	}
}

/// How long ago, as short as it gets: 40s, 12m, 1h 8m, 3d.
struct Elapsed: View {
	let since: Double

	var body: some View {
		Ticking(of: since) { [since] in Self.text(max(0, Int($0.timeIntervalSince1970 - since / 1000))) }
	}

	static func text(_ seconds: Int) -> String {
		switch seconds {
		case ..<60: "\(seconds)s"
		case ..<3600: "\(seconds / 60)m"
		case ..<86400: seconds / 60 % 60 == 0 ? "\(seconds / 3600)h" : "\(seconds / 3600)h \(seconds / 60 % 60)m"
		default: "\(seconds / 86400)d"
		}
	}
}

/// 38s, 4:12, 1:02:09; once it is over, how long it took.
struct Clock: View {
	enum Time: Hashable {
		case since(Date)
		/// In seconds.
		case took(Int)
	}

	let time: Time

	init(_ time: Time) { self.time = time }

	private var isOver: Bool { if case .took = time { true } else { false } }

	var body: some View {
		Ticking(of: time, isOn: !isOver) { [time] now in
			switch time {
			case .since(let start): Self.text(max(0, Int(now.timeIntervalSince(start))))
			case .took(let seconds): Self.span(seconds)
			}
		}
	}

	static func text(_ seconds: Int) -> String {
		seconds < 60 ? "\(seconds)s" : seconds < 3600 ? String(format: "%d:%02d", seconds / 60, seconds % 60) : String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
	}

	/// 4m 12s: how long something took.
	static func span(_ seconds: Int) -> String {
		seconds < 60 ? "\(seconds)s" : seconds < 3600 ? "\(seconds / 60)m \(seconds % 60)s" : "\(seconds / 3600)h \(seconds / 60 % 60)m"
	}
}

private struct Floating: ViewModifier {
	@Environment(\.colorScheme) private var scheme

	func body(content: Content) -> some View {
		content.shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 20, y: 8)
	}
}
