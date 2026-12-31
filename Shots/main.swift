import AppKit
import Metal
import QuartzCore
import OmpKit
import SwiftUI

// Draws the real windows of the app with made-up computers, offscreen, into pictures of the size of a window. Nothing
// shows on the screen: the window is never put there, and the app can never become active.
//   OmoiShots <folder> [state ...]
//   OmoiShots <folder> checks
//   OmoiShots <folder> measure
//   OmoiShots road <pairing link> <log file>

/// On GitHub's runner only: there the windows of `screen` are put on its screen and taken by the system's screencapture,
/// and `measure` measures the app at rest in a window there. Never on anyone's own Mac.
let onRunner = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true"
NSApplication.shared.setActivationPolicy(onRunner && (CommandLine.arguments.contains("screen") || CommandLine.arguments.contains("measure")) ? .accessory : .prohibited)
// Each line out at once: a run that is stopped still says how far it got.
setvbuf(stdout, nil, _IONBF, 0)

// The paired road in an app bundle: `road <pairing link> <log file>`.
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "road" {
	MainActor.assumeIsolated { Road.main(link: CommandLine.arguments[2], log: URL(filePath: CommandLine.arguments[3])) }
}

/// Where the pictures go, and which states are drawn: all when none is named.
enum Run {
	static let arguments = CommandLine.arguments.dropFirst()
	static let folder = arguments.first.map { URL(filePath: $0, directoryHint: .isDirectory) }
	static let wanted = Set(arguments.dropFirst())
	/// This process draws one of so many shares of the states, as OMOI_SHARE="0/4" says: a picture is mostly waiting for
	/// what is laid out late, so several processes side by side take a part of the time.
	private static let share: (mine: Int, of: Int)? = {
		let parts = (ProcessInfo.processInfo.environment["OMOI_SHARE"] ?? "").split(separator: "/").compactMap { Int($0) }
		return parts.count == 2 && parts[1] > 0 ? (parts[0], parts[1]) : nil
	}()
	@MainActor private static var asked = 0

	/// Whether this process draws the state, asked once for each.
	@MainActor static func draws(_ name: String) -> Bool {
		guard wanted.isEmpty || wanted.contains(name) else { return false }
		defer { asked += 1 }
		return share.map { asked % $0.of == $0.mine } ?? true
	}
}

guard let folder = Run.folder else {
	print("usage: OmoiShots <folder> [state ...]")
	exit(2)
}
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

/// Each window and sheet is also drawn in the smallest window the app allows and in a narrow, tall one: what fits a large
/// screen can be cut off there, as the agents sheet was in a window 790 wide.
let smallWindows = [CGSize(width: 640, height: 420), CGSize(width: 790, height: 1500)]

/// The sizes to draw at, each with what its file name gets: its own size plainly, the others by their numbers.
func sizes(_ size: CGSize) -> [(suffix: String, size: CGSize)] {
	[("", size)] + smallWindows.map { ("-\(Int($0.width))x\(Int($0.height))", $0) }
}

/// - Parameter then: what happens in the window once it is drawn, before the picture.
@MainActor func shoot(_ name: String, size: CGSize = CGSize(width: 1440, height: 900), _ make: () -> (Desk, Workspace), then: (NSWindow) -> Void = { _ in }) {
	guard let folder = Run.folder, Run.draws(name) else { return }
	for (suffix, size) in sizes(size) {
		shoot(name + suffix, in: folder, size: size, make, then: then)
	}
}

/// A state as the website shows it: one window of a laptop's size, in the resolution of its screen.
@MainActor func showcase(_ name: String, _ make: () -> (Desk, Workspace)) {
	guard let folder = Run.folder, Run.draws(name) else { return }
	shoot(name, in: folder, size: CGSize(width: 1200, height: 750), scale: 2, make, then: { _ in })
}

