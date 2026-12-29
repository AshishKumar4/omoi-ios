import Foundation
import Testing

@testable import OmpKit

@Test func commentsBecomeOneMessage() {
	let shown = "Café 🚀 plan\nUse `x`\nand y\nEnd"
	let part = { (words: String) in NSRange(shown.range(of: words)!, in: shown) }
	let notes = [
		Note(on: part("🚀 plan"), of: shown, text: "Which one?"),
		Note(on: part("Use `x`\nand y\n"), of: shown, text: "Only y."),
		Note(on: NSRange(location: 4, length: 0), of: shown, text: "Shorter, please."),
	]
	#expect(notes.map(\.range) == [part("🚀 plan"), part("Use `x`\nand y\n"), nil])
	#expect(
		notes.feedback(on: "your reply") == """
			# Feedback on your reply

			## 1. Feedback on this part:

			"🚀 plan"

			Which one?

			## 2. Feedback on this part:

			```text
			Use `x`
			and y
			```

			Only y.

			## 3. General feedback

			Shorter, please.
			""")
}
