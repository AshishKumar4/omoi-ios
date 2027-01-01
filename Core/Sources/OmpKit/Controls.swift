import Foundation
import OmpRpc

/// What a session lets the user control, as it tells it.
public enum Control: String, Sendable {
	case compact, fork, mode
	case steerAgents = "steer_subagent"
	case stopAgents = "cancel_subagent"
}

extension FollowStatus {
	/// A session of Omoi Agent: it answers every control and names none.
	public var isOmoiAgent: Bool { can == nil }

	/// Its running agents can be written to, or stopped.
	public var directsAgents: Bool { answers(.steerAgents) || answers(.stopAgents) }

	public func answers(_ control: Control) -> Bool { can?.contains(control.rawValue) ?? (control != .mode) }
}

/// Lets another agent than Omoi Agent work without asking, or has it ask; has it plan first, or carry out.
public struct SetAgentMode: WireCommand {
	public typealias Response = NoData
	public static let name = "set_agent_mode"
	public var type = Self.name
	public var approval: String?
	public var plan: Bool?

	public init(asks: Bool? = nil, plan: Bool? = nil) {
		approval = asks.map { $0 ? "ask" : "yolo" }
		self.plan = plan
	}
}
