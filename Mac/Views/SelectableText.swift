import AppKit
import OmpKit
import SwiftUI

/// The text with the selection of the system, over all its paragraphs; its menu can comment on what is selected.
struct SelectableText: NSViewRepresentable {
	let text: NSAttributedString
	let notes: [Note]
	/// What the comment being written is about: the selection fades while the keyboard is with the comment.
	let shows: NSRange?
	@Binding var selection: NSRange
	let comment: () -> Void
	let open: (Note.ID) -> Void

	func makeNSView(context: Context) -> NSScrollView {
		let paper = Paper()
		paper.textStorage?.setAttributedString(text)
		paper.isEditable = false
		paper.isSelectable = true
		paper.drawsBackground = false
		paper.textContainerInset = NSSize(width: 17, height: 12)
		paper.isVerticallyResizable = true
		paper.autoresizingMask = [.width]
		paper.textContainer?.widthTracksTextView = true
		paper.insertionPointColor = NSColor(Color.accent)
		paper.selectedTextAttributes = [.backgroundColor: NSColor(Color.accent.opacity(0.3))]
		paper.linkTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
		paper.setAccessibilityIdentifier("reader")
		paper.start = selection
		paper.delegate = context.coordinator
		paper.coordinator = context.coordinator
		let scroll = NSScrollView()
		scroll.documentView = paper
		scroll.hasVerticalScroller = true
		scroll.drawsBackground = false
		return scroll
	}

	func updateNSView(_ scroll: NSScrollView, context: Context) {
		context.coordinator.parent = self
		guard let paper = scroll.documentView as? Paper else { return }
		if paper.start == nil, paper.selectedRange() != selection { paper.setSelectedRange(selection) }
		paper.mark(notes, writing: shows)
	}

	func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

	final class Paper: NSTextView {
		/// Selected once the page has its place.
		var start: NSRange?
		weak var coordinator: Coordinator?
		private var marked: [Note] = []
		private var writing: NSRange?

		override func layout() {
			super.layout()
			guard let range = start, window != nil, bounds.height > 0 else { return }
			start = nil
			window?.makeFirstResponder(self)
			setSelectedRange(range)
			scrollRangeToVisible(range)
		}

		override func mouseDown(with event: NSEvent) {
			let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
			if let note = marked.first(where: { $0.range.map { NSLocationInRange(index, $0) } == true }), event.clickCount == 1 {
				coordinator?.parent.open(note.id)
				return
			}
			super.mouseDown(with: event)
		}

		func mark(_ notes: [Note], writing: NSRange?) {
			guard notes != marked || writing != self.writing, let storage = textStorage else { return }
			(marked, self.writing) = (notes, writing)
			let all = NSRange(location: 0, length: storage.length)
			storage.beginEditing()
			storage.removeAttribute(.backgroundColor, range: all)
			for note in notes {
				guard let range = note.range, NSMaxRange(range) <= storage.length else { continue }
				storage.addAttribute(.backgroundColor, value: NSColor(Color.attention.opacity(0.28)), range: range)
			}
			if let writing, writing.length > 0 { storage.addAttribute(.backgroundColor, value: NSColor(Color.accent.opacity(0.35)), range: writing) }
			storage.endEditing()
		}
	}

	final class Coordinator: NSObject, NSTextViewDelegate {
		var parent: SelectableText
		init(parent: SelectableText) { self.parent = parent }

		func textViewDidChangeSelection(_ notification: Notification) {
			guard let view = notification.object as? NSTextView, parent.selection != view.selectedRange() else { return }
			parent.selection = view.selectedRange()
		}

		func textView(_: NSTextView, menu: NSMenu, for _: NSEvent, at _: Int) -> NSMenu? {
			let item = NSMenuItem(title: "Comment", action: #selector(comment), keyEquivalent: "")
			item.target = self
			menu.insertItem(item, at: 0)
			menu.insertItem(.separator(), at: 1)
			return menu
		}

		@objc private func comment() { parent.comment() }
	}
}
