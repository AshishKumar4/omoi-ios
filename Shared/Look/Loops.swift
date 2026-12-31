import QuartzCore
import SwiftUI

#if os(iOS)
	import UIKit

	typealias PlatformView = UIView
#else
	import AppKit

	typealias PlatformView = NSView
#endif

/// A layer that moves for as long as it is seen: Core Animation repeats it, so the app draws nothing for it frame by frame.
/// It stops while the window is covered or away, on the Mac also once the window is long in the back, and stands still
/// where motion is reduced.
class LoopView: PlatformView {
	/// Where the moving layers are.
	let stage = CALayer()
	var isStill = false {
		didSet { if isStill != oldValue { refresh() } }
	}
	/// What it stands for goes on now: `Loop` gives it what is around the view.
	var isLive = true {
		didSet { if isLive != oldValue { refresh() } }
	}
	private var isRunning = false

	init() {
		super.init(frame: .zero)
		#if os(iOS)
			isUserInteractionEnabled = false
			layer.addSublayer(stage)
		#else
			wantsLayer = true
			layer?.addSublayer(stage)
		#endif
	}

	required init?(coder: NSCoder) { nil }

	/// The layers fit the view; subclasses place theirs.
	func arrange(_ bounds: CGRect) {}

	/// The animations, added anew each time it is seen.
	func animate() {}

	/// It is not seen any more: what it runs besides its layers stops.
	func halt() {}

	/// Whether it is seen now.
	private var isSeen: Bool {
		#if os(iOS)
			window != nil
		#else
			guard let window, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return false }
			return window.isKeyWindow || resigned.map { Date.now.timeIntervalSince($0) < Self.lingering } ?? false
		#endif
	}

	fileprivate func refresh() {
		let runs = isSeen && !isStill && isLive
		guard runs != isRunning else { return }
		isRunning = runs
		stage.removeAllAnimations()
		stage.sublayers?.forEach { $0.removeAllAnimations() }
		stage.mask?.removeAllAnimations()
		if runs { animate() } else { halt() }
	}

	private func place() {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		stage.frame = bounds
		arrange(bounds)
		CATransaction.commit()
	}

	#if os(iOS)
		override func layoutSubviews() {
			super.layoutSubviews()
			place()
		}

		override func didMoveToWindow() {
			super.didMoveToWindow()
			refresh()
		}
	#else
		override var isFlipped: Bool { true }

		override func setFrameSize(_ size: NSSize) {
			super.setFrameSize(size)
			place()
		}

		override func hitTest(_ point: NSPoint) -> NSView? { nil }

		override func viewDidHide() {
			super.viewDidHide()
			refresh()
		}

		override func viewDidUnhide() {
			super.viewDidUnhide()
			refresh()
		}

		/// How long it goes on in a window the owner turned away from.
		private static let lingering: TimeInterval = 30
		/// Since when its window is not key.
		private var resigned: Date?
		private var watching: [NSObjectProtocol] = []

		override func viewDidMoveToWindow() {
			super.viewDidMoveToWindow()
			watching.forEach(NotificationCenter.default.removeObserver)
			watching = []
			resigned = nil
			if let window {
				let center = NotificationCenter.default
				watching = [
					center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
						MainActor.assumeIsolated { self?.refresh() }
					},
					center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
						MainActor.assumeIsolated {
							self?.resigned = nil
							self?.refresh()
						}
					},
					center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
						MainActor.assumeIsolated {
							self?.resigned = .now
							DispatchQueue.main.asyncAfter(deadline: DispatchTime.now() + Self.lingering + 0.1) { MainActor.assumeIsolated { self?.refresh() } }
						}
					},
				]
			}
			refresh()
		}
	#endif

	/// One animation that repeats for as long as the layer is there.
	static func forever(_ path: String, from: Any, to: Any, duration: Double, reverses: Bool = false, timing: CAMediaTimingFunctionName = .linear) -> CABasicAnimation {
		let animation = CABasicAnimation(keyPath: path)
		(animation.fromValue, animation.toValue, animation.duration, animation.autoreverses) = (from, to, duration, reverses)
		animation.repeatCount = .infinity
		animation.timingFunction = CAMediaTimingFunction(name: timing)
		// Seen again after the window was covered, it goes on; nothing waits for it.
		animation.isRemovedOnCompletion = false
		return animation
	}
}

/// A view of the platform in SwiftUI, made once and given what changes.
#if os(iOS)
	struct Loop<Shown: LoopView>: UIViewRepresentable {
		let make: () -> Shown
		let update: (Shown) -> Void

		func makeUIView(context: Context) -> Shown { make() }
		func updateUIView(_ view: Shown, context: Context) {
			view.isLive = context.environment.isLive
			update(view)
		}
	}
