import Foundation

/// A piece of the conversation as a list shows it.
public enum Row: Identifiable, Hashable, Sendable {
	case prompt(id: String, Turn.Prompt)
	/// One thought after another, without anything between them; the newest ones are what it works on now.
	case thoughts(id: String, [String], isNewest: Bool)
	case text(id: String, String)
	/// Everything done between two pieces of text, in order.
	case work(id: String, [Turn.Work])
	/// An earlier turn, folded down to its answer.
	case past(Turn, isOpen: Bool)

	public var id: String {
		switch self {
		case .prompt(let id, _), .thoughts(let id, _, _), .text(let id, _), .work(let id, _): id
		case .past(let turn, _): "\(turn.id).past"
		}
	}

	/// - Parameters:
	///   - isWorking: a step without a result is running, if it is one of the last turn.
	///   - foldsAll: the last turn folds too, once it is over.
	///   - holds: a turn that shows as the last one does, though another came after it: one still in sight.
	///   - isOpen: whether a folded turn shows its work.
	public static func rows(of turns: [Turn], isWorking: Bool, foldsAll: Bool = false, holds: (Turn) -> Bool = { _ in false }, isOpen: (Turn) -> Bool) -> [Row] {
		var rows: [Row] = []
		for turn in turns {
			if let prompt = turn.prompt { rows.append(.prompt(id: turn.id, prompt)) }
			let isLast = turn.id == turns.last?.id
			let answer = turn.answerStart
			// An answer that took no work has nothing to fold.
			guard !isLast && !holds(turn) || foldsAll && !(isLast && isWorking), turn.work[..<answer].contains(where: { if case .event = $0 { false } else { true } }) else {
				rows += self.rows(of: turn.work, isOver: !isLast || !isWorking)
				continue
			}
			let isOpen = isOpen(turn)
			rows.append(.past(turn, isOpen: isOpen))
			rows += self.rows(of: isOpen ? turn.work : Array(turn.work[answer...]), isOver: true)
		}
		if isWorking, let last = rows.lastIndex(where: { if case .thoughts = $0 { true } else { false } }), case .thoughts(let id, let texts, _) = rows[last] {
			rows[last] = .thoughts(id: id, texts, isNewest: true)
		}
		return rows
	}

	private static func rows(of work: [Turn.Work], isOver: Bool) -> [Row] {
		var rows: [Row] = []
		for item in folded(work) {
			switch item {
			case .thought(let id, let text, _):
				if case .thoughts(let first, let texts, _)? = rows.last { rows[rows.count - 1] = .thoughts(id: first, texts + [text], isNewest: false) } else { rows.append(.thoughts(id: id, [text], isNewest: false)) }
			case .said(let id, let text): rows.append(.text(id: id, text))
			case .step(var step):
				step.isOver = isOver
				// Waiting for nothing says nothing.
				if step.kind == .wait, !step.isRunning, !step.failed { continue }
				add(.step(step), to: &rows)
			case .event: add(item, to: &rows)
			}
		}
		return rows
	}

	/// The same failure again and again, with only news between, is one failure.
	private static func folded(_ work: [Turn.Work]) -> [Turn.Work] {
		var folded: [Turn.Work] = []
		var before: Int?
		for item in work {
			guard case .event(var event) = item else {
				before = nil
				folded.append(item)
				continue
			}
			if case .failure(let text, _) = event.kind {
				if let at = before, case .event(let earlier) = folded[at], case .failure(text, let times) = earlier.kind {
					folded.remove(at: at)
					event.kind = .failure(text, times: times + 1)
				}
				before = folded.count
			}
			folded.append(.event(event))
		}
		return folded
	}

	private static func add(_ item: Turn.Work, to rows: inout [Row]) {
		guard case .work(let first, var items)? = rows.last, !item.standsAlone, !items[0].standsAlone else {
			return rows.append(.work(id: "\(item.id).work", [item]))
		}
		// Taken out first, the list is not copied for each item.
		rows.removeLast()
		items.append(item)
		rows.append(.work(id: first, items))
	}
}

extension Turn.Work {
	/// Matters to the reader on its own: a question, a failure, a break in the conversation.
	public var standsAlone: Bool {
		switch self {
		case .step(let step): step.kind == .ask
		case .event(let event):
			switch event.kind {
			case .failure, .stopped, .compacted: true
			default: false
			}
		default: false
		}
	}
}

extension [Turn.Work] {
	/// "Ran 4 commands, edited 2 files, 3 messages".
	public var summary: String {
		var order: [String] = []
		var counts: [String: Int] = [:]
		func count(_ what: String, _ number: Int = 1) {
			if counts[what] == nil { order.append(what) }
			counts[what, default: 0] += number
		}
		for item in self {
			switch item {
			case .step(let step):
				switch step.kind {
				case .run, .code: count("ran % command")
				case .read: count("read % file")
				case .search: count("% search")
				case .edit: count("edited % file")
				case .web: count("% web search")
				case .agent: count("started % agent", Swift.max(1, step.facts.agents?.count ?? 1))
				case .message: count("wrote % message")
				case .todo: count("updated the todos")
				case .wait, .memory, .ask, .other: count("% other step")
				}
			case .event(let event):
				switch event.kind {
				case .message: count("got % message")
				case .report: count("% agent finished")
				case .jobs(let jobs): count("% job finished", jobs.count)
				default: count("% notice")
				}
			default: break
			}
		}
		let rest = "% other step"
		let parts = (order.filter { $0 != rest } + order.filter { $0 == rest }).map { what in
			guard what.contains("%") else { return what }
			let number = counts[what]!
			let words = what.split(separator: " ").map(String.init)
			let noun = words[words.lastIndex(of: "finished").map { $0 - 1 } ?? words.count - 1]
			let many = number == 1 ? noun : noun.hasSuffix("search") ? noun + "es" : noun + "s"
			return words.map { $0 == "%" ? String(number) : $0 == noun ? many : $0 }.joined(separator: " ")
		}
		let text = parts.joined(separator: ", ")
		return text.prefix(1).uppercased() + text.dropFirst()
	}
}
