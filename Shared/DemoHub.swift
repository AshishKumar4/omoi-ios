#if DEBUG
	import Foundation
	import OmpKit
	import Synchronization

	/// A made-up computer on the wire: it answers as `omp remote stdio` does, with terminals and the steps of their screens,
	/// so that the pictures go through the same decoding, routing and drawing as a real one.
	nonisolated final class ScriptedLink: Link, Sendable {
		private struct Queue {
			var frames: [Data] = []
			var waiting: CheckedContinuation<Data?, Never>?
			var isClosed = false
		}

		private let queue = Mutex(Queue())
		/// Everything the app sent, in its order: the checks of the Mac app read it.
		private let received = Mutex<[Data]>([])
		var sent: [Data] { received.withLock { $0 } }
		private let first: [String]
		/// The steps of each pane's screen, with `VIEW` for the name of the view.
		private let screens: [String: [String]]
		/// Whether its sessions answer a follow, each with a conversation "s" and its process, empty so far.
		private let follows: Bool

		init(first: [String], screens: [String: [String]], follows: Bool = false) {
			(self.first, self.screens, self.follows) = (first, screens, follows)
		}

		func open() async throws {
			for frame in first { yield(Data(frame.utf8)) }
		}

		/// A frame of the computer, as it changes: for the checks of the Mac app.
		func push(_ frame: String) { yield(Data(frame.utf8)) }

		/// The answers to these ops wait until they are let go: what the app does before the computer answered.
		private let held = Mutex<(ops: Set<String>, answers: [Data])>((ops: [], answers: []))

		func hold(_ op: String) { _ = held.withLock { $0.ops.insert(op) } }

		func letGo() {
			let answers = held.withLock { held in
				defer { held = (ops: [], answers: []) }
				return held.answers
			}
			for answer in answers { yield(answer) }
		}

		private func yield(_ frame: Data) {
			let waiting = queue.withLock { queue in
				defer { queue.waiting = nil }
				if queue.waiting == nil { queue.frames.append(frame) }
				return queue.waiting
			}
			waiting?.resume(returning: frame)
		}

		func send(_ json: Data) async throws {
			received.withLock { $0.append(json) }
			guard let frame = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return }
			var answers: [Data] = []
			if frame["op"] as? String == "view", let view = frame["v"] as? String, let pane = (frame["pane"] as? [String: Any])?["id"] as? String {
				// A view that gives the window its size gets it, as tmux would.
				let size = frame["sizes"] as? Bool == true ? (frame["columns"] as? Int, frame["rows"] as? Int) : (nil, nil)
				for step in screens[pane] ?? [] {
					var step = step.replacing("VIEW", with: view)
					if case let (columns?, rows?) = size { step = step.replacing(/"size":\[\d+,\d+\]/, with: #""size":[\#(columns),\#(rows)]"#) }
					answers.append(Data(step.utf8))
				}
			} else if let id = frame["id"] as? String {
				let data = frame["op"] as? String == "terminal" && frame["do"] as? String == "bindings" ? Scripted.bindings : "{}"
				answers.append(Data(#"{"t":"result","id":"\#(id)","data":\#(data)}"#.utf8))
			} else if follows, let pid = frame["s"] as? Int, let command = frame["f"] as? [String: Any], command["type"] as? String == "follow", let id = command["id"] as? String {
				answers.append(Data(#"{"s":\#(pid),"f":{"type":"response","id":"\#(id)","command":"follow","success":true,"data":{"entries":[],"reset":true,"hasMore":false,"status":{"sessionId":"s\#(pid)"}}}}"#.utf8))
			}
			let isHeld = held.withLock { held in
				guard let op = frame["op"] as? String, held.ops.contains(op) else { return false }
				held.answers += answers
				return true
			}
			if !isHeld { for answer in answers { yield(answer) } }
		}

		func receive() async throws -> Data {
			let next: Data? = await withCheckedContinuation { waiting in
				let ready: Data?? = queue.withLock { queue in
					if !queue.frames.isEmpty { return .some(queue.frames.removeFirst()) }
					if queue.isClosed { return .some(nil) }
					queue.waiting = waiting
					return nil
				}
				if let ready { waiting.resume(returning: ready) }
			}
			guard let next else { throw LinkError.disconnected }
			return next
		}

		func answers(within _: Double) async -> Bool { true }

		func close() {
			let waiting = queue.withLock { queue in
				queue.isClosed = true
				defer { queue.waiting = nil }
				return queue.waiting
			}
			waiting?.resume(returning: nil)
		}
	}

	/// What the made-up computer shows: its sessions, terminals and screens.
	nonisolated enum Scripted {
		static let bindings = ##"{"prefix":"C-b","repeatTime":500,"keys":[{"key":"c","command":"new-window -c \"$HOME\"","repeat":false},{"key":"%","command":"split-window -h","repeat":false},{"key":"\"","command":"split-window","repeat":false},{"key":"Left","command":"select-pane -L","repeat":true},{"key":"z","command":"resize-pane -Z","repeat":false},{"key":"x","command":"confirm-before -p \"kill-pane #P? (y/n)\" kill-pane","repeat":false},{"key":",","command":"command-prompt -I \"#W\" { rename-window \"%%\" }","repeat":false},{"key":"n","command":"next-window","repeat":false},{"key":"p","command":"previous-window","repeat":false},{"key":"0","command":"select-window -t :=0","repeat":false},{"key":"w","command":"choose-tree -Zw","repeat":false},{"key":"[","command":"copy-mode","repeat":false},{"key":"d","command":"detach-client","repeat":false},{"key":"o","command":"select-pane -t :.+","repeat":false}]}"##

		/// The providers a made-up computer adds accounts of. Never a real account: every address is example.com.
		static let providers = #"[{"id":"anthropic","name":"Claude","signIn":true,"key":true},{"id":"openai-codex","name":"Codex","signIn":true,"key":false},{"id":"antigravity-cli","name":"agy","signIn":true,"key":false,"warning":"Google does not support this use of its subscription. It may limit or close an account that is used this way."},{"id":"github-copilot","name":"Copilot","signIn":true,"key":false},{"id":"xai-oauth","name":"Grok","signIn":true,"key":true}]"#

		/// A sign-in that came as far as the code to bring back from the provider's page.
		static let signInSteps: [SignInStep] = try! JSONDecoder().decode(
			[SignInStep].self,
			from: Data(#"[{"kind":"open","url":"https://example.com/sign-in","instructions":"Sign in with the account to add, then copy the code the page shows."},{"kind":"paste","message":"Paste the code, or the address the browser ended on."}]"#.utf8),
		)

		/// An account being added on the made-up computer: its answer, with the steps it has come to.
		@MainActor static func started(on remote: Remote) -> Data {
			remote.demo(signIn: "demo", steps: signInSteps)
			return Data(#"{"signIn":"demo"}"#.utf8)
		}

		/// The code brought back: the made-up computer added the account.
		@MainActor static func answered(on remote: Remote) -> Data {
			let added = try! JSONDecoder().decode(SignInStep.self, from: Data(#"{"kind":"done","account":{"provider":"antigravity-cli","label":"new@example.com"}}"#.utf8))
			remote.demo(signIn: "demo", steps: signInSteps + [added])
			return Data("{}".utf8)
		}

		/// - Parameters:
		///   - phone: with a window started on a phone as well, which takes the phone's size.
		///   - conversations: its sessions tell their conversations, "s" and their process each, and can be followed: one let go is
		///     known again.
		static func link(phone: Bool = false, conversations: Bool = false) -> ScriptedLink {
			let now = Date.now.timeIntervalSince1970 * 1000
			let sessions = """
				{"t":"sessions","sessions":[{"pid":11,"name":"checkout","tty":"/dev/pts/11","title":"💳 checkout: Fix the retry bug","project":"/home/a/shop","status":"working","doing":"bash","line":"bun test payments","since":\(now - 120_000),"runningAgents":0,"controllable":true,"model":"Opus 5.6"},{"pid":12,"name":"docs","tty":"/dev/pts/12","title":"📚 docs: Read the old pages","project":"/home/a/docs","status":"idle","since":\(now - 3_600_000),"runningAgents":0,"controllable":true}],"theme":{"dark":"titanium","light":"light"}}
				"""
			let terminals = """
				{"t":"terminals","terminals":[\
				{"id":"@1","server":"default.100","group":"work","index":1,"name":"logs","command":"journalctl -f","cwd":"/home/a/shop","activeAt":\(now - 60_000),"layout":"a1b2,100x30,0,0,1","panes":[{"id":"%1","pid":101,"tty":"/dev/pts/1","active":true}]},\
				{"id":"@2","server":"default.100","group":"work","index":2,"name":"build","cwd":"/home/a/shop","activeAt":\(now - 300_000),"layout":"c3d4,100x30,0,0{50x30,0,0,2,49x30,51,0,3}","panes":[{"id":"%2","pid":102,"tty":"/dev/pts/2","active":true},{"id":"%3","pid":103,"tty":"/dev/pts/3","active":false}]},\
				{"id":"@3","server":"default.100","group":"work","index":3,"name":"checkout","cwd":"/home/a/shop","activeAt":\(now - 120_000),"layout":"e5f6,100x30,0,0,11","panes":[{"id":"%11","pid":111,"tty":"/dev/pts/11","active":true}]}\
				\(phone ? #",{"id":"@4","server":"default.100","group":"shop","index":0,"cwd":"/home/a/shop","activeAt":\#(now - 20_000),"layout":"a0a0,44x30,0,0,4","panes":[{"id":"%4","pid":104,"tty":"/dev/pts/4","active":true}]}"# : "")]}
				"""
			let ready = #"{"t":"ready","name":"studio","v":1,"features":["terminals"],"home":"/home/a"}"#
			let listed = conversations ? sessions.replacing(/"pid":(\d+)/) { "\($0.output.0),\"sessionId\":\"s\($0.output.1)\"" } : sessions
			return ScriptedLink(first: [ready, listed, terminals], screens: ["%1": log(), "%2": shell(), "%3": top(), "%11": shell(), "%4": phoneShell()], follows: conversations)
		}

		/// A log as journalctl writes it: times, a service in its color, and what went wrong in yellow.
		private static func log() -> [String] {
			let routes = ["POST /charge 200 88ms", "GET /orders 200 9ms", "GET /cart 200 12ms", "worker: 41 jobs done", "POST /refund 409 31ms"]
			var rows: [String] = []
			for index in 0..<26 {
				let route = routes[(index * 7 + index / 3) % routes.count]
				let time = String(format: "14:%02d:%02d", 20 + index / 3, (index * 17) % 60)
				let style = route.contains("409") ? 3 : 0
				rows.append(#"[\#(index),["\#(time) ",1,"shop",2," \#(route)",\#(style)]]"#)
			}
			return [#"{"v":"VIEW","n":1,"size":[100,30],"styles":{"1":{"f":8},"2":{"f":6},"3":{"f":3,"a":"b"}},"rows":[\#(rows.joined(separator: ","))],"cursor":[26,0,2,true],"lines":[0,0]}"#]
		}

		/// A shell: a prompt in color, a listing, a long line that wraps, wide characters.
		private static func shell() -> [String] {
			let rows = [
				#"[0,["a@studio",1," ",0,"~/shop",2," $ ls -la"]]"#,
				#"[1,["total 48"]]"#,
				#"[2,["drwxr-xr-x  6 a  staff   192 Dec 29 09:12 ",0,"src",3]]"#,
				#"[3,["-rw-r--r--  1 a  staff  1204 Dec 29 09:10 package.json"]]"#,
				#"[4,["-rwxr-xr-x  1 a  staff   880 Dec 29 09:02 ",0,"deploy.sh",4]]"#,
				#"[5,["a@studio",1," ",0,"~/shop",2," $ bun test payments"]]"#,
				#"[6,["✓",4," charge keeps one key per try ",0,"[2.1ms]",5]]"#,
				#"[7,["✓",4," refund needs the old chargeId ",0,"[0.8ms]",5]]"#,
				#"[8,["✗",6," a repeated request cannot charge twice"]]"#,
				#"[9,["  expected 1 charge, got 2: the second try reached the provider before the first one had its answer, so"]]"#,
				#"[10,["the key did not match",0],true]"#,
				#"[11,["87 pass",4,"  ",0,"1 fail",6,"  ",0,"日本語",7," ",0,[ "e\u0301" ],0]]"#,
				#"[12,["a@studio",1," ",0,"~/shop",2," $ "]]"#,
			]
			return [#"{"v":"VIEW","n":1,"size":[100,30],"styles":{"1":{"f":2,"a":"b"},"2":{"f":4},"3":{"f":12,"a":"b"},"4":{"f":10},"5":{"f":8},"6":{"f":9,"a":"b"},"7":{"w":2,"f":13}},"rows":[\#(rows.joined(separator: ","))],"cursor":[12,15,6,true],"lines":[0,0]}"#]
		}

		/// A shell as narrow as a phone: what changed, and the tests.
		private static func phoneShell() -> [String] {
			let rows = [
				#"[0,["a@studio",1," ",0,"~/shop",2," $ git status"]]"#,
				#"[1,["On branch fix-retry"]]"#,
				#"[2,["Changes not staged for commit:"]]"#,
				#"[3,["  modified:   src/charge.ts",6]]"#,
				#"[4,["  modified:   test/charge.test.ts",6]]"#,
				#"[5,["a@studio",1," ",0,"~/shop",2," $ bun test charge"]]"#,
				#"[6,["✓",4," charge keeps one key per try ",0,"2ms",5]]"#,
				#"[7,["✓",4," refund needs the old chargeId ",0,"1ms",5]]"#,
				#"[8,["✓",4," a repeated request cannot charge"]]"#,
				#"[9,["twice ",0,"3ms",5],true]"#,
				#"[10,["3 pass",4,"  0 fail"]]"#,
				#"[11,["a@studio",1," ",0,"~/shop",2," $ "]]"#,
			]
			return [#"{"v":"VIEW","n":1,"size":[44,30],"styles":{"1":{"f":2,"a":"b"},"2":{"f":4},"4":{"f":10},"5":{"f":8},"6":{"f":9}},"rows":[\#(rows.joined(separator: ","))],"cursor":[11,18,6,true],"lines":[0,0]}"#]
		}

		/// A program on the alternate screen, with grounds of color.
		private static func top() -> [String] {
			var rows = [#"[0,["  PID  CPU%  MEM   COMMAND                                  ",1]]"#]
			let tasks = [("4120", "38.2", "1.2G", "bun test payments"), ("3011", "12.0", "640M", "omp"), ("2210", "4.1", "220M", "postgres"), ("1102", "0.3", "80M", "journalctl -f")]
			for (index, task) in tasks.enumerated() {
				rows.append(#"[\#(index + 1),[" \#(task.0)  \#(task.1)  \#(task.2)  \#(task.3)",\#(index == 0 ? 2 : 0)]]"#)
			}
			return [#"{"v":"VIEW","n":1,"size":[49,30],"styles":{"1":{"f":0,"b":2},"2":{"f":3}},"rows":[\#(rows.joined(separator: ","))],"cursor":[0,0,2,false],"modes":{"alternate":true,"mouse":"click"},"lines":[0,0]}"#]
		}
	}
#endif
