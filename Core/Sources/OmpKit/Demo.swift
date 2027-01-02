#if DEBUG
	import Foundation
	import OmpRpc

	/// Sessions without a PC, to look at the design. Their conversations are the shared core's, fed the frames a computer
	/// would send, so what shows is what the core makes of them.
	extension Remote {
		public convenience init(demo sessions: [HubSession], usage: Usage, name: String = "workstation") {
			self.init(name: name, copy: "demo-\(name)", connection: Connection(watching: []) { throw LinkError.disconnected })
			state = .online
			isCurrent = true
			show(sessions)
			self.usage = usage
		}

		/// What the computer can do beyond sessions.
		public func demo(features: [String], home: String) {
			self.features.formUnion(features)
			self.home = home
		}

		/// Terminals as the computer lists them, and that it can tell them.
		public func demo(terminals: [Terminal]) {
			features.insert("terminals")
			TerminalListChange(terminals: terminals).apply(to: &terminalList)
		}

		/// A computer that adds accounts of these providers.
		public func demo(providers: [Provider]) {
			features.insert("accounts")
			self.providers = providers
		}

		/// The steps an account being added has come to.
		public func demo(signIn: String, steps: [SignInStep]) { signIns[signIn] = steps }

		/// A session answers the owner now.
		public func demo(_ pid: Int, replies text: String) {
			show(sessions.map { session in
				guard session.pid == pid else { return session }
				var session = session
				session.reply = HubSession.Reply(at: Date.now.timeIntervalSince1970 * 1000, text: text)
				return session
			})
		}

		/// A computer that cannot be reached, and why.
		public func demo(away reason: String) {
			state = .refused(reason)
			isCurrent = false
			problem = reason
		}

		/// The connection is gone since `asOf`, and the app comes back to the computer.
		public func demo(comesBackSince since: Date) {
			heardAt = since
			receive(.state(.connecting))
		}

		/// An open session as its follow brings it: its entries and status (JSON as the computer writes them), the reply
		/// being written, and the output of tools that run.
		/// - Parameter conversation: its id, where the made-up computer's list tells one.
		public func demo(_ pid: Int, conversation: String? = nil, entries: String, status: String, reply: [(BlockKind, String)]?, tools: [String: String], hasMore: Bool = false) {
			let session = Session(pid: pid, sessionId: conversation, connection: Connection(watching: []) { throw LinkError.disconnected }, copy: LocalCopy(id: "demo-\(name)"))
			open[pid] = session
			Self.statuses[ObjectIdentifier(self), default: [:]][pid] = status
			answers(pid)
			demo(pid, #"{"type":"snapshot","snapshot":{"entries":\#(entries),"reset":true,"hasMore":\#(hasMore),"status":\#(status)}}"#)
			// As a client that comes (back) to it gets it: the reply begins anew, whole.
			Self.replies[ObjectIdentifier(self), default: [:]][pid] = nil
			demo(pid, reply: reply)
			for (call, output) in tools.sorted(by: { $0.key < $1.key }) {
				demo(pid, #"{"type":"tool","toolCallId":\#(Self.json(call)),"output":\#(Self.json(output))}"#)
			}
		}

		/// The commands of an open session, by name, as it lists them.
		public func demo(_ pid: Int, commands names: [String]) {
			open[pid]?.commands = names.map { Wire.AvailableSlashCommand(name: $0, source: .builtin) }
		}

		/// What the computer tells of an open session later.
		public func demo(_ pid: Int, status: String) {
			demo(pid, #"{"type":"status","status":\#(status)}"#)
		}

		/// A page of earlier entries comes in above those of an open session, as the core asks for it.
		public func demo(_ pid: Int, earlier entries: String, hasMore: Bool) {
			guard let session = open[pid] else { return }
			answers(pid, page: #"{"entries":\#(entries),"leafId":null,"hasMore":\#(hasMore)}"#)
			Task { _ = await session.conversation.loadOlder() }
		}

		/// What an open session answers, as one the computer follows: nothing is new since, a message is taken, and `page`
		/// is the one above.
		private func answers(_ pid: Int, page: String? = nil) {
			struct Command: Decodable { var type: String }
			let status = Self.statuses[ObjectIdentifier(self)]?[pid] ?? "{}"
			open[pid]?.platform.demoAnswer = { command in
				guard let type = (try? JSONDecoder().decode(Command.self, from: command))?.type else { return nil }
				let data: String? = switch type {
				case "follow": #"{"entries":[],"reset":false,"hasMore":false,"status":\#(status)}"#
				case "get_history_page": page
				case "prompt": "{}"
				default: nil
				}
				return data.map { Data(#"{"s":\#(pid),"f":{"type":"response","command":"\#(type)","success":true,"data":\#($0)}}"#.utf8) }
			}
		}

		/// The conversation of an open session as the computer sends it again, whole, with the status it had.
		public func demo(_ pid: Int, snapshot entries: String) {
			let status = Self.statuses[ObjectIdentifier(self)]?[pid] ?? "{}"
			demo(pid, #"{"type":"snapshot","snapshot":{"entries":\#(entries),"reset":true,"hasMore":false,"status":\#(status)}}"#)
			Self.replies[ObjectIdentifier(self), default: [:]][pid] = nil
		}

		/// Entries an open session writes now, after the others.
		public func demo(_ pid: Int, written entries: String) {
			let written = try! JSONSerialization.jsonObject(with: Data(entries.utf8)) as! [Any]
			for entry in written {
				demo(pid, #"{"type":"entry","entry":\#(String(decoding: try! JSONSerialization.data(withJSONObject: entry), as: UTF8.self))}"#)
			}
		}

		/// The reply an open session writes now, block by block; none ends it. One that goes on from the reply it was given
		/// last comes as what it adds, as the wire sends a reply being written; any other begins anew, whole.
		public func demo(_ pid: Int, reply: [(BlockKind, String)]?) {
			let was = Self.replies[ObjectIdentifier(self)]?[pid]
			Self.replies[ObjectIdentifier(self), default: [:]][pid] = reply
			guard let reply else { return demo(pid, #"{"type":"live","phase":"end"}"#) }
			func begin(_ kind: BlockKind, _ text: String) {
				switch kind {
				case .thinking: demo(pid, #"{"type":"live","phase":"thinking","thinking":\#(Self.json(text))}"#)
				case .text: demo(pid, #"{"type":"live","phase":"text","text":\#(Self.json(text))}"#)
				case .call: demo(pid, #"{"type":"live","phase":"tool","tool":"bash","code":\#(Self.json(text))}"#)
				}
			}
			guard let was, let added = Self.added(to: was, in: reply) else {
				demo(pid, #"{"type":"live","phase":"start"}"#)
				for (kind, text) in reply { begin(kind, text) }
				return
			}
			if !added.isEmpty { demo(pid, #"{"type":"live","\#(was[was.count - 1].0 == .thinking ? "thinking" : "text")":\#(Self.json(added))}"#) }
			for (kind, text) in reply[was.count...] { begin(kind, text) }
		}

		/// What `reply` adds to the last block of `was`, where it goes on from it: the blocks before that one the same, that
		/// one's text longer (not a call's, whose code comes whole), and blocks after it, if any, new.
		private static func added(to was: [(BlockKind, String)], in reply: [(BlockKind, String)]) -> String? {
			guard let last = was.last, last.0 != .call, reply.count >= was.count, zip(was.dropLast(), reply).allSatisfy({ $0.0 == $1.0 && $0.1 == $1.1 }) else { return nil }
			let now = reply[was.count - 1]
			guard now.0 == last.0, now.1.hasPrefix(last.1) else { return nil }
			return String(now.1.dropFirst(last.1.count))
		}

		/// The session works in another folder from now on, as the computer's list tells it.
		public func demo(_ pid: Int, movesTo folder: String) {
			var next = sessions
			guard let at = next.firstIndex(where: { $0.pid == pid }) else { return }
			next[at].cwd = folder
			show(next)
		}

		/// A session that starts and ends its work again and again.
		public func demoTurns(_ pid: Int, every wait: Double) {
			Task {
				while true {
					try? await Task.sleep(for: .seconds(wait))
					guard let at = sessions.firstIndex(where: { $0.pid == pid }) else { return }
					var next = sessions
					next[at].status = next[at].status == .working ? .idle : .working
					show(next)
				}
			}
		}

		/// Writes a reply line by line, and saves it once it is complete.
		public func demoWrites(_ pid: Int, after wait: Double) {
			Task {
				try? await Task.sleep(for: .seconds(wait))
				var text = ""
				demo(pid, #"{"type":"live","phase":"start"}"#)
				for line in 1...40 {
					let more = "Line \(line) of a reply that grows while someone reads further up.\n\n"
					text += more
					demo(pid, #"{"type":"live","phase":"text","text":\#(Self.json(more))}"#)
					try? await Task.sleep(for: .milliseconds(100))
				}
				demo(pid, #"{"type":"entry","entry":{"type":"message","id":"grown","message":{"role":"assistant","content":[{"type":"text","text":\#(Self.json(text))}]}}}"#)
			}
		}

		/// A frame for an open session, as the hub would carry it.
		private func demo(_ pid: Int, _ frame: String) {
			open[pid]?.conversation.read(Data(#"{"s":\#(pid),"f":\#(frame)}"#.utf8))
		}

		private static func json(_ text: String) -> String { String(decoding: try! JSONEncoder().encode(text), as: UTF8.self) }

		/// The status each made-up session was opened with, by its computer: a snapshot sent again tells it whole again.
		@MainActor private static var statuses: [ObjectIdentifier: [Int: String]] = [:]
		/// The reply each made-up session was given last, by its computer.
		@MainActor private static var replies: [ObjectIdentifier: [Int: [(BlockKind, String)]]] = [:]
	}
#endif