@MainActor private func shoot(_ name: String, in folder: URL, size: CGSize, scale: CGFloat? = nil, _ make: () -> (Desk, Workspace), then: (NSWindow) -> Void) {
	for dark in [true, false] {
		let (desk, workspace) = make()
		let host = NSHostingView(rootView: DeskWindow(desk: desk, workspace: workspace).tint(.accent).environment(\.controlActiveState, .key))
		// The toolbar and the title, as the app's window has them.
		host.sceneBridgingOptions = [.toolbars, .title]
		let window = deskWindow(size: size)
		window.drawnScale = scale
		window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
		window.contentView = host
		window.setContentSize(size)
		// Long enough for what is fetched and laid out after the first pass.
		for _ in 0..<6 {
			window.displayIfNeeded()
			CATransaction.flush()
			RunLoop.main.run(until: .now + 0.25)
		}
		then(window)
		for _ in 0..<4 {
			window.displayIfNeeded()
			CATransaction.flush()
			RunLoop.main.run(until: .now + 0.25)
		}
		for computer in desk.computers {
			let remote = computer.remote
			print(name, computer.id, remote.state, "current:", remote.isCurrent, "sessions:", remote.sessions.count, "terminals:", remote.terminals.count)
		}
		if ProcessInfo.processInfo.environment["OMOI_LAYERS"] != nil, let layer = host.layer { describe(layer, depth: 0) }
		// The whole window: its title bar and toolbar above what it shows.
		for (way, picture) in [("composite", withTitleBar(window, host: host))] {
			guard let picture else { continue }
			let file = folder.appending(path: "\(name)-\(dark ? "dark" : "light")\(way == "layer" ? "" : "-" + way).png")
			try? picture.representation(using: .png, properties: [:])?.write(to: file)
			print("wrote", file.lastPathComponent, picture.pixelsWide, "x", picture.pixelsHigh)
		}
		window.close()
	}
}

/// The window as the owner sees it: the title bar with its toolbar, drawn by Core Animation's own renderer as the content
/// is, on the window's ground, and what the window shows below it. The window server draws the frame of a window that
/// shows; this one never does, so its frame as a whole comes out empty.
@MainActor func withTitleBar(_ window: NSWindow, host: NSView) -> NSBitmapImageRep? {
	let scale = window.backingScaleFactor
	let bar = window.standardWindowButton(.closeButton)?.superview?.superview
	// The bar's layer leaves its place for the picture: the content is drawn first, the bar after.
	guard let content = composited(host, scale: scale) else { return nil }
	let top = bar.flatMap { composited($0, scale: scale) }
	let (width, height) = (content.pixelsWide, content.pixelsHigh + (top?.pixelsHigh ?? 0))
	guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32),
		let context = NSGraphicsContext(bitmapImageRep: picture)
	else { return nil }
	NSGraphicsContext.saveGraphicsState()
	NSGraphicsContext.current = context
	var ground = NSColor.windowBackgroundColor
	(window.appearance ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance { ground = NSColor.windowBackgroundColor.usingColorSpace(.deviceRGB) ?? .gray }
	ground.setFill()
	NSRect(x: 0, y: 0, width: width, height: height).fill()
	content.draw(in: NSRect(x: 0, y: 0, width: content.pixelsWide, height: content.pixelsHigh))
	if let top { top.draw(in: NSRect(x: 0, y: content.pixelsHigh, width: top.pixelsWide, height: top.pixelsHigh), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil) }
	NSGraphicsContext.restoreGraphicsState()
	return picture
}

/// A window of any size on any screen: GitHub's runner has one of 1024×768, and the window server keeps a window inside
/// it unless the window says otherwise. Its picture is of the whole window, also where it is past the screen's edge.
final class AnySize: NSWindow {
	/// The resolution it draws in, where that is not its screen's: the runner's has one pixel to a point.
	var drawnScale: CGFloat?

	override func constrainFrameRect(_ frameRect: NSRect, to _: NSScreen?) -> NSRect { frameRect }
	override var backingScaleFactor: CGFloat { drawnScale ?? super.backingScaleFactor }
}

/// A window as the app makes it: the slim bar, whose title is the toolbar's own line.
@MainActor func deskWindow(size: CGSize) -> AnySize {
	let window = AnySize(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .unifiedTitleAndToolbar], backing: .buffered, defer: false)
	window.toolbarStyle = .unifiedCompact
	window.titleVisibility = .hidden
	return window
}

