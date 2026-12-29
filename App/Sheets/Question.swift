import OmpKit
import OmpRpc
import SwiftUI

/// What a session asks, in one shape whichever dialog it came from.
struct Question: Identifiable {
	struct Part: Identifiable {
		enum Control {
			case choice(options: [Option], many: Bool, other: Bool)
			case text(placeholder: String, multiline: Bool)
			case card(yes: String, no: String)
		}

		var id: String
		var label: String
		var control: Control
		var required: Bool
	}

	struct Option: Identifiable, Hashable {
		var id: String
		var label: String
		var detail: String?
		var disabled = false
	}

	var id: String
	var title: String
	/// Text above the controls.
	var context: [String] = []
	var parts: [Part]
	/// Answers preset by the session, by part.
	var preset: [String: Set<String>] = [:]
	var prefill: [String: String] = [:]
	private var isForm = false

	init?(_ dialog: Wire.ExtensionUiRequest?) {
		switch dialog {
		case .select(let request):
			id = request.id
			title = request.title
			let options = request.options.enumerated().map { index, label in
				Option(id: label, label: label, detail: request.optionDetails.flatMap { $0.indices.contains(index) ? $0[index].description : nil })
			}
			parts = [Part(id: "value", label: "", control: .choice(options: options, many: false, other: false), required: true)]
		case .editor(let request):
			id = request.id
			title = request.title
			parts = [Part(id: "value", label: "", control: .text(placeholder: "", multiline: true), required: false)]
			prefill["value"] = request.prefill
		case .formFields(let request):
			id = request.id
			title = ""
			parts = []
			isForm = true
			for section in request.form.sections {
				if !section.title.isEmpty { if title.isEmpty { title = section.title.plain } else { context.append(section.title.plain) } }
				for block in section.blocks { add(block) }
			}
			for card in request.form.cards {
				let text = card.blocks.compactMap(Self.text).joined(separator: "\n")
				parts.append(Part(id: card.name, label: text, control: .card(yes: card.yes, no: card.no), required: false))
			}
			if title.isEmpty { title = parts.count == 1 && !parts[0].label.isEmpty ? parts[0].label : "Your answer is needed" }
			if parts.count == 1, parts[0].label == title { parts[0].label = "" }
		default: return nil
		}
	}

	private mutating func add(_ block: Wire.FormBlock) {
		guard case .field(let block) = block else {
			if let text = Self.text(block) { context.append(text) }
			return
		}
		switch block.field {
		case .choice(let field):
			let options = field.options.map { option in
				let label = option.label.plain
				// "Tea: a green one" is the choice and what it means.
				let rest = label.hasPrefix(option.value) ? label.dropFirst(option.value.count).drop { $0 == " " } : ""
				guard let mark = rest.first, ":—–-".contains(mark) else { return Option(id: option.value, label: label, disabled: option.disabled) }
				return Option(
					id: option.value, label: option.value, detail: rest.dropFirst().trimmingCharacters(in: .whitespaces), disabled: option.disabled)
			}
			parts.append(
				Part(
					id: field.name, label: field.label.plain, control: .choice(options: options, many: field.multi, other: field.other),
					required: field.required))
			preset[field.name] = Set(field.options.filter(\.checked).map(\.value))
		case .text(let field):
			parts.append(
				Part(
					id: field.name, label: field.label.plain, control: .text(placeholder: field.placeholder, multiline: field.multiline),
					required: field.required))
			prefill[field.name] = field.value
		case .unknown: break
		}
	}

	private static func text(_ block: Wire.FormBlock) -> String? {
		switch block {
		case .text(let block): block.spans.plain
		case .list(let block):
			block.items.enumerated().map { "\(block.ordered ? "\($0 + 1)." : "•") \($1.plain)" }.joined(separator: "\n")
		case .pre(let block): block.text
		case .table(let block): block.rows.map { $0.map(\.plain).joined(separator: "  ·  ") }.joined(separator: "\n")
		default: nil
		}
	}

