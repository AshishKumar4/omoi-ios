import Foundation

// This version has not the parts that come with the next one: messages known by their number (CONTRACT 3c), the early
// follow (3d) and changes of a waiting message (3e). The views already ask for them; here each says plainly that it is
// not there, so that nothing of it shows or happens. The next version takes this file away.

extension Pending {
	/// Its number for the PC. This version sends none.
	public var submission: String { id.uuidString }
	/// Nothing here is taken back or in doubt by number: an older session's doubt is a `problem`.
	public var asks: Bool { false }
	public var isTakenBack: Bool { false }
	/// No change of it is on its way: this version does not change waiting messages.
	public var editing: Edit? { nil }

	/// New words, and pictures where they change.
	public struct Edit: Codable, Hashable, Sendable {
		public var text: String
		public var images: [Data]?
	}
}

extension Session {
	/// This version does not follow early: what shows is the session's own answer.
	public var isAsking: Bool { false }
	/// This version does not change waiting messages: the views offer no Edit.
	public var canEditWaiting: Bool { false }
	public func canEdit(_: String) -> Bool { false }
	public var editsNotTaken: [Pending.Edit] { [] }
	public func forgetEditNotTaken(_: Pending.Edit) {}
	public func edit(_: String, to _: String, images _: [Data]? = nil) async throws -> Bool {
		throw LinkError.refused("Waiting messages cannot be changed in this version.")
	}
}