/// A sheet, drawn by itself, dark and light: a sheet is a window of its own. It is as large as the app makes it in a
/// window of 1440×900, and in the small ones: what it wants, but never more than the window has room for.
@MainActor func shootSheet(_ name: String, wanted: CGSize, _ make: () -> AnyView) {
	guard let folder = Run.folder, Run.draws(name) else { return }
	for (suffix, window) in sizes(CGSize(width: 1440, height: 900)) {
		// Below a slim bar of 38 points.
		shootSheet(name + suffix, in: folder, size: SheetSize.of(wanted, in: CGSize(width: window.width, height: window.height - 38)), make)
	}
}

/// A sheet that is not of the desk's window, as the shortcuts are: at its own size.
@MainActor func shootSheet(_ name: String, size: CGSize, _ make: () -> AnyView) {
	guard let folder = Run.folder, Run.draws(name) else { return }
	shootSheet(name, in: folder, size: size, make)
}

/// The window put on GitHub's screen, in front, and taken there with its title bar and toolbar by the system's own
/// screencapture: the offscreen pictures draw the bar's glass black. Dark, as the owner has it.
@MainActor func shootOnScreen(_ name: String, sizes: [CGSize], _ make: () -> (Desk, Workspace)) {
	guard onRunner, let folder = Run.folder, Run.wanted.contains("screen") else { return }
	for size in sizes {
		let (desk, workspace) = make()
		let host = NSHostingView(rootView: DeskWindow(desk: desk, workspace: workspace).tint(.accent))
		host.sceneBridgingOptions = [.toolbars, .title]
		let window = deskWindow(size: size)
		window.appearance = NSAppearance(named: .darkAqua)
		window.contentView = host
		window.orderFrontRegardless()
		window.setFrame(CGRect(origin: CGPoint(x: 0, y: 0), size: size), display: true)
		for _ in 0..<10 {
			window.displayIfNeeded()
			CATransaction.flush()
			RunLoop.main.run(until: .now + 0.25)
		}
		let file = folder.appending(path: "screen-\(name)-\(Int(size.width))x\(Int(size.height)).png")
		let capture = Process()
		capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
		capture.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", file.path]
		do {
			try capture.run()
			capture.waitUntilExit()
			print("wrote", file.lastPathComponent, "window", Int(window.frame.width), "x", Int(window.frame.height), "exit", capture.terminationStatus)
		} catch {
			print("screencapture", error)
		}
		window.close()
	}
}

@MainActor private func shootSheet(_ name: String, in folder: URL, size: CGSize, _ make: () -> AnyView) {
	for dark in [true, false] {
		// Exactly as large as the window makes it, as the app's sheets are.
		let host = NSHostingView(rootView: make().frame(width: size.width, height: size.height).tint(.accent))
		let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
		window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
		window.contentView = host
		window.setContentSize(size)
		for _ in 0..<8 {
			window.displayIfNeeded()
			CATransaction.flush()
			RunLoop.main.run(until: .now + 0.25)
		}
		if let picture = composited(host, scale: window.backingScaleFactor) {
			let file = folder.appending(path: "\(name)-\(dark ? "dark" : "light").png")
			try? picture.representation(using: .png, properties: [:])?.write(to: file)
			print("wrote", file.lastPathComponent)
		}
		window.close()
	}
}

