import AppKit
import OmpKit
import SwiftUI

@main
struct OmoiApp: App {
	@NSApplicationDelegateAdaptor private var quitting: Quitting
	private let desk = Desk.shared
	private let look = Look.shared

	init() {
		// What the connections do, for a measure of how fast the Mac gets back to its computers.
		LinkLog.write(to: URL.libraryDirectory.appending(path: "Logs/Omoi/link.log"))
	}

	var body: some Scene {
		WindowGroup("Omoi", id: "desk") {
			DeskWindow(desk: desk)
				.tint(.accent)
				.preferredColorScheme(look.mode.scheme)
				.task { await desk.start() }
				.onChange(of: desk.computers.first?.remote.theme) { _, theme in if let theme { look.pc = theme } }
		}
		// The slim bar: the title is the toolbar's own line, with the project quietly beside it.
		.windowToolbarStyle(.unifiedCompact(showsTitle: false))
		.defaultSize(width: 1280, height: 820)
		.commands {
			DeskCommands(desk: desk)
			ToolbarCommands()
		}

		Window("Keyboard Shortcuts", id: "shortcuts") {
			ShortcutsView().preferredColorScheme(look.mode.scheme)
		}
		.windowResizability(.contentSize)

		Settings {
			SettingsView(desk: desk).preferredColorScheme(look.mode.scheme)
		}
	}
}

/// What is written and not sent yet is on disk before the app ends: a message typed just before ⌘Q is still there at
/// the next start.
final class Quitting: NSObject, NSApplicationDelegate {
	private var outside: Outside?

	func applicationDidFinishLaunching(_: Notification) { outside = Outside(desk: .shared) }

	func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
		// What could still be undone is not ended: at once, before anything waits.
		MainActor.assumeIsolated { Desk.shared.closing.cancelAll() }
		Task { @MainActor in
			await Desk.shared.save()
			NSApp.reply(toApplicationShouldTerminate: true)
		}
		return .terminateLater
	}
}
