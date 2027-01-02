import Foundation
import Testing
@testable import OmpKit

/// A picture of an entry comes once, as small as it shows, and is this device's from then on, until many others came. That of
/// a file is asked for each time: the file can change.
@Test @MainActor func picturesComeOnceAndStay() async throws {
	let link = HandLink(
		first: [#"{"t":"ready","name":"studio","v":1,"features":["pictures"],"home":"/home/a"}"#, #"{"t":"sessions","sessions":[{"pid":7,"sessionId":"s7","name":"media","project":"/w","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#],
		respond: { frame in
			guard let asked = try? JSONSerialization.jsonObject(with: frame) as? [String: Any], asked["op"] as? String == "read", let id = asked["id"] as? String, let most = asked["most"] as? Int else { return [] }
			if asked["entry"] as? String == "gone" { return [#"{"t":"read","id":"\#(id)","error":"It is not on this computer any more"}"#] }
			let name = asked["path"] as? String ?? "\(asked["pid"] as? Int ?? 0) \(asked["entry"] as? String ?? "") \(asked["index"] as? Int ?? -1)"
			let (first, rest) = (Data("\(name)".utf8), Data(" at \(most)".utf8))
			return [
				#"{"t":"read","id":"\#(id)","path":"picture.webp","kind":"file","size":\#(first.count + rest.count),"mtime":0}"#,
				#"{"t":"read","id":"\#(id)","at":0,"data":"\#(first.base64EncodedString())"}"#,
				#"{"t":"read","id":"\#(id)","at":\#(first.count),"data":"\#(rest.base64EncodedString())","end":true}"#,
			]
		})
	let remote = computer(link)
	await remote.start()
	try await until("the list") { remote.isCurrent }
	#expect(remote.showsPictures)
	let session = remote.session(7)
	func asked() -> Int { link.frames.count { $0["op"] as? String == "read" } }
	func words(_ file: URL?) -> String? { file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
	for _ in 1...2 { #expect(words(try await remote.picture(1, of: "r1", in: session, most: 480)) == "7 r1 1 at 480" && asked() == 1) }
	#expect(words(try await remote.picture(1, of: "r1", in: session, most: 2000)) == "7 r1 1 at 2000" && asked() == 2)
	await #expect(throws: LinkError.refused("It is not on this computer any more")) { try await remote.picture(0, of: "gone", in: session, most: 480) }
	for times in 4...5 { #expect(words(try await remote.picture(at: "/w/a.png", most: 1200)) == "/w/a.png at 1200" && asked() == times) }
	// Room for two of them: those looked at last stay.
	let cache = remote.fileCache.pictures
	try await Task.sleep(for: .milliseconds(20))
	let large = words(await cache.picture("s7/r1/1-2000.webp"))
	cache.trim(to: 32)
	let (stays, goes) = (await cache.picture("s7/r1/1-2000.webp"), await cache.picture("s7/r1/1-480.webp"))
	#expect(large != nil && stays != nil && goes == nil)
	await remote.forget()
}
