import Foundation
import OmoiCore
import OmpRpc

// What a session asks is read and answered by the shared core: one reader of its dialog and one answer builder for
// every app. The names here are those the views have always read.

public typealias Question = SessionQuestion

extension SessionQuestion: Identifiable {
	public typealias Part = QuestionPart
	public typealias Option = QuestionChoice
	public typealias Control = QuestionControl

	/// Marks the choice of writing an answer of one's own; no option can carry it.
	public static let other = questionOther()

	/// The question a session's dialog asks, or nil where it asks nothing the apps answer.
	init?(_ dialog: JSONValue?) {
		guard let dialog, let json = try? JSONEncoder().encode(dialog), let read = questionOf(dialog: String(decoding: json, as: UTF8.self)) else { return nil }
		self = read
	}

	/// Answers preset by the session, by part.
	public var preset: [String: Set<String>] { presetAnswers.mapValues(Set.init) }

	/// The reply, or nil while something required is missing.
	public func response(choices: [String: Set<String>], texts: [String: String]) -> JSONValue? {
		questionResponse(question: self, choices: choices.mapValues { Array($0) }, texts: texts).flatMap(Self.json)
	}

	/// The options one key answers, where there is one choice to make of at most nine options.
	public var quickOptions: [Option]? {
		guard let quick, let part = parts.first(where: { $0.id == quick.part }), case .choice(let options, _, _) = part.control else { return nil }
		return options
	}

	/// The reply that gives this one choice of a question one key answers.
	public func quickAnswer(_ option: Option) -> JSONValue? { questionQuickAnswer(question: self, choice: option.id).flatMap(Self.json) }

	private static func json(_ text: String) -> JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
}

extension QuestionPart: Identifiable {}
extension QuestionChoice: Identifiable {}
