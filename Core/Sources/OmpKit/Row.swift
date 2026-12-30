import Foundation

/// A piece of the conversation as a list shows it.
public enum Row: Identifiable, Hashable, Sendable {
	case prompt(id: String, Turn.Prompt)
	/// Thoughts that no step came of, or not yet: the newest ones are what it works on now.
	case thoughts(id: String, [String], isNewest: Bool)
	/// What the model said, wherever in its turn: always there to read.
	case text(id: String, String)
	/// A phase: everything done and thought between two pieces of text, in order.
	case work(id: String, [Turn.Work])

	public var id: String {
		switch self {
		case .prompt(let id, _), .thoughts(let id, _, _), .text(let id, _), .work(let id, _): id
		}
	}

	/// While a turn runs, all it says shows. Once it is over, what it only said in passing goes into the phases
	/// (``passing(in:)``); the next message changes nothing.
	///
	/// - Parameter isWorking: a step without a result is running, if it is one of the last turn.
	public static func rows(of turns: [Turn], isWorking: Bool) -> [Row] {
		var rows: [Row] = []
		for turn in turns {
			if let prompt = turn.prompt { rows.append(.prompt(id: turn.id, prompt)) }
			rows += self.rows(of: turn.work, isRunning: isWorking && turn.id == turns.last?.id)
		}
		return rows
	}

	private static func rows(of work: [Turn.Work], isRunning: Bool) -> [Row] {
		var rows: [Row] = []
		var phase: [Turn.Work] = []
		/// What came since the last text is a phase, if anything was done in it. While the turn runs, the thoughts after
		/// its last step are not part of one yet.
		func close(isNow: Bool = false) {
			let done = phase.lastIndex { if case .thought = $0 { false } else { true } }.map { isNow ? $0 + 1 : phase.count } ?? 0
			if done > 0 { rows.append(.work(id: "\(phase[0].id).work", Array(phase[..<done]))) }
			let thoughts = phase[done...].compactMap { if case .thought(_, let text, _) = $0 { text } else { nil } }
			if !thoughts.isEmpty { rows.append(.thoughts(id: phase[done].id, thoughts, isNewest: isNow)) }
			phase = []
		}
		let passing = isRunning ? [] : passing(in: work)
		for var item in folded(work) {
			if case .said(let id, let text) = item, !passing.contains(id) {
				close()
				rows.append(.text(id: id, text))
				continue
			}
			if case .step(var step) = item {
				step.isOver = !isRunning
				// Waiting for nothing says nothing.
				if step.kind == .wait, !step.isRunning, !step.failed { continue }
				item = .step(step)
			}
			if item.standsAlone {
				close()
				rows.append(.work(id: "\(item.id).work", [item]))
			} else { phase.append(item) }
		}
		close(isNow: isRunning)
		return rows
	}

	/// Of a long turn, the texts that only led to the next step: not the last one, nor the longest fifth, nor any that is
	/// long in itself. A turn of a few texts keeps them all.
	private static func passing(in work: [Turn.Work]) -> Set<String> {
		let said = work.compactMap { if case .said(let id, let text) = $0 { (id: id, length: text.count) } else { nil } }
		guard said.count > 3 else { return [] }
		let earlier = said.dropLast().sorted { $0.length > $1.length }
		return Set(earlier.dropFirst((said.count + 4) / 5).filter { $0.length < 400 }.map(\.id))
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
			case .said: count("% remark")
			case .thought: break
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
