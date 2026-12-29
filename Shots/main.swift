import AppKit
import OmpKit
import SwiftUI

// Draws the real windows of the app with made-up computers, offscreen, into pictures of the size of a window. Nothing
// shows on the screen: the window is never put there, and the app can never become active.
//   OmoiShots <folder> [state ...]

NSApplication.shared.setActivationPolicy(.prohibited)

let arguments = CommandLine.arguments.dropFirst()
guard let folder = arguments.first.map({ URL(filePath: $0, directoryHint: .isDirectory) }) else {
	print("usage: OmoiShots <folder> [state ...]")
	exit(2)
}
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let wanted = Set(arguments.dropFirst())

/// - Parameter then: what happens in the window once it is drawn, before the picture.
@MainActor func shoot(_ name: String, size: CGSize = CGSize(width: 1440, height: 900), _ make: () -> (Desk, Workspace), then: (NSWindow) -> Void = { _ in }) {
	guard wanted.isEmpty || wanted.contains(name) else { return }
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
		guard let frame = host.superview else { continue }
		guard let picture = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { continue }
		frame.cacheDisplay(in: frame.bounds, to: picture)
		let file = folder.appending(path: "\(name)-\(dark ? "dark" : "light").png")
		try? picture.representation(using: .png, properties: [:])?.write(to: file)
		print("wrote", file.lastPathComponent, picture.pixelsWide, "x", picture.pixelsHigh)
		window.close()
	}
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
