import Foundation
import Synchronization
import Testing

@testable import OmpKit

/// The user's own tmux keys: what each command does here, and keys typed before they are known going in their order.
@Test func eachCommandDoesWhatItSays() {
	#expect(TmuxKeys.action("kill-pane") == .closePane)
	#expect(TmuxKeys.action("kill-window") == .closeWindow)
	// A command with its own targets is asked about and runs as written.
	#expect(TmuxKeys.action("kill-pane -a") == .ending("kill-pane -a", question: "Close the other panes of this window?"))
	#expect(TmuxKeys.action(#"confirm-before -p "kill-pane #P? (y/n)" kill-pane"#) == .closePane)
	#expect(TmuxKeys.action(#"confirm-before -p "kill all?" kill-pane -a"#) == .ending("kill-pane -a", question: "Close the other panes of this window?"))
	if case .ending(let command, _) = TmuxKeys.action("respawn-pane -k") { #expect(command == "respawn-pane -k") } else { Issue.record("respawn-pane -k is asked about") }
	#expect(TmuxKeys.action("respawn-pane") == .tmux("respawn-pane"))
	#expect(TmuxKeys.action(##"command-prompt -I "#W" { rename-window "%%" }"##) == .rename)
	#expect(TmuxKeys.action("select-window -t :=3") == .window(3))
	#expect(TmuxKeys.action("select-window -t :3") == .window(3) && TmuxKeys.action("select-window -t 12") == .window(12))
	// A window of another session, or one by its name, is not one of these by its number.
	#expect(TmuxKeys.action("select-window -t work:3") == .unknown("select-window -t work:3"))
	#expect(TmuxKeys.action("select-window -t 1:3") == .unknown("select-window -t 1:3"))
	#expect(TmuxKeys.action("select-window -t :+") == .unknown("select-window -t :+"))
	#expect(TmuxKeys.action(#"new-window -c "$HOME""#) == .newWindow(#"new-window -c "$HOME""#))
	#expect(TmuxKeys.action("resize-pane -Z") == .zoomPane)
	#expect(TmuxKeys.action("set-option -g status off") == .unknown("set-option -g status off"))
	#expect(TmuxKeys.words(for: "split-window -h") == "split side by side")
	// Another pane is the app's; any other select-pane runs as written.
	#expect(TmuxKeys.action("select-pane -L") == .pane(.side(.left)) && TmuxKeys.action("select-pane -D") == .pane(.side(.down)))
	#expect(TmuxKeys.action("select-pane -t :.+") == .pane(.next) && TmuxKeys.action("select-pane -t :.-") == .pane(.previous))
	#expect(TmuxKeys.action("last-pane") == .pane(.last) && TmuxKeys.action("select-pane -m") == .tmux("select-pane -m"))
	#expect(TmuxKeys.words(for: "select-pane -U") == "go to a pane" && TmuxKeys.words(for: "last-pane") == "the pane before")
	#expect(TmuxKeys.words(for: "kill-pane") == "close the pane")
}

@Test func ctrlAndAltNameTheKey() {
	#expect(ScreenInput.text("C").modified(control: true, alt: false) == .key("C-c"))
	#expect(ScreenInput.text("f").modified(control: false, alt: true) == .key("M-f"))
	#expect(ScreenInput.key("Left").modified(control: true, alt: true) == .key("C-M-Left"))
	#expect(ScreenInput.text(" ").modified(control: true, alt: false) == .key("C-Space"))
	#expect(ScreenInput.text("ls").modified(control: true, alt: false) == .text("ls"))
	#expect(ScreenInput.text("x").modified(control: false, alt: false) == .text("x"))
}

@Test @MainActor func keysTypedBeforeTheBindingsGoInTheirOrder() async throws {
	let bindings = ##"{"prefix":"C-b","repeatTime":500,"keys":[{"key":"%","command":"split-window -h","repeat":false},{"key":"Left","command":"select-pane -L","repeat":true}]}"##
	let terminal = #"{"id":"s.1@1","server":"s.1","group":"0","index":0,"cwd":"/","activeAt":1,"layout":"a,80x24,0,0,1","panes":[{"id":"s.1@1%1","pid":5,"tty":"/dev/pts/1","active":true}]}"#
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], frame["do"] as? String == "bindings", let id = frame["id"] as? String else { return [] }
		return [#"{"t":"result","id":"\#(id)","data":\#(bindings)}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let keys = TmuxKeys()
	var (ran, passed): ([TmuxKeys.Action], [ScreenInput]) = ([], [])
	func type(_ input: ScreenInput) { if !keys.take(input, run: { ran.append($0) }, otherwise: { passed.append($0) }) { passed.append(input) } }

	// Before the keys are known, a key could be the prefix: everything waits, and goes in its order up to a key that acts;
	// what follows that one was typed for what showed before it.
	for input in [ScreenInput.text("a"), .key("C-b"), .text("%"), .text("x")] { type(input) }
	#expect(ran.isEmpty && passed.isEmpty)
	await keys.load(for: try JSONDecoder().decode(Terminal.self, from: Data(terminal.utf8)), from: remote)
	#expect(ran == [.tmux("split-window -h")] && passed == [.text("a")])
	#expect(keys.notice == "Not sent: what you typed after that key, before your tmux keys were read.")

	// A key bound with -r goes on without the prefix for a while; then keys are the program's again.
	type(.key("C-b"))
	type(.key("Left"))
	type(.key("Left"))
	#expect(ran.suffix(2) == [.pane(.side(.left)), .pane(.side(.left))])
	try await Task.sleep(for: .milliseconds(600))
	type(.key("Left"))
	#expect(passed.last == .key("Left"))

	// One that is none of the user's says so, and goes nowhere.
	type(.key("C-b"))
	type(.text("q"))
	#expect(keys.notice == "C-b q is not one of your tmux keys." && passed.last == .key("Left"))
	await remote.forget()
}

/// The keys are read again at each connection, since the user can change them; while they are read, the ones known before
/// go on, and they stay when they cannot be read.
@Test @MainActor func theKeysAreReadAgainAtEachConnection() async throws {
	let reads = Mutex(0)
	let terminal = #"{"id":"s.1@1","server":"s.1","group":"0","index":0,"cwd":"/","activeAt":1,"layout":"a,80x24,0,0,1","panes":[{"id":"s.1@1%1","pid":5,"tty":"/dev/pts/1","active":true}]}"#
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#]) { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], frame["do"] as? String == "bindings", let id = frame["id"] as? String else { return [] }
		let read = reads.withLock { reads in
			reads += 1
			return reads
		}
		guard read < 3 else { return [#"{"t":"result","id":"\#(id)","error":"tmux is not running"}"#] }
		return [#"{"t":"result","id":"\#(id)","data":{"prefix":"\#(read == 1 ? "C-b" : "C-a")","repeatTime":500,"keys":[]}}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let keys = TmuxKeys()
	let window = try JSONDecoder().decode(Terminal.self, from: Data(terminal.utf8))
	await keys.load(for: window, from: remote)
	#expect(keys.bindings?.prefix == "C-b")
	await keys.load(for: window, from: remote)
	#expect(keys.bindings?.prefix == "C-a")
	await keys.load(for: window, from: remote)
	#expect(keys.bindings?.prefix == "C-a" && reads.withLock { $0 } == 3)
	await remote.forget()
}
