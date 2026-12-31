import Foundation
import Testing

@testable import OmpKit

private func copy() -> LocalCopy {
	LocalCopy(of: PairedPC(endpoint: Endpoint(host: "a", port: 1, fingerprint: ""), device: "test-\(UUID().uuidString)", name: "a"))
}

/// A conversation's copy as the core wrote it, holding these messages to send and words to give back.
private func conversation(waiting: [String] = [], words: [String] = []) -> Data {
	let outbox = waiting.map { #"{"id":"\#(UUID().uuidString)","text":"\#($0)","images":[]}"# }.joined(separator: ",")
	let given = words.map { #"{"submission":"\#(UUID().uuidString)","edit":{"text":"\#($0)"}}"# }.joined(separator: ",")
	return Data(#"{"entries":[],"hasMore":false,"outbox":[\#(outbox)],"editsNotTaken":[\#(given)]}"#.utf8)
}

@Test func theCopyOpensWhatWasSaved() async throws {
	let copy = copy()
	defer { copy.remove() }
	let list = #"[{"pid":7,"sessionId":"s","project":"/a/b","status":"idle","line":"Done.","since":1798420925405,"runningAgents":0,"controllable":true}]"#
	let sessions = try JSONDecoder().decode([HubSession].self, from: Data(list.utf8))
	copy.save(sessions: Data(list.utf8))
	let kept = conversation(waiting: ["later"])
	try await copy.save(kept, of: "s")
	#expect(copy.sessions() == sessions)
	#expect(copy.found("s") == .bytes(kept) && copy.found("never") == .nothing)
	#expect(await copy.waiting() == [copy.name(of: "s")])
}

/// What was not sent, and words to give back, are nowhere else: their copies stay, however many come after them.
@Test func whatWasNotSentIsNeverCleanedUp() async throws {
	let copy = copy()
	defer { copy.remove() }
	try await copy.save(conversation(waiting: ["still here"]), of: "waits")
	try await copy.save(conversation(words: ["given back later"]), of: "words")
	try await copy.save(conversation(), of: "old")
	for number in 0..<40 { try await copy.save(conversation(), of: "later-\(number)") }
	#expect(copy.found("old") == .nothing && copy.found("later-39") != .nothing)
	#expect(held(copy: try #require(copy.found("waits").bytes)) == Held(messages: 1, words: 0))
	#expect(held(copy: try #require(copy.found("words").bytes)) == Held(messages: 0, words: 1))
}

extension Found {
	fileprivate var bytes: Data? { if case .bytes(let bytes) = self { bytes } else { nil } }
}

extension LocalCopy {
	/// Saves as for the core, and returns once it is written.
	func save(_ bytes: Data, of sessionId: String) async throws {
		struct NotWritten: Error { let why: String }
		let why = await withCheckedContinuation { done in save(bytes, of: sessionId) { done.resume(returning: $0) } }
		if let why { throw NotWritten(why: why) }
	}
}
