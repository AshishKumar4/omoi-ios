import OmpKit
import SwiftUI
import UIKit

/// The text with the selection of the system: SwiftUI's own stays inside one paragraph and does not tell what it holds.
struct SelectableText: UIViewRepresentable {
	let text: NSAttributedString
	let notes: [Note]
	/// What the comment being written is about: the system hides the selection while the keyboard is with the comment.
	let shows: NSRange?
	@Binding var selection: NSRange
	let comment: () -> Void
	/// Pins what is selected for the agents, where the session has `/keep`.
	var pin: (() -> Void)?
	let open: (Note.ID) -> Void

	func makeUIView(context: Context) -> Paper {
		let view = Paper()
		view.attributedText = text
		view.isEditable = false
		view.backgroundColor = .clear
		view.tintColor = UIColor(Color.accent)
		view.linkTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue]
		view.textContainerInset = UIEdgeInsets(top: 10, left: 17, bottom: 24, right: 17)
		view.accessibilityIdentifier = "reader"
		view.start = selection
		view.delegate = context.coordinator
		return view
	}

	func updateUIView(_ view: Paper, context: Context) {
		context.coordinator.parent = self
		if view.start == nil, view.selectedRange != selection { view.selectedRange = selection }
		view.mark(notes, writing: shows)
	}

	func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

	final class Paper: UITextView {
		/// Selected once the page has its place.
		var start: NSRange?
		private var marked: [Note] = []
		private var writing: NSRange?

		override func layoutSubviews() {
			super.layoutSubviews()
			guard let range = start, window != nil, bounds.height > 0 else { return }
			start = nil
			becomeFirstResponder()
			selectedRange = range
			guard let from = position(from: beginningOfDocument, offset: range.location) else { return }
			// A little text above it says where one is.
			let highest = max(0, contentSize.height - bounds.height)
			setContentOffset(CGPoint(x: 0, y: min(highest, max(0, caretRect(for: from).minY - bounds.height / 5))), animated: false)
		}

		func mark(_ notes: [Note], writing: NSRange?) {
			guard notes != marked || writing != self.writing else { return }
			(marked, self.writing) = (notes, writing)
			let all = NSRange(location: 0, length: textStorage.length)
			textStorage.beginEditing()
			textStorage.removeAttribute(.backgroundColor, range: all)
			textStorage.removeAttribute(.textItemTag, range: all)
			for note in notes {
				guard let range = note.range, NSMaxRange(range) <= textStorage.length else { continue }
				textStorage.addAttributes([.backgroundColor: UIColor(Color.attention.opacity(0.28)), .textItemTag: note.id.uuidString], range: range)
			}
			if let writing, writing.length > 0 { textStorage.addAttribute(.backgroundColor, value: UIColor(Color.accent.opacity(0.35)), range: writing) }
			textStorage.endEditing()
		}
	}

	final class Coordinator: NSObject, UITextViewDelegate {
		var parent: SelectableText
		init(parent: SelectableText) { self.parent = parent }

		func textViewDidChangeSelection(_ view: UITextView) {
			if parent.selection != view.selectedRange { parent.selection = view.selectedRange }
		}

		func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
			let pin = parent.pin.map { pin in UIAction(title: "Pin for the Agents", image: UIImage(systemName: "pin")) { _ in pin() } }
			return UIMenu(children: [UIAction(title: "Comment") { [weak self] _ in self?.parent.comment() }] + (pin.map { [$0] } ?? []) + suggestedActions)
		}

		func textView(_ view: UITextView, primaryActionFor item: UITextItem, defaultAction: UIAction) -> UIAction? {
			guard case .tag(let tag) = item.content, let id = UUID(uuidString: tag) else { return defaultAction }
			return UIAction { [weak self] _ in self?.parent.open(id) }
		}

		func textView(_ view: UITextView, menuConfigurationFor item: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
			if case .tag = item.content { nil } else { UITextItem.MenuConfiguration(menu: defaultMenu) }
		}
	}
}
