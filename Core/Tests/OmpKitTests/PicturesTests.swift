import Foundation
import Testing
@testable import OmpKit

/// The pictures of an entry come once, as small as they show, and are this device's from then on; one the computer has no
/// more is none, and is asked for again. That of a file is asked each time: the file can change.
@Test @MainActor func picturesComeOnceAndStay() async throws {
	let link = HandLink(
		first: [#"{"t":"ready","name":"studio","v":1,"features":["pictures"],"home":"/home/a"}"#, #"{"t":"sessions","sessions":[{"pid":7,"sessionId":"s7","name":"media","project":"/w","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#],
		respond: { frame in
			guard let asked = try? JSONSerialization.jsonObject(with: frame) as? [String: Any] else { return [] }
			if asked["op"] as? String == "picture", let id = asked["id"] as? String {
				let data = Data("file \(asked["path"] as? String ?? "") \(asked["most"] as? Int ?? 0)".utf8).base64EncodedString()
				return [#"{"t":"result","id":"\#(id)","data":{"mimeType":"image/webp","data":"\#(data)"}}"#]
			}
			guard let command = asked["f"] as? [String: Any], command["type"] as? String == "get_entry", let id = command["id"] as? String, let entry = command["entryId"] as? String, let most = command["pictures"] as? Int else { return [] }
			let data = Data("\(entry) at \(most)".utf8).base64EncodedString()
			let (here, gone) = (#"{"type":"image","mimeType":"image/webp","data":"\#(data)"}"#, #"{"type":"image","mimeType":"image/png"}"#)
			let content = #"[{"type":"text","text":"Read"},\#(here),\#(entry == "gone" ? gone : here)]"#
			return [#"{"s":7,"f":{"type":"response","id":"\#(id)","command":"get_entry","success":true,"data":{"entry":{"type":"message","id":"\#(entry)","message":{"role":"toolResult","content":\#(content)}}}}}"#]
		})
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	#expect(remote.showsPictures)
	let session = remote.session(7)
	func asked() -> Int { link.frames.count { ($0["f"] as? [String: Any])?["type"] as? String == "get_entry" } }
	func words(_ files: [URL?]) -> [String?] { files.map { $0.flatMap { try? String(contentsOf: $0, encoding: .utf8) } } }
	#expect(words(try await remote.pictures(of: "r1", in: session, count: 2, most: 480)) == ["r1 at 480", "r1 at 480"])
	#expect(words(try await remote.pictures(of: "r1", in: session, count: 2, most: 480)) == ["r1 at 480", "r1 at 480"] && asked() == 1)
	#expect(words(try await remote.pictures(of: "r1", in: session, count: 2, most: 2000)) == ["r1 at 2000", "r1 at 2000"] && asked() == 2)
	for times in 3...4 { #expect(words(try await remote.pictures(of: "gone", in: session, count: 2, most: 480)) == ["gone at 480", nil] && asked() == times) }
	#expect(words([try await remote.picture(at: "/w/a.png", most: 1200)]) == ["file /w/a.png 1200"])
	await remote.forget()
}
