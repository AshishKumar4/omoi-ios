import Foundation

/// One request and everything that came of it, in the order it came.
public struct Turn: Identifiable, Hashable, Sendable {
	public enum Work: Identifiable, Hashable, Sendable {
		/// What the model thought, and how much of it is left out here.
		case thought(id: String, text: String, elided: Int)
		case step(Step)
		/// Something the model said along the way.
		case said(id: String, text: String)
		case event(Event)

		public var id: String {
			switch self {
			case .thought(let id, _, _), .said(let id, _): id
			case .step(let step): step.id
			case .event(let event): event.id
			}
		}
	}

	/// What happened beside the model's own work.
	public struct Event: Identifiable, Hashable, Sendable {
		public enum Kind: Hashable, Sendable {
			case jobs([Facts.Job])
			/// An agent is done, and what it wrote.
			case report(Facts.Job)
			case message(from: String, text: String)
			case advice([Entry.Notice.Note])
			case files([Entry.Notice.File])
			case compacted(summary: String)
			case model(String)
			case thinking(String)
			case command(String, output: String, failed: Bool)
			case stopped
			/// And how many times in a row it failed that way.
			case failure(String, times: Int)
			case note(String)
		}

		public var id: String
		public var kind: Kind
	}

	public struct Prompt: Hashable, Sendable {
		public var text: String
		public var images: Int

		public init(text: String, images: Int) {
			self.text = text
			self.images = images
		}
	}

	public var id: String
	public var prompt: Prompt?
	public var work: [Work] = []
	public var startedAt: Date?
	public var endedAt: Date?
	public var cost = 0.0

	/// Where the text after the last step starts: what is left to read once the turn is over. Notices can follow it.
	public var answerStart: Int {
		let done = (work.lastIndex { if case .step = $0 { true } else if case .thought = $0 { true } else { false } } ?? -1) + 1
		let isSaid = { (item: Work) in if case .said = item { true } else { false } }
		return work[done...].contains(where: isSaid) ? done : work.lastIndex(where: isSaid) ?? done
	}
	public var steps: [Step] { work.compactMap { if case .step(let step) = $0 { step } else { nil } } }

	public static func turns(of entries: [Entry]) -> [Turn] {
		var building = Building()
		building.add(entries)
		return building.turns
	}

	/// Turns built as entries come: an entry added after the others is read once, whatever came before it. A tool's
	/// result ends its call wherever that stands, in its own turn or an earlier one.
	public struct Building: Sendable {
		public private(set) var turns: [Turn] = []
		/// Where each call stands, by its id.
		private var calls: [String: Place] = [:]

		private struct Place: Sendable {
			var turn: Int
			var item: Int
		}

		public init() {}

		public mutating func add(_ entries: some Sequence<Entry>) {
			for entry in entries { add(entry) }
		}

		private mutating func add(_ item: Work) { turns[turns.count - 1].work.append(item) }

		public mutating func add(_ entry: Entry) {
			let role = entry.message?.role
			if role == "user" {
				let prompt = Prompt(text: entry.text, images: entry.blocks.count { $0.type == "image" })
				turns.append(Turn(id: entry.id, prompt: prompt, startedAt: entry.date))
				return
			}
			if turns.isEmpty { turns.append(Turn(id: entry.id, startedAt: entry.date)) }
			if let date = entry.date { turns[turns.count - 1].endedAt = date }
			if role == "assistant" {
				turns[turns.count - 1].cost += entry.message?.cost ?? 0
				for (index, block) in entry.blocks.enumerated() {
					let id = "\(entry.id).\(index)"
					switch block.type {
					case "thinking":
						let text = (block.thinking ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
						if !text.isEmpty { add(.thought(id: id, text: text, elided: block.elided ?? 0)) }
					case "text":
						if let text = block.text, !text.allSatisfy(\.isWhitespace) { add(.said(id: id, text: text.trimmingCharacters(in: .whitespacesAndNewlines))) }
					case "toolCall":
						// The time of a message in parts is when its last part was written.
						let step = Step(call: block, id: id, in: entry.id, at: entry.id.contains("#") ? nil : entry.date)
						calls[step.call] = Place(turn: turns.count - 1, item: turns[turns.count - 1].work.count)
						add(.step(step))
					default: break
					}
				}
			}
			if let call = entry.message?.toolCallId, let place = calls[call], case .step(var step) = turns[place.turn].work[place.item] {
				step.end(with: entry)
				turns[place.turn].work[place.item] = .step(step)
			}
			for event in Event.events(of: entry) { add(.event(event)) }
		}
	}
}

extension Turn.Event {
	/// The events an entry tells of; most entries tell of none.
	fileprivate static func events(of entry: Entry) -> [Self] {
		if let jobs = entry.notice?.jobs, !jobs.isEmpty {
			let reports = jobs.filter { $0.type == "task" }.enumerated().map { Self(id: "\(entry.id).\($0.offset)", kind: .report($0.element)) }
			let rest = jobs.filter { $0.type != "task" }
			return reports + (rest.isEmpty ? [] : [Self(id: "\(entry.id).jobs", kind: .jobs(rest))])
		}
		let kind: Kind?
		switch (entry.type, entry.message?.role) {
		case ("compaction", _), ("branch_summary", _): kind = .compacted(summary: entry.summary ?? "")
		case ("model_change", _): kind = entry.model.map { .model($0) }
		case ("thinking_level_change", _): kind = entry.thinkingLevel.map { .thinking($0) }
		case ("custom_message", _): kind = notice(entry)
		case (_, "assistant"):
			if entry.message?.stopReason == "aborted" { kind = .stopped } else {
				kind = entry.message?.errorMessage.flatMap { $0.isEmpty ? nil : .failure($0, times: 1) }
			}
		case (_, "bashExecution"), (_, "pythonExecution"):
			let message = entry.message
			kind = .command(message?.command ?? message?.code ?? "", output: entry.text, failed: (message?.exitCode ?? 0) != 0)
		default: kind = nil
		}
		return kind.map { [Self(id: "\(entry.id).event", kind: $0)] } ?? []
	}

	private static func notice(_ entry: Entry) -> Kind? {
		let notice = entry.notice
		if let from = notice?.from { return .message(from: from, text: notice?.message ?? entry.text) }
		if let notes = notice?.notes, !notes.isEmpty { return .advice(notes) }
		if let files = notice?.files, !files.isEmpty { return .files(files) }
		// What was written for the model has tags around it.
		let text = entry.text.replacing(/<\/?[a-z-]+[^>]*>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
		return text.isEmpty ? nil : .note(text)
	}
}