#else
	struct Loop<Shown: LoopView>: NSViewRepresentable {
		let make: () -> Shown
		let update: (Shown) -> Void

		func makeNSView(context: Context) -> Shown { make() }
		func updateNSView(_ view: Shown, context: Context) {
			view.isLive = context.environment.isLive
			update(view)
		}
	}
#endif

/// A soft light that breathes behind a mark: the mark's circle, blurred, growing and fading.
final class GlowView: LoopView {
	private let light = CALayer()
	/// The mark it is behind, which the light is a blurred copy of.
	private let side: CGFloat

	init(side: CGFloat) {
		self.side = side
		super.init()
		// The blur is the circle's own shadow, as wide as SwiftUI's blur of 5 was; at rest it stands mid-breath.
		(light.shadowOffset, light.shadowRadius, light.shadowOpacity) = (.zero, 5, 1)
		(light.opacity, light.transform) = (0.6, CATransform3DMakeScale(1.45, 1.45, 1))
		stage.addSublayer(light)
	}

	required init?(coder: NSCoder) { nil }

	func tint(_ color: CGColor) { (light.backgroundColor, light.shadowColor) = (color, color) }

	override func arrange(_ bounds: CGRect) {
		light.bounds = CGRect(x: 0, y: 0, width: side, height: side)
		light.cornerRadius = side / 2
		light.position = CGPoint(x: bounds.midX, y: bounds.midY)
	}

	override func animate() {
		light.add(Self.forever("transform.scale", from: 1.1, to: 1.8, duration: 1.01, reverses: true, timing: .easeInEaseOut), forKey: "breath")
		light.add(Self.forever("opacity", from: 0.35, to: 0.85, duration: 1.01, reverses: true, timing: .easeInEaseOut), forKey: "light")
	}
}

/// A ring that turns around the edge of a tile.
final class RingView: LoopView {
	private let turning = CAGradientLayer()
	private let edge = CAShapeLayer()
	private let radius: CGFloat

	init(radius: CGFloat) {
		self.radius = radius
		super.init()
		turning.type = .conic
		(turning.startPoint, turning.endPoint) = (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0))
		(edge.fillColor, edge.strokeColor, edge.lineWidth) = (nil, CGColor(gray: 0, alpha: 1), 1.8)
		stage.addSublayer(turning)
		stage.mask = edge
	}

	required init?(coder: NSCoder) { nil }

	func tint(_ color: CGColor) { turning.colors = [color.copy(alpha: 0) ?? color, color.copy(alpha: 0.1) ?? color, color] }

	override func arrange(_ bounds: CGRect) {
		let side = hypot(bounds.width, bounds.height)
		turning.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
		edge.frame = bounds
		edge.path = CGPath(roundedRect: bounds.insetBy(dx: 0.8, dy: 0.8), cornerWidth: radius, cornerHeight: radius, transform: nil)
	}

	override func animate() { turning.add(Self.forever("transform.rotation.z", from: 0, to: Double.pi * 2, duration: 1.3), forKey: "turn") }
}

/// A light that sweeps over what it holds: the content, drawn once, shows only where the band passes. It is its own
/// hosting view, never compared with the content below it, so it holds it as it is.
final class SweepView: LoopView {
	private let band = CAGradientLayer()
	#if os(iOS)
		private let host: UIHostingController<AnyView>
	#else
		private let host: NSHostingView<AnyView>
	#endif

	init(_ content: AnyView) {
		#if os(iOS)
			host = UIHostingController(rootView: content)
			host.view.backgroundColor = .clear
		#else
			host = NSHostingView(rootView: content)
		#endif
		super.init()
		(band.startPoint, band.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
		band.colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)]
		#if os(iOS)
			addSubview(host.view)
			host.view.layer.mask = band
		#else
			addSubview(host)
			host.wantsLayer = true
			host.layer?.mask = band
		#endif
	}

	required init?(coder: NSCoder) { nil }

	/// What the light shows; nothing while it rests, which costs nothing and is there at once the next time.
	func show(_ content: AnyView?) {
		(hosted.isHidden, isStill) = (content == nil, content == nil)
		if let content { host.rootView = content }
	}

	private var hosted: PlatformView {
		#if os(iOS)
			host.view
		#else
			host
		#endif
	}

	override func arrange(_ bounds: CGRect) {
		hosted.frame = bounds
		let width = max(90, bounds.width * 0.4)
		band.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
		band.position = CGPoint(x: -width / 2, y: bounds.midY)
		if !isStill { refreshSweep() }
	}

	override func animate() {
		let width = band.bounds.width
		band.add(Self.forever("position.x", from: -width / 2, to: bounds.width + width / 2, duration: 1.9), forKey: "sweep")
	}

	/// A new width needs the band's way anew.
	private func refreshSweep() {
		guard band.animation(forKey: "sweep") != nil else { return }
		band.removeAnimation(forKey: "sweep")
		animate()
	}
}
