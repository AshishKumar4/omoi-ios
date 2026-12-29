#if DEBUG
	import Foundation
	import OmpRpc

	/// Sessions without a PC, to look at the design.
	extension Remote {
		public convenience init(demo sessions: [HubSession], usage: Usage) {
			let pc = PairedPC(endpoint: Endpoint(host: "demo", port: 1, fingerprint: ""), device: "demo", name: "workstation")
			self.init(pc, key: DemoKey())
			state = .online
			isCurrent = true
			self.sessions = sessions
			self.usage = usage
		}

		public func demo(_ pid: Int, entries: String, status: String, reply: Session.Reply?, tools: [String: String]) {
			let connection = Connection(to: pc, key: DemoKey())
			let session = Session(pid: pid, sessionId: nil, connection: connection, copy: LocalCopy(of: pc))
			let decoder = JSONDecoder()
			session.entries = try! decoder.decode([Entry].self, from: Data(entries.utf8))
			session.status = try! decoder.decode(Wire.FollowStatus.self, from: Data(status.utf8))
			session.reply = reply
			session.tools = tools.mapValues { Session.RunningTool(output: $0) }
			session.isCurrent = true
			open[pid] = session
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

	private struct DemoKey: DeviceKey {
		var publicKey: Data { Data() }
		func sign(_: Data) throws -> Data { Data() }
	}
#endif
