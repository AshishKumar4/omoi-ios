import OmpKit
import OmpRpc
import SwiftUI

/// What a session asks, answered where it is asked: a choice takes its number, Return sends.
struct QuestionCard: View {
	let computer: Computer
	let pid: Int
	let question: Question
	@State private var choices: [String: Set<String>] = [:]
	@State private var texts: [String: String] = [:]
	@State private var sending = false
	@State private var problem: String?
	/// The question the user chose or wrote for: an answer goes only to the question it was given on.
	@State private var answered: String?
	/// The height all of it needs: a number picks an answer only while every answer is in sight.
	@State private var height: CGFloat = 0
	@FocusState private var hasKeyboard: Bool
	@Environment(\.kept) private var kept
	@Environment(\.takesKeyboard) private var takesKeyboard
	@Environment(\.keyboardAsked) private var keyboardAsked

	/// The most the question takes of the part; the rest of it scrolls.
	private static let most: CGFloat = 380
	private var isFocused: Bool { kept?.hasFocus == true }
	private var isAllShown: Bool { height <= Self.most }

	/// Nothing is sent that the user did not give for this very question, not even what it presets.
	private var response: JSONValue? { answered == question.id ? question.response(choices: choices, texts: texts) : nil }
	/// The one choice that numbers its options: where one key answers the question, as the core says.
	private var numbered: (part: Question.Part, options: [Question.Option])? {
		guard let quick = question.quick, let part = question.parts.first(where: { $0.id == quick.part }), let options = question.quickOptions else { return nil }
		return (part, options)
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			ScrollView {
				VStack(alignment: .leading, spacing: 10) {
					Text(question.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.attention)
					ForEach(Array(question.context.enumerated()), id: \.offset) { Text($1).font(.system(size: 13)).foregroundStyle(Color.quiet) }
					ForEach(question.parts) { part in
						VStack(alignment: .leading, spacing: 6) {
							if !part.label.isEmpty { Text(part.label).font(.system(size: 13, weight: .semibold)) }
							control(part)
						}
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
			}
			.frame(height: min(height, Self.most))
			.scrollIndicators(isAllShown ? .never : .automatic)
			HStack(spacing: 12) {
				if let problem { Text(problem).font(.system(size: 12)).foregroundStyle(Color.bad) }
				Spacer(minLength: 0)
				Button(sending ? "Sending…" : "Send answer", action: send)
					.buttonStyle(.borderedProminent)
					.tint(.attention)
					.disabled(sending || response == nil || !computer.remote.isCurrent)
			}
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 14)
		.background(Color.card, in: .rect(cornerRadius: 12, style: .continuous))
		.overlay(alignment: .leading) { UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12).fill(Color.attention).frame(width: 3) }
		.focusable()
		.focused($hasKeyboard)
		.focusEffectDisabled()
		.onKeyPress(characters: .decimalDigits) { press in pick(press.characters) }
		.onKeyPress(.return) {
			send()
			return .handled
		}
		.onAppear { hasKeyboard = isFocused }
		.onChange(of: isFocused) { hasKeyboard = isFocused }
		.onChange(of: hasKeyboard) { if hasKeyboard { takesKeyboard() } }
		.onChange(of: keyboardAsked) { if isFocused { hasKeyboard = true } }
		.onChange(of: question.id, initial: true) {
			// Another question took its place: it starts with what that one presets.
			choices = question.preset
			texts = question.prefill
			problem = nil
			answered = nil
		}
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Question: \(question.title)")
	}

	@ViewBuilder private func control(_ part: Question.Part) -> some View {
		switch part.control {
		case .choice(let options, let many, let other):
			// Numbers only while every answer is in sight: one that is not can not be meant.
			let numbers = isAllShown && numbered?.part.id == part.id
			ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
				ChoiceLine(number: numbers ? index + 1 : nil, label: option.label, detail: option.detail, many: many, mark: option.mark, isOn: choices[part.id]?.contains(option.id) == true) { if !option.disabled { choose(option.id, in: part.id, many: many) } }
					.disabled(option.disabled)
			}
			if other {
				ChoiceLine(number: nil, label: "Write my own answer", detail: nil, many: many, mark: nil, isOn: choices[part.id]?.contains(Question.other) == true) { choose(Question.other, in: part.id, many: many) }
				if choices[part.id]?.contains(Question.other) == true { field(part.id, "Your answer", multiline: true) }
			}
		case .text(let placeholder, let multiline): field(part.id, placeholder, multiline: multiline)
		case .card(let yes, let no):
			HStack {
				Button(no) { choose("false", in: part.id, many: false) }.buttonStyle(.bordered).tint(choices[part.id] == ["false"] ? .accent : nil)
				Button(yes) { choose("true", in: part.id, many: false) }.buttonStyle(.bordered).tint(choices[part.id] == ["true"] ? .accent : nil)
			}
		}
	}

	private func field(_ id: String, _ placeholder: String, multiline: Bool) -> some View {
		TextField(placeholder, text: Binding(get: { texts[id] ?? "" }, set: { texts[id] = $0; answered = question.id }), axis: multiline ? .vertical : .horizontal)
			.textFieldStyle(.plain)
			.lineLimit(multiline ? 2...8 : 1...1)
			.font(.system(size: 13))
			.padding(8)
			.background(Color.raised, in: .rect(cornerRadius: 8))
	}

	private func choose(_ id: String, in part: String, many: Bool) {
		if many { choices[part, default: []].formSymmetricDifference([id]) } else { choices[part] = [id] }
		answered = question.id
	}

	/// A number picks that option.
	private func pick(_ characters: String) -> KeyPress.Result {
		guard isAllShown, case let (part, options)? = numbered, let number = Int(characters), (1...options.count).contains(number), !options[number - 1].disabled else { return .ignored }
		guard case .choice(_, let many, _) = part.control else { return .ignored }
		choose(options[number - 1].id, in: part.id, many: many)
		return .handled
	}

	private func send() {
		// The response carries the id of the question it was given on, and the PC refuses it for another one.
		guard let response, !sending else { return }
		sending = true
		problem = nil
		Task {
			do { _ = try await computer.remote.ask(.answer(pid, response)) } catch { problem = error.localizedDescription }
			sending = false
		}
	}
}

private struct ChoiceLine: View {
	let number: Int?
	let label: String
	let detail: String?
	let many: Bool
	/// Of a checklist: ticked or not, as the session has it; what is picked now is the one to toggle.
	let mark: Bool?
	let isOn: Bool
	let action: () -> Void

	var body: some View {
		Button(action: action) {
			HStack(alignment: .firstTextBaseline, spacing: 10) {
				Group {
					if let number { Text("\(number)").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(isOn ? Color.inverse : .accent) } else {
						Image(systemName: mark.map { $0 ? "checkmark.square.fill" : "square" } ?? (many ? (isOn ? "checkmark.square.fill" : "square") : (isOn ? "largecircle.fill.circle" : "circle"))).font(.system(size: 12)).foregroundStyle(isOn ? Color.inverse : mark == true ? .accent : .faint)
					}
				}
				.frame(width: 20, height: 20)
				.background(isOn ? Color.accent : Color.raised, in: .rect(cornerRadius: 5))
				Text(label).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color.ink)
				if let detail { Text(detail).font(.system(size: 13)).foregroundStyle(Color.quiet).lineLimit(2) }
				Spacer(minLength: 0)
			}
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(isOn ? .isSelected : [])
	}
}
