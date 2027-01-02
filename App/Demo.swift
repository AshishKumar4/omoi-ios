#if DEBUG
	import OmpKit
	import OmpRpc
	import SwiftUI

	/// One state of the design, chosen with OMP_DEMO: home, chat, back, back-home, replied, feedback, comments, stopped, hours, text, formulas, think, done, open, island, new, rename;
	/// terminals, terminal, terminal-wide, terminal-panes, terminal-top; file-pdf, file-markdown, file-code, files.
	struct DemoScreen: View {
		let name: String
		private let remote: Remote
		/// The app makes its views anew at will; the made-up sessions stay.
		private static var made: Remote?

		init(_ name: String) {
			self.name = name
			remote = Self.made ?? (name.hasPrefix("terminal") ? Self.computer() : Demo.remote(name))
			Self.made = remote
		}

		/// A made-up PC on the wire, with terminals and their screens: they go through the same decoding and drawing as
		/// real ones.
		private static func computer() -> Remote {
			let remote = Remote(name: "studio", copy: "demo-terminals", connection: Connection(watching: []) { Scripted.link(phone: true) })
			remote.followsTerminals = true
			Task { await remote.start() }
			return remote
		}

		var body: some View {
			switch name {
			case "home": MainTabs(remote: remote)
			// In a conversation, another session answers.
			case "replied":
				NavigationStack { ChatStage(remote: remote, session: remote.session(2)) }
					.task {
						try? await Task.sleep(for: .seconds(1))
						remote.demo(3, replies: "The best schedule is **cosine with a floor of 0.02**. It beats the linear one by 4 %. Shall I start the long run with it?")
					}
			// The app comes back after two hours: what shows is from then.
			case "back":
				NavigationStack { ChatStage(remote: remote, session: remote.session(2)) }
					.onAppear { remote.demo(comesBackSince: .now - 2 * 3600) }
			case "feedback":
				NavigationStack { ChatStage(remote: remote, session: remote.session(2)) }
					.onAppear { Demo.comments(in: remote) }
			// Comments wait beside the message field, for the next message.
			case "comments":
				NavigationStack { ChatStage(remote: remote, session: remote.session(2)) }
					.onAppear {
						let comments = Comments.of(remote.session(2).commented)
						guard comments.all.isEmpty else { return }
						for (text, comment) in [("Every test starts its own `sharp` worker pool.", "Which of them need their own?"), ("Nothing outside the tests has to change", "Good, keep it that way")] {
							comments.add(comment, on: Passage(text: text, isPlain: false, block: nil, source: nil, row: nil))
						}
					}
			case "stopped":
				NavigationStack { ChatStage(remote: remote, session: remote.session(3)) }
					.onAppear { Demo.stopped(in: remote) }
			// An agent that read pictures.
			case "pictures":
				NavigationStack { ChatStage(remote: remote, session: remote.session(2)) }
					.onAppear { Demo.pictures(in: remote) }
			case "hours":
				NavigationStack { ChatStage(remote: remote, session: remote.session(4)) }
					.onAppear { Demo.hours(in: remote) }
			case "back-home": MainTabs(remote: remote).onAppear { remote.demo(comesBackSince: .now - 2 * 3600) }
			case "controls": ControlsSheet(remote: remote, session: remote.session(2)) { _ in }
			case "agents": AgentsScreen(remote: remote, session: remote.session(2), first: nil)
			case "usage": MainTabs(remote: remote, place: .usage)
			// What is new, the folders used most first.
			case "new": NewSessionSheet(remote: remote) { _ in }
			// A session named anew, by a long touch on it.
			case "rename": NavigationStack { HomeStage(remote: remote, path: .constant([]), naming: remote.sessions.first { $0.pid == 2 }) {} }
			case "settings": MainTabs(remote: remote, place: .settings)
			case "themes": NavigationStack { ThemeGallery() }
			case "terminals": MainTabs(remote: remote)
			// Started here: the phone's size, the keyboard up.
			case "terminal": NavigationStack { TerminalStage(remote: remote, terminalID: "@4", paneID: nil, startedHere: true) }
			// One of the PC, wider than the phone: looked at as it is.
			case "terminal-wide": NavigationStack { TerminalStage(remote: remote, terminalID: "@1", paneID: nil, startedHere: false) }
			case "terminal-panes": NavigationStack { TerminalStage(remote: remote, terminalID: "@2", paneID: nil, startedHere: false) }
			case "terminal-top": NavigationStack { TerminalStage(remote: remote, terminalID: "@2", paneID: "%3", startedHere: false) }
			// Files the conversation names, each a page of its own, and the folder of the session.
			case "file-pdf": NavigationStack { FilePage(remote: remote, path: "/home/a/media/timings.pdf", lines: nil) }
			case "file-markdown": NavigationStack { FilePage(remote: remote, path: "/home/a/media/REPORT.md", lines: nil) }
			case "file-code": NavigationStack { FilePage(remote: remote, path: "/home/a/media/packages/media/test/pool.ts", lines: 6...9) }
			case "files": NavigationStack { FolderPage(remote: remote, path: "/home/a/media") }
			default: NavigationStack { ChatStage(remote: remote, session: remote.session(2)) }
			}
		}
	}
#endif
