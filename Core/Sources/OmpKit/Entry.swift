import Foundation
import OmpRpc
// The apps' entries, statuses and messages are the shared core's, as it read them: everything that names them names
// OmoiCore's records, through this module.
@_exported import OmoiCore

extension Entry {
	public var blocks: [Block] { message?.content ?? content ?? [] }
	public var text: String { blocks.compactMap { $0.kind == "text" ? $0.text : nil }.joined(separator: "\n\n") }
	public var date: Date? { timestamp.flatMap { try? Date($0, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) } }
}

extension ConfiguredThinkingLevel {
	/// The level as a command names it.
	public var wire: Wire.ConfiguredThinkingLevel {
		switch self {
		case .auto: .auto
		case .inherit: .inherit
		case .off: .off
		case .minimal: .minimal
		case .low: .low
		case .medium: .medium
		case .high: .high
		case .xhigh: .xhigh
		case .max: .max
		}
	}
}

extension Facts {
	/// Nothing kept beside the output.
	public static let none = Facts(
		ms: nil, exitCode: nil, timedOut: nil, language: nil, totalLines: nil, matchCount: nil, job: nil, to: nil, changes: nil, diff: nil, added: nil,
		removed: nil, todos: nil, agents: nil, jobs: nil, sources: nil, answers: nil)
}
