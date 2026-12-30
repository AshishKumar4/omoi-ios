import Foundation
import OmpRpc

/// One tool call and what came of it.
public struct Step: Hashable, Sendable, Identifiable {
	public enum Kind: String, Hashable, Sendable, CaseIterable {
		case run, code, read, search, edit, web, agent, message, todo, wait, ask, memory, other

		public init(tool: String) {
			self =
				switch tool.lowercased() {
				case "bash", "ssh", "bashexecution": .run
				case "eval", "python", "notebook": .code
				case "read", "view", "read_file": .read
				case "grep", "glob", "find", "ast_grep", "lsp", "search", "tool_search", "toolsearch", "recipe": .search
				case "edit", "write", "ast_edit", "multiedit", "apply_patch", "edit_file": .edit
				case "web_search", "webfetch", "websearch", "fetch", "browser", "github", "gitlab": .web
				case "task", "agent": .agent
				case "sendmessage", "irc": .message
				case "todo", "todowrite", "update_steps", "goal": .todo
				case "wait", "job", "taskstop", "monitor", "manage_task", "listagents": .wait
				case "ask", "askuserquestion", "ask_question": .ask
				case "learn", "recall", "retain", "reflect", "memory_edit", "context_notes", "new_context", "skill": .memory
				default: .other
				}
		}
	}

	public var id: String
	/// What its result refers to.
	public var call: String
	public var tool: String
	public var kind: Kind
	/// What it is for, in the model's words.
	public var intent: String?
	/// The file, address, pattern or query it is about.
	public var subject: String
	/// The command, code or text it carries.
	public var body: String?
	/// Lines of the body, when only its start is here.
	public var bodyLines: Int?
	public var arguments: [String: JSONValue]
	public var facts = Facts.none
	/// The start of its output, its end if that is apart, and how much is between them.
	public var output = ""
	public var outputTail: String?
	public var elided = 0
	public var images = 0
	/// The entry it was called in, and the one with its whole output, once it ended.
	public var source: String?
	public var result: String?
	public var failed = false
	public var startedAt: Date?
	public var endedAt: Date?

	/// Some models number their calls anew in each reply, so `id` names the place of the call and not the call.
	public init(call: Block, id: String, in entry: String? = nil, at date: Date?) {
		self.id = id
		self.call = call.id ?? ""
		source = entry
		tool = call.name ?? ""
		// The core hands them on as the JSON object it read: they read as one.
		arguments = call.arguments.map { try! JSONDecoder().decode([String: JSONValue].self, from: Data($0.utf8)) } ?? [:]
		bodyLines = call.lines.map(Int.init)
		facts.changes = call.changes
		startedAt = date
		let text = { [arguments] (keys: [String]) in keys.lazy.compactMap { arguments[$0]?.string }.first { !$0.isEmpty } }
		var kind = Kind(tool: tool)
		// A `write` to an agent is a message.
		if kind == .edit, arguments["to"] != nil { kind = .message }
		self.kind = kind
		intent = text(["_i", "i", "description", "title"])
		subject = text(["file_path", "path", "Path", "paths", "pattern", "query", "url", "to", "skill", "task", "op"]) ?? ""
		body =
			switch kind {
			case .run: text(["command"])
			case .code: text(["code", "input"])
			case .edit, .message: text(["content", "message"])
			case .agent: text(["prompt", "context"])
			case .memory: text(["memory", "text", "query"])
			default: nil
			}
	}

	public mutating func end(with entry: Entry) {
		result = entry.id
		endedAt = entry.date
		failed = entry.message?.isError ?? false
		let changes = facts.changes
		facts = entry.message?.details ?? .none
		facts.changes = facts.changes ?? changes
		let texts = entry.blocks.filter { $0.kind == "text" }
		output = texts.compactMap(\.text).joined(separator: "\n").withoutTrailer
		outputTail = texts.last?.tail?.withoutTrailer
		elided = texts.reduce(0) { $0 + Int($1.elided ?? 0) }
		images = entry.blocks.count { $0.kind == "image" }
		if let diff = facts.diff { facts.changes = [FileEdit(path: subject, diff: diff, added: facts.added ?? 0, removed: facts.removed ?? 0)] }
		if kind == .edit { for index in (facts.changes ?? []).indices where facts.changes?[index].path == nil { facts.changes?[index].path = subject } }
		// A new file has no diff: its text is the change.
		if kind == .edit, facts.changes == nil, !failed, let body {
			let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
			let diff = lines.enumerated().map { "+\($0.offset + 1)|\($0.element)" }.joined(separator: "\n")
			facts.changes = [FileEdit(path: subject, diff: diff, added: Int64(bodyLines ?? lines.count), removed: 0)]
		}
	}

	/// Nothing works on it any more, with or without a result.
	public internal(set) var isOver = false
	public var isRunning: Bool { result == nil && !isOver }
	/// Seconds it took, by its own clock or by when its entries were saved.
	public var seconds: Double? {
		if let ms = facts.ms { return ms / 1000 }
		guard let startedAt, let endedAt else { return nil }
		return endedAt.timeIntervalSince(startedAt)
	}
	public var lastOutput: String { outputTail ?? output }
	/// The last part of the path it is about, without a line range.
	public var file: String { Self.file(of: subject) }
	/// The files it changed, by name.
	public var files: [String] {
		let paths = (facts.changes ?? []).compactMap(\.path)
		return (paths.isEmpty ? [subject] : paths).map(Self.file).filter { !$0.isEmpty }.uniqued
	}
	private static func file(of path: String) -> String { (path.split(separator: "/").last.map(String.init) ?? path).replacing(/:[\d,\-+]+$/, with: "") }
}

extension [String] {
	fileprivate var uniqued: [String] {
		var seen: Set<String> = []
		return filter { seen.insert($0).inserted }
	}
}

extension String {
	/// A command without the change of folder in front of it, which says nothing about it.
	public var withoutFolder: String {
		guard hasPrefix("cd "), let end = firstRange(of: /\ *(&&|;|\n)\s*/), !self[..<end.lowerBound].contains("|") else { return self }
		let rest = self[end.upperBound...]
		return rest.isEmpty ? self : String(rest)
	}

	private static let trailers = ["Command exited with code ", "Wall time: ", "[took ", "[exit code ", "[next call: ", "[Some lines truncated", "[Output truncated", "[output summarized", "[raw output: ", "Full output: "]

	/// Without the lines the harness adds for the model: how long it took, its exit code, where the whole output is.
	fileprivate var withoutTrailer: String {
		var lines = split(separator: "\n", omittingEmptySubsequences: false)
		while let last = lines.last {
			let line = last.trimmingCharacters(in: .whitespaces)
			guard line.isEmpty || Self.trailers.contains(where: line.hasPrefix) else { break }
			lines.removeLast()
		}
		return lines.joined(separator: "\n")
	}
}
