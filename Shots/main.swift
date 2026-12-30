import AppKit
import OmpKit
import SwiftUI

// Draws the real windows of the app with made-up computers, offscreen, into pictures of the size of a window. Nothing
// shows on the screen: the window is never put there, and the app can never become active.
//   OmoiShots <folder> [state ...]

NSApplication.shared.setActivationPolicy(.prohibited)

/// Where the pictures go, and which states are drawn: all when none is named.
enum Run {
	static let arguments = CommandLine.arguments.dropFirst()
	static let folder = arguments.first.map { URL(filePath: $0, directoryHint: .isDirectory) }
	static let wanted = Set(arguments.dropFirst())
}

guard let folder = Run.folder else {
	print("usage: OmoiShots <folder> [state ...]")
	exit(2)
}
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

/// - Parameter then: what happens in the window once it is drawn, before the picture.
@MainActor func shoot(_ name: String, size: CGSize = CGSize(width: 1440, height: 900), _ make: () -> (Desk, Workspace), then: (NSWindow) -> Void = { _ in }) {
	guard let folder = Run.folder, Run.wanted.isEmpty || Run.wanted.contains(name) else { return }
	for dark in [true, false] {
		let (desk, workspace) = make()
		let host = NSHostingView(rootView: DeskWindow(desk: desk, workspace: workspace).tint(.accent))
		let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
		window.titlebarAppearsTransparent = true
		window.titleVisibility = .hidden
		window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
		window.contentView = host
		window.setContentSize(size)
		// Long enough for what is fetched and laid out after the first pass.
		for _ in 0..<6 {
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.25)
		}
		then(window)
		for _ in 0..<4 {
			window.displayIfNeeded()
			RunLoop.main.run(until: .now + 0.25)
		}
		for computer in desk.computers {
			let remote = computer.remote
			print(name, computer.id, remote.state, "current:", remote.isCurrent, "sessions:", remote.sessions.count, "terminals:", remote.terminals.count)
		}
		guard let frame = host.superview else { continue }
		for (way, picture) in [("layer", layerPicture(of: frame, scale: window.backingScaleFactor)), ("cache", cachedPicture(of: frame))] {
			guard let picture else { continue }
			let file = folder.appending(path: "\(name)-\(dark ? "dark" : "light")\(way == "layer" ? "" : "-cache").png")
			try? picture.representation(using: .png, properties: [:])?.write(to: file)
			print("wrote", file.lastPathComponent, picture.pixelsWide, "x", picture.pixelsHigh)
		}
		window.close()
	}
}

/// What the view draws itself; layers whose contents SwiftUI sets directly are missing.
@MainActor func cachedPicture(of view: NSView) -> NSBitmapImageRep? {
	guard let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
	view.cacheDisplay(in: view.bounds, to: picture)
	return picture
}

/// The layer tree as it would be composited: also what SwiftUI puts into layers itself.
@MainActor func layerPicture(of view: NSView, scale: CGFloat) -> NSBitmapImageRep? {
	guard let layer = view.layer else { return nil }
	let size = view.bounds.size
	guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
		let context = NSGraphicsContext(bitmapImageRep: picture)?.cgContext
	else { return nil }
	context.scaleBy(x: scale, y: scale)
	if layer.isGeometryFlipped || view.isFlipped {
		context.translateBy(x: 0, y: size.height)
		context.scaleBy(x: 1, y: -1)
	}
	layer.render(in: context)
	return picture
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

MainActor.assumeIsolated {
	Shots.all()
}
exit(0)
