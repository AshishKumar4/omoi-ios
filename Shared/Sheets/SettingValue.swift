import OmpKit
import OmpRpc

extension Setting {
	/// Its value as a field shows it.
	var shownValue: String {
		switch value {
		case .string(let text): text
		case .number(let number): number.formatted(.number.grouping(.never))
		case .bool(let on): on ? "true" : "false"
		default: ""
		}
	}

	/// What a typed or chosen text means for it: a number for a setting of numbers.
	func value(of text: String) -> JSONValue { type == "number" ? Double(text).map(JSONValue.number) ?? .string(text) : .string(text) }

	/// It takes a choice of a list, rather than many values.
	var takesOneChoice: Bool { !(choices ?? []).isEmpty && type != "array" && type != "record" }
}
