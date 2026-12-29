#if DEBUG
	import OmpKit
	import OmpRpc
	import SwiftUI

	/// One state of the design, chosen with OMP_DEMO: home, chat, text, think, done, open, island.
	struct DemoScreen: View {
		let name: String
		private let remote: Remote
		/// The app makes its views anew at will; the made-up sessions stay.
		private static var made: Remote?

		init(_ name: String) {
			self.name = name
			remote = Self.made ?? Demo.remote(name)
			Self.made = remote
		}

		var body: some View {
			switch name {
			case "home": MainTabs(remote: remote)
			case "controls": ControlsSheet(remote: remote, session: remote.session(2))
			case "agents": AgentsScreen(remote: remote, session: remote.session(2), first: nil)
			case "usage": MainTabs(remote: remote, place: .usage)
			case "settings": MainTabs(remote: remote, place: .settings)
			case "themes": NavigationStack { ThemeGallery() }
			default: NavigationStack { ChatStage(remote: remote, session: remote.session(2)) }
			}
		}
	}
#endif