/// The layer tree as the window server composites it, drawn by Core Animation's own renderer into a texture. The
/// view's layer is taken out of the window for it: the window is closed right after.
@MainActor func composited(_ view: NSView, scale: CGFloat) -> NSBitmapImageRep? {
	guard let layer = view.layer, let device = MTLCreateSystemDefaultDevice() else { return nil }
	let size = view.bounds.size
	let (width, height) = (Int(size.width * scale), Int(size.height * scale))
	let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
	description.usage = [.renderTarget, .shaderRead]
	description.storageMode = .shared
	guard let texture = device.makeTexture(descriptor: description), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
	layer.removeFromSuperlayer()
	let root = CALayer()
	// The scale below goes from the root's anchor: at its corner, so that a Retina picture is not moved by half its size.
	root.anchorPoint = .zero
	root.frame = CGRect(x: 0, y: 0, width: width, height: height)
	// Where its anchor is: AppKit's layers have theirs at a corner, others in the middle.
	layer.position = CGPoint(x: size.width * layer.anchorPoint.x, y: size.height * layer.anchorPoint.y)
	root.sublayerTransform = CATransform3DMakeScale(scale, scale, 1)
	root.addSublayer(layer)
	let renderer = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace as String: space])
	renderer.layer = root
	renderer.bounds = root.bounds
	CATransaction.flush()
	renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
	renderer.addUpdate(renderer.bounds)
	renderer.render()
	renderer.endFrame()
	// The renderer commits its work to the GPU; an empty buffer of a queue behind it is done after it.
	if let queue = device.makeCommandQueue(), let buffer = queue.makeCommandBuffer() {
		buffer.commit()
		buffer.waitUntilCompleted()
	}
	Thread.sleep(forTimeInterval: 0.3)
	guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32),
		let bytes = picture.bitmapData
	else { return nil }
	// The texture's first row is the bottom of the picture; a picture's first row is its top.
	let row = width * 4
	for y in 0..<height {
		texture.getBytes(bytes + (height - 1 - y) * row, bytesPerRow: row, from: MTLRegionMake2D(0, y, width, 1), mipmapLevel: 0)
	}
	// BGRA to RGBA.
	for index in stride(from: 0, to: width * height * 4, by: 4) { (bytes[index], bytes[index + 2]) = (bytes[index + 2], bytes[index]) }
	return picture
}

/// What the view draws itself; layers whose contents SwiftUI sets directly are missing.
@MainActor func cachedPicture(of view: NSView) -> NSBitmapImageRep? {
	guard let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
	view.cacheDisplay(in: view.bounds, to: picture)
	return picture
}

/// The layer tree as it would be composited: also what SwiftUI puts into layers itself.
@MainActor func layerPicture(of view: NSView, scale: CGFloat, flip: Bool) -> NSBitmapImageRep? {
	guard let layer = view.layer else { return nil }
	let size = view.bounds.size
	guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
		let context = NSGraphicsContext(bitmapImageRep: picture)?.cgContext
	else { return nil }
	context.scaleBy(x: scale, y: scale)
	if flip {
		context.translateBy(x: 0, y: size.height)
		context.scaleBy(x: 1, y: -1)
	}
	layer.render(in: context)
	return picture
}

/// The layer tree, to see what a capture can draw.
@MainActor func describe(_ layer: CALayer, depth: Int) {
	guard depth < 3 else { return }
	let contents = layer.contents.map { "\(type(of: $0))" } ?? "-"
	let ground = layer.backgroundColor.flatMap { $0.components?.map { String(format: "%.2f", $0) }.joined(separator: ",") } ?? "-"
	print(String(repeating: "  ", count: depth) + "\(type(of: layer)) \(Int(layer.frame.minX)),\(Int(layer.frame.minY)) \(Int(layer.bounds.width))x\(Int(layer.bounds.height)) contents:\(contents) bg:\(ground) z:\(layer.zPosition) filters:\(layer.filters?.count ?? 0) comp:\(layer.compositingFilter.map { "\($0)" } ?? "-") mask:\(layer.mask != nil)")
	for sub in (layer.sublayers ?? []).prefix(depth == 0 ? 60 : 6) { describe(sub, depth: depth + 1) }
}

extension NSView {
	/// The first view of that kind in it, looking deep.
	func firstDescendant<View: NSView>(_: View.Type) -> View? {
		for child in subviews {
			if let found = child as? View ?? child.firstDescendant(View.self) { return found }
		}
		return nil
	}
}

let failed = MainActor.assumeIsolated {
	Shots.all()
	if Run.wanted.contains("measure") { Measure.all() }
	return Run.wanted.contains("checks") ? Checks.all() : 0
}
exit(failed == 0 ? 0 : 1)
