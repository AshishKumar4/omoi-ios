import SwiftUI

/// The shape of the screen: what sits beside the Dynamic Island, and where content starts.
enum Stage {
	/// The island of an iPhone 18 Pro Max, and how far it reaches out on each side when it has something to show.
	static let island = CGSize(width: 94.7, height: 36.7)
	static let wing: CGFloat = 40
	/// Middle of the island, from the top of the screen.
	static let earCenter: CGFloat = 33
	/// Where the live line hangs, just under the island.
	static let line: CGFloat = 54
	static let top: CGFloat = 62
	static let side: CGFloat = 18
}

extension Animation {
	static let reveal = Animation.spring(duration: 0.34, bounce: 0.12)
	static let island = Animation.spring(duration: 0.46, bounce: 0.22)
}

/// Muted text with a light that sweeps over it while something happens.
struct Shimmer<Content: View>: View {
	var active = true
	@ViewBuilder let content: Content
	@Environment(\.accessibilityReduceMotion) private var still

	var body: some View {
		if active, !still {
			TimelineView(.animation(minimumInterval: 1 / 60)) { context in
				let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.9) / 1.9
				content.opacity(0.55).overlay {
					content.mask {
						GeometryReader { space in
							let width = max(90, space.size.width * 0.4)
							LinearGradient(colors: [.clear, .white, .clear], startPoint: .leading, endPoint: .trailing)
								.frame(width: width)
								.offset(x: -width + (space.size.width + width * 2) * phase)
						}
					}
				}
			}
		} else {
			content.opacity(active ? 0.85 : 0.6)
		}
	}
}

/// A small mark that breathes while a session works.
struct Pulse: View {
	var size: CGFloat = 9
	@Environment(\.accessibilityReduceMotion) private var still

	var body: some View {
		TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { context in
			let wave = still ? 0.5 : (sin(context.date.timeIntervalSinceReferenceDate * 3.1) + 1) / 2
			Circle().fill(.alive)
				.frame(width: size, height: size)
				.background { Circle().fill(.alive).blur(radius: 5).opacity(0.35 + wave * 0.5).scaleEffect(1.1 + wave * 0.7) }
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

/// The band beside the island, where the status bar would be.
struct Ears<Left: View, Right: View>: View {
	/// The island is out on both sides.
	var isWide = false
	@ViewBuilder let left: Left
	@ViewBuilder let right: Right

	var body: some View {
		HStack(spacing: 0) {
			left.frame(maxWidth: .infinity, alignment: .leading)
			Color.clear.frame(width: Stage.island.width + (isWide ? Stage.wing * 2 + 10 : 16))
			right.frame(maxWidth: .infinity, alignment: .trailing)
		}
		// The corners of the screen are 7 points in at this height.
		.padding(.horizontal, 15)
		.frame(height: 44)
		.padding(.top, Stage.earCenter - 22)
		.frame(maxWidth: .infinity, alignment: .top)
	}
}

extension View {
	/// What is beside the island is small to look at and not to touch.
	func earTouch(_ side: Alignment) -> some View { frame(minWidth: 64, minHeight: 44, alignment: side).contentShape(.rect) }
}

struct EarButton: View {
	let title: String
	let icon: String
	let action: () -> Void

	var body: some View {
		Button(title, systemImage: icon, action: action)
			.labelStyle(.iconOnly)
			.font(.system(size: 18, weight: .semibold))
			.frame(width: 44, height: 44)
			.contentShape(.rect)
			.foregroundStyle(Color.ink)
	}
}

/// Content fades out behind the bar at the bottom.
struct BottomFade: View {
	var body: some View {
		LinearGradient(stops: [.init(color: .page.opacity(0), location: 0), .init(color: .page.opacity(0.9), location: 0.55), .init(color: .page, location: 1)], startPoint: .top, endPoint: .bottom)
			.padding(.top, -26)
			.ignoresSafeArea(edges: .bottom)
			.allowsHitTesting(false)
	}
}

extension View {
	/// What scrolls fades out before it reaches the band beside the island.
	func fadesUnderEars(reach: CGFloat = 20) -> some View {
		mask {
			VStack(spacing: 0) {
				LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: (Stage.top - 8) / (Stage.top + reach)), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom).frame(height: Stage.top + reach)
				Color.black
			}
			.ignoresSafeArea()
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

	private struct Running: View {
		let color: Color
		let radius: CGFloat
		@Environment(\.accessibilityReduceMotion) private var still

		var body: some View {
			TimelineView(.animation(minimumInterval: 1 / 60, paused: still)) { context in
				let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.3) / 1.3
				RoundedRectangle(cornerRadius: radius, style: .continuous).inset(by: 0.8)
					.stroke(AngularGradient(colors: [color.opacity(0), color.opacity(0.1), color], center: .center, angle: .degrees(turn * 360)), lineWidth: 1.8)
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
		TimelineView(.periodic(from: .now, by: Date.now.timeIntervalSince1970 - since / 1000 < 60 ? 1 : 30)) { context in
			Text(Self.text(max(0, Int(context.date.timeIntervalSince1970 - since / 1000)))).monospacedDigit()
		}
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

/// 38s, 4:12, 1:02:09.
struct Clock: View {
	let since: Date

	var body: some View {
		TimelineView(.periodic(from: since, by: 1)) { context in
			Text(Self.text(max(0, Int(context.date.timeIntervalSince(since))))).monospacedDigit().contentTransition(.numericText())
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
