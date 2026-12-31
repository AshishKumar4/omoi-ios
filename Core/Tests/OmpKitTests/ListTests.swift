import Foundation
import Testing

@testable import OmpKit

/// The list is the shared core's, in the one order of every client: questions by how long they waited, what works, what
/// is ready with what the owner did not see yet first; what the owner looks at is not new any more. Its agents and its
/// commands work on after its own turn, and the core is told of them.
@Test @MainActor func theListIsTheCoresInItsOrder() async throws {
	func session(_ pid: Int, _ status: String, since: Int, agents: Int = 0, jobs: String = "") -> String {
		#"{"pid":\#(pid),"sessionId":"c\#(pid)","project":"/home/a/p\#(pid)","status":"\#(status)","since":\#(since),"runningAgents":\#(agents),\#(jobs)"controllable":true}"#
	}
	let sessions = [
		session(1, "idle", since: 5), session(2, "asking", since: 9), session(3, "asking", since: 3), session(4, "working", since: 7), session(5, "idle", since: 8),
		session(6, "idle", since: 6, jobs: #""runningJobs":1,"#), session(7, "idle", since: 10, agents: 2),
	]
	let link = HandLink(first: [ready, #"{"t":"sessions","sessions":[\#(sessions.joined(separator: ","))]}"#])
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	remote.look(at: 5)
	#expect(remote.listed.map(\.key) == ["s3", "s2", "s7", "s4", "s6", "s1", "s5"])
	#expect(remote.listed.map(\.section) == [.asks, .asks, .working, .working, .working, .ready, .ready])
	#expect(remote.listed[2].quiet == "2 agents working" && remote.listed[4].quiet == "1 command running")
	let one = try #require(remote.sessions.first { $0.pid == 1 })
	#expect(remote.isNew(one) && remote.session(of: remote.listed[0])?.pid == 3)
	remote.look(at: 1)
	#expect(!remote.isNew(one) && remote.listed.map(\.key).suffix(2) == ["s5", "s1"])
	await remote.forget()
}

/// A title's parts are the shared core's: an icon tells a name from a plain title with a colon in it.
@Test func aTitleIsReadByTheCore() {
	let card = Title("🏎️ media: Speed up image pipeline", folder: "work")
	#expect(card.icon == "🏎️" && card.name == "media" && card.topic == "Speed up image pipeline")
	let plain = Title("Fix: the build", folder: "work")
	#expect(plain.icon == nil && plain.name == "Fix: the build" && plain.topic == nil)
	#expect(Title(nil, name: "logs", folder: "work").name == "logs")
}
