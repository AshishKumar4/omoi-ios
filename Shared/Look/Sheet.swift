import SwiftUI

extension View {
	/// The shape every sheet has: the page's own color, corners that follow the screen's.
	func sheetLook() -> some View {
		presentationBackground(Color.page).presentationCornerRadius(46).presentationDragIndicator(.visible)
	}
}

/// How a sheet's own way out closes it: as the system dismisses a sheet, unless the window around says otherwise, as
/// the pictures tool's checks do to see that it happened.
struct SheetClose {
	let run: @MainActor () -> Void
}

extension EnvironmentValues {
	@Entry var sheetClose: SheetClose?
}

extension DismissAction {
	/// Closes the sheet by the way the window around gives, or the system's.
	@MainActor func callAsFunction(_ close: SheetClose?) {
		if let close { close.run() } else { self() }
	}
}

/// A page with a title that leaves when it is scrolled.
struct Page<Content: View>: View {
	let title: String
	var note: String?
	var top: CGFloat = 30
	@ViewBuilder let content: Content

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 26) {
				VStack(alignment: .leading, spacing: 3) {
					Text(title).font(.system(size: 30, weight: .bold))
					if let note { Text(note).font(.meta).foregroundStyle(Color.quiet) }
				}
				.padding(.trailing, 50)
				content
			}
			.padding(.horizontal, 22)
			.padding(.top, top)
			.padding(.bottom, 40)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.scrollIndicators(.hidden)
		.background(Color.page)
	}
}

/// A sheet, and one way out of it. On the Mac its bar has the way back from a level inside it ("‹ Controls"), and
/// Done or Cancel, which Esc presses: Esc goes back one level, and out from the first.
struct SheetPage<Content: View>: View {
	let title: String
	var note: String?
	/// Of a level inside the sheet: where its way back leads, and how.
	var back: (title: String, go: () -> Void)?
	/// What the way out says: Done, or Cancel for a sheet that starts something.
	var close = "Done"
	@ViewBuilder let content: Content
	@Environment(\.dismiss) private var dismiss
	@Environment(\.sheetClose) private var sheetClose

	var body: some View {
		#if os(macOS)
			VStack(spacing: 0) {
				HStack(spacing: 10) {
					if let back {
						Button { back.go() } label: { Label(back.title, systemImage: "chevron.left") }
							.keyboardShortcut(.cancelAction)
							.help("Back to \(back.title) (Esc)")
					}
					Spacer(minLength: 0)
					Button(close) { dismiss(sheetClose) }
						.keyboardShortcut(back == nil ? .cancelAction : nil)
						.help(back == nil ? "\(close) (Esc)" : close)
				}
				.padding(.horizontal, 16)
				.frame(height: 44)
				Divider()
				Page(title: title, note: note, top: 18) { content }
			}
			.background(Color.page)
		#else
			Page(title: title, note: note) { content }
				.overlay(alignment: .topTrailing) {
					Button("Close", systemImage: "xmark") { dismiss() }
						.labelStyle(.iconOnly).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.ink).frame(width: 38, height: 38)
						.glassEffect(.regular.interactive(), in: .circle)
						.padding(.top, 26)
						.padding(.trailing, 18)
				}
				.sheetLook()
		#endif
	}
}

struct Heading: View {
	let text: String
	init(_ text: String) { self.text = text }
	var body: some View { Text(text).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.quiet) }
}

/// Why there is nothing to show, or that it is on its way.
struct Waiting<Value: Decodable & Sendable>: View {
	let fetched: Fetched<Value>
	var body: some View {
		if fetched.value == nil {
			if let problem = fetched.problem, !fetched.isLoading {
				Label("Could not load this: \(problem)", systemImage: "exclamationmark.triangle").font(.system(size: 15)).foregroundStyle(Color.quiet)
			} else {
				ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
			}
		}
	}
}