	/// The reply, or nil while something required is missing.
	func response(choices: [String: Set<String>], texts: [String: String]) -> JSONValue? {
		var data: [String: JSONValue] = [:]
		for part in parts {
			let text = (texts[part.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
			switch part.control {
			case .text:
				if part.required, text.isEmpty { return nil }
				data[part.id] = .string(isForm ? text : texts[part.id] ?? "")
			case .card:
				// A card may be skipped.
				if let answer = choices[part.id]?.first { data[part.id] = .string(answer) }
			case .choice(let options, let many, _):
				var answers = options.map(\.id).filter { choices[part.id]?.contains($0) == true }
				if choices[part.id]?.contains(Self.other) == true, !text.isEmpty { answers.append(text) }
				if answers.isEmpty {
					if part.required { return nil }
				} else {
					data[part.id] = many ? .array(answers.map(JSONValue.string)) : .string(answers[0])
				}
			}
		}
		// Every part may be optional, but an empty answer is only ever a slip.
		if isForm, !data.contains(where: { $0.value != .string("") }) { return nil }
		return .object(["id": .string(id), isForm ? "data" : "value": isForm ? .object(data) : data["value"] ?? .string("")])
	}

	/// Marks the free-text choice; no option can carry it.
	static let other = "\u{0}other"
}

extension [Wire.FormSpan] {
	fileprivate var plain: String { map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension HubSession {
	var question: Question? { Question(dialog) }
}

struct QuestionSheet: View {
	let remote: Remote
	let pid: Int
	@Environment(\.dismiss) private var dismiss
	@State private var choices: [String: Set<String>] = [:]
	@State private var texts: [String: String] = [:]
	@State private var shown: String?
	@State private var sending = false
	@State private var problem: String?

	private var question: Question? { remote.sessions.first { $0.pid == pid }?.question }

	var body: some View {
		ScrollView {
			if let question {
				VStack(alignment: .leading, spacing: 18) {
					Text(question.title).font(.title2.bold())
					ForEach(Array(question.context.enumerated()), id: \.offset) { Text($1).foregroundStyle(Color.quiet) }
					ForEach(question.parts) { part in 
						PartView(
							part: part, chosen: Binding(get: { choices[part.id] ?? [] }, set: { choices[part.id] = $0 }),
							text: Binding(get: { texts[part.id] ?? "" }, set: { texts[part.id] = $0 }))
					 }
				}
				.padding(22)
				.onChange(of: question.id, initial: true) {
					// Another question took its place: start over with what that one presets.
					shown = question.id
					choices = question.preset
					texts = question.prefill
					problem = nil
				}
			}
		}
		.safeAreaInset(edge: .bottom) {
			VStack(spacing: 8) {
				if let problem { Text(problem).font(.callout).foregroundStyle(Color.bad) }
				Button("Send answer") { Task { await send() } }
					.buttonStyle(ProminentButton())
					.disabled(sending || !remote.isCurrent || question?.response(choices: choices, texts: texts) == nil)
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

	private func send() async {
		guard let response = question?.response(choices: choices, texts: texts) else { return }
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
					ChoiceRow(label: option.label, detail: option.detail, many: many, isOn: chosen.contains(option.id)) { pick(option.id, many) }
						.disabled(option.disabled)
				}
				if other {
					ChoiceRow(label: "Write my own answer", detail: nil, many: many, isOn: chosen.contains(Question.other)) { pick(Question.other, many) }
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
	let isOn: Bool
	let action: () -> Void

	var body: some View {
		Button(action: action) {
			HStack(spacing: 14) {
				Image(systemName: many ? (isOn ? "checkmark.square.fill" : "square") : (isOn ? "largecircle.fill.circle" : "circle"))
					.font(.title3)
					.foregroundStyle(isOn ? Color.accent : .faint)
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
