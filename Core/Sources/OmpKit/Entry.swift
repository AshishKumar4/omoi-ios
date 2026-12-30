import Foundation
import OmpRpc

/// A saved piece of a conversation, in the compact form `follow` sends. Kept as is in the phone's own copy.
public struct Entry: Codable, Hashable, Sendable, Identifiable {
	public var type: String
	public var id: String
	public var timestamp: String?
	public var message: Message?
	public var customType: String?
	public var content: [Block]?
	/// What another agent, a job or the harness told the session.
	public var notice: Notice?
	public var summary: String?
	public var model: String?
	public var thinkingLevel: String?

	public struct Message: Codable, Hashable, Sendable {
		public var role: String
		public var content: [Block]?
		public var stopReason: String?
		public var errorMessage: String?
		public var toolCallId: String?
		public var toolName: String?
		public var isError: Bool?
		public var details: Facts?
		public var command: String?
		public var code: String?
		public var exitCode: Int?
		public var customType: String?
		public var display: Bool?
		public var summary: String?
		public var cost: Double?
		/// The number an app gave the message this came of (CONTRACT 3c).
		public var submission: String?
	}

	public struct Block: Codable, Hashable, Sendable {
		public var type: String
		public var text: String?
		/// The end of a long output; `text` is its start.
		public var tail: String?
		public var thinking: String?
		/// Characters the PC left out; `get_entry` has them.
		public var elided: Int?
		/// A tool call.
		public var id: String?
		public var name: String?
		public var arguments: [String: JSONValue]?
		/// Lines of its code, when only the start of that is here.
		public var lines: Int?
		/// What it changes, when its result does not say.
		public var changes: [Facts.Change]?
		public var mimeType: String?
		/// Of an image, once the whole entry was asked for: Base64.
		public var data: String?
	}

	public struct Notice: Codable, Hashable, Sendable {
		public struct Note: Codable, Hashable, Sendable {
			public var note: String?
			public var severity: String?
		}

		public struct File: Codable, Hashable, Sendable {
			public var path: String?
			public var summary: String?
			public var errored: Bool?
		}

		public var jobs: [Facts.Job]?
		public var notes: [Note]?
		public var files: [File]?
		public var from: String?
		public var to: String?
		public var message: String?
	}

	public var blocks: [Block] { message?.content ?? content ?? [] }
	/// The number an app gave the message this came of.
	var submitted: String? { message?.submission }
	public var text: String { blocks.compactMap { $0.type == "text" ? $0.text : nil }.joined(separator: "\n\n") }
	public var date: Date? { timestamp.flatMap { try? Date($0, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) } }
}

/// What the result of a tool call keeps beside its output.
public struct Facts: Codable, Hashable, Sendable {
	/// The change made to one file: lines such as `+32|text`, ` 33|text` and `-34|text`.
	public struct Change: Codable, Hashable, Sendable {
		public var path: String?
		public var diff: String
		public var added: Int
		public var removed: Int
	}

	public struct Job: Codable, Hashable, Sendable {
		public var id: String?
		public var type: String?
		public var status: String?
		public var label: String?
		public var intent: String?
		public var exitCode: Int?
		public var ms: Double?
		/// The end of what it put out, or the start of what an agent wrote.
		public var output: String?
	}

	public struct Agent: Codable, Hashable, Sendable {
		public var id: String?
		public var agent: String?
		public var task: String?
		public var status: String?
		public var tools: Int?
		public var ms: Double?
		public var cost: Double?
		public var output: String?
		public var error: String?

		public init(id: String?, agent: String?, task: String?) {
			self.id = id
			self.agent = agent
			self.task = task
		}
	}

	public struct Source: Codable, Hashable, Sendable {
		public var title: String?
		public var url: String?
	}

	public struct Answer: Codable, Hashable, Sendable {
		public var question: String?
		public var answer: String?

		public init(question: String?, answer: String?) {
			self.question = question
			self.answer = answer
		}
	}

	public struct Phase: Codable, Hashable, Sendable {
		public struct Task: Codable, Hashable, Sendable {
			public var content: String
			public var status: Wire.TodoStatus
		}

		public var name: String?
		public var tasks: [Task]
	}

	public var ms: Double?
	public var exitCode: Int?
	public var timedOut: Bool?
	public var language: String?
	public var totalLines: Int?
	public var matchCount: Int?
	/// The job a command became, in the background.
	public var job: Job?
	/// The agent a message went to.
	public var to: String?
	public var changes: [Change]?
	/// The one change of a call, as sessions started on an older omp send it.
	var diff: String?
	var added: Int?
	var removed: Int?
	public var todos: [Phase]?
	public var agents: [Agent]?
	public var jobs: [Job]?
	public var sources: [Source]?
	public var answers: [Answer]?

	public init() {}
}

extension Decodable {
	/// Reads the value out of loosely typed JSON.
	init(json: some Encodable) throws {
		self = try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(json))
	}
}
