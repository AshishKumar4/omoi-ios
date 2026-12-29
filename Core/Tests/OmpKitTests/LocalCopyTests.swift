import Foundation
import Testing

@testable import OmpKit

@Test func theCopyOpensWhatWasSaved() async throws {
	let copy = LocalCopy(of: PairedPC(endpoint: Endpoint(host: "a", port: 1, fingerprint: ""), device: "test-\(UUID().uuidString)", name: "a"))
	defer { copy.remove() }
	let list = #"[{"pid":7,"sessionId":"s","project":"/a/b","status":"idle","line":"Done.","since":1798420925405,"runningAgents":0,"controllable":true}]"#
	let sessions = try JSONDecoder().decode([HubSession].self, from: Data(list.utf8))
	let entry = #"{"type":"message","id":"1","message":{"role":"assistant","content":[{"type":"thinking","thinking":"Hm","elided":3},{"type":"toolCall","id":"c","name":"bash","arguments":{"command":"ls"}}]}}"#
	let entries = try [JSONDecoder().decode(Entry.self, from: Data(entry.utf8))]
	copy.save(sessions)
	copy.save(LocalCopy.Conversation(entries: entries, hasMore: true, outbox: [Pending(text: "later")]), of: "s")
	await copy.flush()
	#expect(copy.sessions() == sessions)
	#expect(copy.conversation("s")?.entries == entries)
	#expect(copy.conversation("s")?.outbox.map(\.text) == ["later"])
}

@Test func whatWasNotSentIsNeverCleanedUp() async throws {
	let copy = LocalCopy(of: PairedPC(endpoint: Endpoint(host: "a", port: 1, fingerprint: ""), device: "test-\(UUID().uuidString)", name: "a"))
	defer { copy.remove() }
	copy.save(LocalCopy.Conversation(entries: [], hasMore: false, outbox: [Pending(text: "still here")]), of: "waits")
	copy.save(LocalCopy.Conversation(entries: [], hasMore: false, outbox: []), of: "old")
	// Read at once, it is what was saved, written or not.
	#expect(copy.conversation("waits")?.outbox.first?.text == "still here")
	for number in 0..<40 { copy.save(LocalCopy.Conversation(entries: [], hasMore: false, outbox: []), of: "later-\(number)") }
	await copy.flush()
	#expect(copy.conversation("old") == nil && copy.conversation("later-39") != nil)
	#expect(copy.conversation("waits")?.outbox.first?.text == "still here")
}
