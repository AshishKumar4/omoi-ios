import OmpKit
import SwiftUI

@main
struct OmoiApp: App {
	private let desk = Desk.shared
	private let look = Look.shared

	var body: some Scene {
		WindowGroup("Omoi", id: "desk") {
			DeskWindow(desk: desk)
				.tint(.accent)
				.preferredColorScheme(look.mode.scheme)
				.task { await desk.start() }
				.onChange(of: desk.computers.first?.remote.theme) { _, theme in if let theme { look.pc = theme } }
		}
		.windowStyle(.hiddenTitleBar)
		.defaultSize(width: 1280, height: 820)
		.commands { DeskCommands(desk: desk) }

		Settings {
			SettingsView(desk: desk).preferredColorScheme(look.mode.scheme)
		}
	}
}
