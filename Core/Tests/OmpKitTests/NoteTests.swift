import Foundation
import Testing

@testable import OmpKit

@Test func aNoteStaysWithItsWordsWhenTheTextGrows() {
	let shown = "One\n    two = 2\nthree"
	let note = Note(on: NSRange(shown.range(of: "    two = 2\n")!, in: shown), of: shown, text: "Why?")
	#expect(note.quote == "    two = 2" && note.anchored(in: shown + " and four") == note)
	let moved = note.anchored(in: "Zero\n" + shown)
	#expect(moved.id == note.id && moved.range?.location == 9 && moved.text == "Why?")
	let gone = note.anchored(in: "Short")
	#expect(gone.range == nil && gone.quote == "    two = 2")
}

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
		notes.message() == """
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

@Test func commentsOnSeveralTextsSayWhichTheyAreOn() {
	let notes = [
		Note(quote: "retry twice", text: "Why twice?", source: "your reply"),
		Note(quote: nil, text: "Good table.", source: "the table"),
		Note(quote: "Fix it.\nNow.", text: "And test it.", source: "my message"),
	]
	#expect(
		notes.message(with: "Then go on.") == """
			# Feedback

			## 1. Feedback on this part of your reply:

			"retry twice"

			Why twice?

			## 2. Feedback on all of the table

			Good table.

			## 3. Feedback on this part of my message:

			```text
			Fix it.
			Now.
			```

			And test it.

			## Overall

			Then go on.
			""")
	// A command goes alone, and they wait.
	#expect(notes.message(with: "/reground") == nil && [Note]().message(with: "Go on.") == nil)
}
