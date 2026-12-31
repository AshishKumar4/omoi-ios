import OmpKit
import OmpRpc
import SwiftUI

/// What a session asks, all of it, to answer here: the shared core reads it and builds the answer.
struct QuestionSheet: View {
	let remote: Remote
	let pid: Int
	@Environment(\.dismiss) private var dismiss
	@State private var choices: [String: Set<String>] = [:]
	@State private var texts: [String: String] = [:]
	@State private var shown: String?
	/// The question the user chose or wrote for: an answer goes only to the question it was given on.
	@State private var answered: String?
	@State private var sending = false
	@State private var problem: String?

	private var question: Question? { remote.sessions.first { $0.pid == pid }?.question }
	/// The answer to the question the choices were made on, built now; none for one that took its place since.
	private var response: JSONValue? {
		guard let question, shown == question.id, answered == question.id else { return nil }
		return question.response(choices: choices, texts: texts)
	}

	var body: some View {
		ScrollView {
			if let question {
				VStack(alignment: .leading, spacing: 18) {
					Text(question.title).font(.title2.bold())
					ForEach(Array(question.context.enumerated()), id: \.offset) { Text($1).foregroundStyle(Color.quiet) }
					ForEach(question.parts) { part in 
						PartView(
							part: part,
							chosen: Binding(get: { choices[part.id] ?? [] }, set: { (choices[part.id], answered) = ($0, question.id) }),
							text: Binding(get: { texts[part.id] ?? "" }, set: { (texts[part.id], answered) = ($0, question.id) }))
					 }
				}
				.padding(22)
				.onChange(of: question.id, initial: true) {
					// Another question took its place: start over with what that one presets.
					shown = question.id
					choices = question.preset
					texts = question.prefill
					(problem, answered) = (nil, nil)
				}
			}
		}
		.safeAreaInset(edge: .bottom) {
			VStack(spacing: 8) {
				if let problem { Text(problem).font(.callout).foregroundStyle(Color.bad) }
				// Built at the tap, for the question it was given on; the PC refuses it for another one.
				Button("Send answer") { if let response { Task { await send(response) } } }
					.buttonStyle(ProminentButton())
					.disabled(sending || !remote.isCurrent || response == nil)
			}
			.padding(.horizontal, 22)
			.padding(.bottom, 8)
		}
		.background(Color.card)
		.presentationDetents([.medium, .large])
		.presentationDragIndicator(.visible)
		.sensoryFeedback(.selection, trigger: choices)
		// Answered on the PC, or here.
		.onChange(of: question == nil) { _, answered in if answered { dismiss() } }
	}

	private func send(_ response: JSONValue) async {
		sending = true
		defer { sending = false }
		do { _ = try await remote.ask(.answer(pid, response)) } catch { problem = error.localizedDescription }
	}
}

private struct PartView: View {
	let part: Question.Part
	@Binding var chosen: Set<String>
	@Binding var text: String

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			if !part.label.isEmpty { Text(part.label).font(.headline) }
			switch part.control {
			case .choice(let options, let many, let other):
				ForEach(options) { option in
					ChoiceRow(label: option.label, detail: option.detail, many: many, mark: option.mark, isOn: chosen.contains(option.id)) { if !option.disabled { pick(option.id, many) } }
						.disabled(option.disabled)
				}
				if other {
					ChoiceRow(label: "Write my own answer", detail: nil, many: many, mark: nil, isOn: chosen.contains(Question.other)) { pick(Question.other, many) }
					if chosen.contains(Question.other) { field("Your answer", multiline: true) }
				}
			case .text(let placeholder, let multiline): field(placeholder, multiline: multiline)
			case .card(let yes, let no):
				HStack {
					choice(no, "false")
					choice(yes, "true")
				}
			}
		}
	}

	private func field(_ placeholder: String, multiline: Bool) -> some View {
		TextField(placeholder, text: $text, axis: multiline ? .vertical : .horizontal)
			.lineLimit(multiline ? 2...10 : 1...1)
			.padding(14)
			.background(Color.raised, in: .rect(cornerRadius: 14))
	}

	private func choice(_ label: String, _ value: String) -> some View {
		Button { chosen = [value] } label: {
			Text(label).font(.headline).frame(maxWidth: .infinity, minHeight: 50)
		}
		.buttonStyle(.plain)
		.background(Color.raised, in: .rect(cornerRadius: 14))
		.overlay { if chosen.contains(value) { RoundedRectangle(cornerRadius: 14).stroke(Color.accent, lineWidth: 2) } }
		.accessibilityAddTraits(chosen.contains(value) ? .isSelected : [])
	}

	private func pick(_ id: String, _ many: Bool) {
		if many { chosen.formSymmetricDifference([id]) } else { chosen = [id] }
	}
}

private struct ChoiceRow: View {
	let label: String
	let detail: String?
	let many: Bool
	/// Of a checklist: ticked or not, as the session has it; what is picked now is the one to toggle.
	let mark: Bool?
	let isOn: Bool
	let action: () -> Void

	var body: some View {
		Button(action: action) {
			HStack(spacing: 14) {
				Image(systemName: mark.map { $0 ? "checkmark.square.fill" : "square" } ?? (many ? (isOn ? "checkmark.square.fill" : "square") : (isOn ? "largecircle.fill.circle" : "circle")))
					.font(.title3)
					.foregroundStyle(mark == true || mark == nil && isOn ? Color.accent : .faint)
				VStack(alignment: .leading, spacing: 3) {
					Text(label).font(.body.weight(.semibold))
					if let detail { Text(detail).font(.subheadline).foregroundStyle(Color.quiet) }
				}
				Spacer(minLength: 0)
			}
			.padding(14)
			.background(Color.raised, in: .rect(cornerRadius: 16))
			.overlay { if isOn { RoundedRectangle(cornerRadius: 16).stroke(Color.accent, lineWidth: 2) } }
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(isOn ? .isSelected : [])
	}
}
