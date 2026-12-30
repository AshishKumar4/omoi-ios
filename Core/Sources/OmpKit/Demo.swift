#if DEBUG
	import Foundation
	import OmpRpc

	/// Sessions without a PC, to look at the design.
	extension Remote {
		public convenience init(demo sessions: [HubSession], usage: Usage, name: String = "workstation") {
			self.init(name: name, copy: "demo-\(name)", connection: Connection(watching: []) { throw LinkError.disconnected })
			state = .online
			isCurrent = true
			self.sessions = sessions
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
			sortTerminals()
		}

		/// A computer that adds accounts of these providers.
		public func demo(providers: [Provider]) {
			features.insert("accounts")
			self.providers = providers
		}

		/// The steps an account being added has come to.
		public func demo(signIn: String, steps: [SignInStep]) { signIns[signIn] = steps }

		/// A computer that cannot be reached, and why.
		public func demo(away reason: String) {
			state = .refused(reason)
			isCurrent = false
			problem = reason
		}

		/// - Parameter conversation: its id, where the made-up computer's list tells one.
		public func demo(_ pid: Int, conversation: String? = nil, entries: String, status: String, reply: Session.Reply?, tools: [String: String], hasMore: Bool = false) {
			let connection = Connection(watching: []) { throw LinkError.disconnected }
			let session = Session(pid: pid, sessionId: conversation, connection: connection, copy: LocalCopy(id: "demo-\(name)"))
			let decoder = JSONDecoder()
			session.entries = try! decoder.decode([Entry].self, from: Data(entries.utf8))
			session.status = try! decoder.decode(Wire.FollowStatus.self, from: Data(status.utf8))
			session.reply = reply
			session.tools = tools.mapValues { Session.RunningTool(output: $0) }
			session.hasMore = hasMore
			session.isCurrent = true
			open[pid] = session
		}

		/// What the computer tells of an open session later.
		public func demo(_ pid: Int, status: String) {
			open[pid]?.status = try! JSONDecoder().decode(Wire.FollowStatus.self, from: Data(status.utf8))
		}

		/// A page of earlier entries comes in above those of an open session.
		public func demo(_ pid: Int, earlier entries: String, hasMore: Bool) {
			open[pid]?.entries.insert(contentsOf: try! JSONDecoder().decode([Entry].self, from: Data(entries.utf8)), at: 0)
			open[pid]?.hasMore = hasMore
		}

		/// The conversation of an open session as the computer sends it again, whole.
		public func demo(_ pid: Int, snapshot entries: String) {
			open[pid]?.entries = try! JSONDecoder().decode([Entry].self, from: Data(entries.utf8))
		}

		/// Entries an open session writes now, after the others.
		public func demo(_ pid: Int, written entries: String) {
			open[pid]?.entries += try! JSONDecoder().decode([Entry].self, from: Data(entries.utf8))
		}

		/// The reply an open session writes now.
		public func demo(_ pid: Int, reply: Session.Reply?) {
			open[pid]?.reply = reply
		}

		/// Writes a reply line by line, and saves it once it is complete.
		/// A session that starts and ends its work again and again.
		public func demoTurns(_ pid: Int, every wait: Double) {
			Task {
				while true {
					try? await Task.sleep(for: .seconds(wait))
					guard let at = sessions.firstIndex(where: { $0.pid == pid }) else { return }
					sessions[at].status = sessions[at].status == .working ? .idle : .working
				}
			}
		}

		public func demoWrites(_ pid: Int, after wait: Double) {
			guard let session = open[pid] else { return }
			Task {
				try? await Task.sleep(for: .seconds(wait))
				var text = ""
				for line in 1...40 {
					text += "Line \(line) of a reply that grows while someone reads further up.\n\n"
					session.reply = Session.Reply(demo: [(.text, text)])
					try? await Task.sleep(for: .milliseconds(100))
				}
				let saved = "[{\"type\":\"message\",\"id\":\"grown\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\(String(decoding: try! JSONEncoder().encode(text), as: UTF8.self))}]}}]"
				session.entries += try! JSONDecoder().decode([Entry].self, from: Data(saved.utf8))
				session.reply = nil
			}
		}
	}
#endif
