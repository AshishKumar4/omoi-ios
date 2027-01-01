import Foundation
import Synchronization
import Testing

@testable import OmpKit

@Test func ctrlAndAltNameTheKey() {
	#expect(ScreenInput.text("C").modified(control: true, alt: false) == .key("C-c"))
	#expect(ScreenInput.text("f").modified(control: false, alt: true) == .key("M-f"))
	#expect(ScreenInput.key("Left").modified(control: true, alt: true) == .key("C-M-Left"))
	#expect(ScreenInput.text(" ").modified(control: true, alt: false) == .key("C-Space"))
	#expect(ScreenInput.text("ls").modified(control: true, alt: false) == .text("ls"))
	#expect(ScreenInput.text("x").modified(control: false, alt: false) == .text("x"))
}

/// The user's own tmux keys, read by the shared core, whose tests say what each command does: keys typed before they are
/// known go in their order.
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

	// Before the keys are known, text goes at once. A key that could be the prefix waits, and what follows it: it goes in
	// its order up to a key that acts; what follows that one was typed for what showed before it.
	for input in [ScreenInput.text("a"), .key("Enter"), .key("C-b"), .text("%"), .text("x")] { type(input) }
	#expect(ran.isEmpty && passed == [.text("a"), .key("Enter")])
	await keys.load(for: try JSONDecoder().decode(Terminal.self, from: Data(terminal.utf8)), from: remote)
	#expect(ran == [.tmux("split-window -h")] && passed == [.text("a"), .key("Enter")])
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

/// On a slow line nothing typed waits for the keys for long, and the next terminal has those read before, also after the
/// app started again.
@Test @MainActor func theKeysHoldNothingUp() async throws {
	let terminal = { (server: String) in
		let json = #"{"id":"\#(server)@1","server":"\#(server)","group":"0","index":0,"cwd":"/","activeAt":1,"layout":"a,80x24,0,0,1","panes":[{"id":"\#(server)@1%1","pid":5,"tty":"/dev/pts/1","active":true}]}"#
		return try JSONDecoder().decode(Terminal.self, from: Data(json.utf8))
	}
	let answers = Mutex(false)
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[]}"#]) { data in
		guard answers.withLock({ $0 }), let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], frame["do"] as? String == "bindings", let id = frame["id"] as? String else { return [] }
		return [#"{"t":"result","id":"\#(id)","data":{"prefix":"C-a","repeatTime":500,"keys":[]}}"#]
	}
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	let first = TmuxKeys()
	var passed: [ScreenInput] = []
	func type(_ input: ScreenInput, _ keys: TmuxKeys) { if !keys.take(input, run: { _ in }, otherwise: { passed.append($0) }) { passed.append(input) } }
	let reading = Task { await first.load(for: try terminal("s.1"), from: remote) }
	for input in [ScreenInput.text("l"), .key("C-c"), .text("s")] { type(input, first) }
	#expect(passed == [.text("l")])
	try await until("the patience", seconds: 5) { passed == [.text("l"), .key("C-c"), .text("s")] }
	reading.cancel()

	answers.withLock { $0 = true }
	try await TmuxKeys().load(for: terminal("s.1"), from: remote)
	// Known from before, also for another server: the prefix is one at once, while they are read.
	let next = TmuxKeys()
	answers.withLock { $0 = false }
	let again = Task { await next.load(for: try terminal("s.2"), from: remote) }
	try await until("those known") { next.bindings?.prefix == "C-a" }
	type(.key("C-a"), next)
	#expect(next.isPrefixed && passed.count == 3)
	again.cancel()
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
