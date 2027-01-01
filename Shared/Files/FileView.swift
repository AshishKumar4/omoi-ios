import ImageIO
import OmpKit
import PDFKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import WebKit

#if os(macOS)
	import AppKit
	import Quartz
#else
	import UIKit
#endif

/// A file of a computer as it is best read: Markdown as a reply is drawn, with its source on demand; code and text
/// colored by the core, with their lines numbered, at the lines a link names; a PDF, a picture, a page, a table; and all
/// else as the system's preview shows it (office files, sound, film). What nothing shows says so, and can be saved.
/// While its bytes come, how much came, and a way to give it up. A text shows its first bytes alone, and says so.
struct FileView: View {
	let read: FileRead
	/// The lines a link named, marked and scrolled to.
	let lines: ClosedRange<Int>?
	/// The source of a page or of Markdown, rather than the page.
	var showsSource = false

	var body: some View {
		switch read.state {
		case .reading(let have, let size) where read.url == nil: FileProgress(name: fileNameOf(path: read.path), have: have, size: size) { read.giveUp() }
		case .failed(let why) where read.url == nil: FileProblem(name: fileNameOf(path: read.path), why: why) { read.reload() }
		case .givenUp where read.url == nil: FileProblem(name: fileNameOf(path: read.path), why: "Given up. It was not read.") { read.reload() }
		default:
			if let url = read.url, let head = read.head {
				VStack(spacing: 0) {
					if read.isGone {
						Label("This file is gone from the computer. What shows is what it was.", systemImage: "exclamationmark.triangle")
							.font(.system(size: 12.5)).foregroundStyle(Color.attention).frame(maxWidth: .infinity).padding(8).background(Color.attention.opacity(0.1))
					}
					FileBody(head: head, size: read.size, name: fileNameOf(path: read.path), url: url, version: read.version, lines: lines, showsSource: showsSource)
				}
			} else {
				ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
			}
		}
	}

	/// What kind a file is, as the core says, by its name and its first bytes.
	static func kind(of read: FileRead) -> FileKind {
		fileKind(name: fileNameOf(path: read.path), head: read.head.map { Data($0.prefix(4096)) })
	}
}

/// A file, drawn as its kind asks: a text from its first bytes, all else from the app's copy of it on disk.
private struct FileBody: View {
	/// Its first bytes, at most `FileRead.previewBytes`.
	let head: Data
	let size: Int64
	let name: String
	let url: URL
	let version: Int
	let lines: ClosedRange<Int>?
	let showsSource: Bool

	var body: some View {
		let kind = fileKind(name: name, head: Data(head.prefix(4096)))
		switch kind {
		case .markdown where !showsSource && lines == nil:
			cut {
				ScrollView {
					MarkdownView(text: text, size: 15.5)
						.frame(maxWidth: 760, alignment: .leading)
						.padding(.horizontal, 28)
						.padding(.vertical, 22)
						.frame(maxWidth: .infinity)
				}
			}
		case .html where !showsSource: HTMLPage(url: url, version: version)
		case .markdown, .html, .code, .text:
			cut { CodeText(text: text, language: kind == .text ? .prose : CodeLanguage(name), lines: lines, version: version) }
		case .table: cut { ValuesTable(rows: fileTable(text: text, name: name)) }
		case .pdf: PDFPages(url: url, version: version)
		case .image: PictureView(url: url, size: size, name: name, version: version)
		case .media, .document, .unknown: SystemPreview(url: url, version: version)
		}
	}

	/// The text of its first bytes: a letter cut at their end is left out.
	private var text: String {
		let text = String(decoding: head, as: UTF8.self)
		return isCut && text.hasSuffix("\u{FFFD}") ? String(text.dropLast()) : text
	}

	private var isCut: Bool { Int64(head.count) < size }

	/// A text that shows only the first bytes of its file says so above them.
	@ViewBuilder private func cut(@ViewBuilder _ content: () -> some View) -> some View {
		VStack(spacing: 0) {
			if isCut {
				Label("Shows the first \(fileSizeText(bytes: UInt64(head.count))) of \(fileSizeText(bytes: UInt64(size))). Save a copy or open it with another app for all of it.", systemImage: "scissors")
					.font(.system(size: 12)).foregroundStyle(Color.quiet).frame(maxWidth: .infinity).padding(7).background(Color.card.opacity(0.6))
			}
			content()
		}
	}
}

/// A picture, drawn from the app's copy at the size a screen shows, off the main actor: a large one never comes into
/// memory whole.
private struct PictureView: View {
	let url: URL
	let size: Int64
	let name: String
	let version: Int
	@State private var picture: CGImage?
	@State private var cannot = false

	/// The most pixels of its longer side that are drawn.
	nonisolated private static let pixels = 4096

	var body: some View {
		Group {
			if let picture {
				ScrollView([.horizontal, .vertical]) {
					Image(decorative: picture, scale: 1).resizable().scaledToFit()
						.frame(maxWidth: CGFloat(picture.width), maxHeight: CGFloat(picture.height)).padding(16)
				}
				.frame(maxWidth: .infinity, maxHeight: .infinity)
			} else if cannot {
				SystemPreview(url: url, version: version)
			} else {
				ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
			}
		}
		.task(id: version) {
			picture = await Self.drawn(url)
			cannot = picture == nil
		}
	}

	@concurrent nonisolated private static func drawn(_ url: URL) async -> CGImage? {
		guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
		]
		return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
	}
}

/// How much of a file came, and a way to give it up.
struct FileProgress: View {
	let name: String
	let have: Int64
	let size: Int64?
	let giveUp: () -> Void

	var body: some View {
		VStack(spacing: 12) {
			Text(name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
			if let size, size > 0 {
				ProgressView(value: Double(have), total: Double(size)).frame(maxWidth: 280)
				Text("\(fileSizeText(bytes: UInt64(max(0, have)))) of \(fileSizeText(bytes: UInt64(size)))").font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.quiet)
			} else {
				ProgressView().controlSize(.small)
			}
			Button("Give Up", action: giveUp).buttonStyle(.bordered)
		}
		.padding(30)
		.frame(maxWidth: .infinity, maxHeight: .infinity)
	}
}

/// Why a file does not show, and a way to try again.
struct FileProblem: View {
	let name: String
	let why: String
	let again: () -> Void

	var body: some View {
		VStack(spacing: 12) {
			Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundStyle(Color.faint)
			Text(name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
			Text(why).font(.system(size: 13)).foregroundStyle(Color.quiet).multilineTextAlignment(.center)
			Button("Try Again", action: again).buttonStyle(.bordered)
		}
		.padding(30)
		.frame(maxWidth: .infinity, maxHeight: .infinity)
	}
}

/// A file nothing here shows: it can be saved, shared, or opened elsewhere.
struct FileCannotShow: View {
	let name: String

	var body: some View {
		VStack(spacing: 10) {
			Image(systemName: "doc").font(.system(size: 34)).foregroundStyle(Color.faint)
			Text(name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
			Text("This app cannot show this kind of file. Save a copy, or open it with another app.").font(.system(size: 13)).foregroundStyle(Color.quiet).multilineTextAlignment(.center).frame(maxWidth: 360)
		}
		.padding(30)
		.frame(maxWidth: .infinity, maxHeight: .infinity)
	}
}

/// Values of a table: the first row is its head; only the rows on screen are drawn.
private struct ValuesTable: View {
	let rows: [[String]]

	var body: some View {
		let columns = rows.map(\.count).max() ?? 0
		// As wide as the longest of the first rows, within reason.
		let widths = (0..<columns).map { column in CGFloat(min(40, max(4, rows.prefix(200).map { $0.indices.contains(column) ? $0[column].count : 0 }.max() ?? 4))) * 8 + 20 }
		ScrollView([.horizontal, .vertical]) {
			LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
				Section {
					ForEach(Array(rows.dropFirst().enumerated()), id: \.offset) { index, row in
						line(row, widths: widths).background(index % 2 == 0 ? Color.clear : Color.card.opacity(0.5))
					}
				} header: {
					line(rows.first ?? [], widths: widths).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.of(.yellow)).background(Color.page)
				}
			}
			.padding(12)
		}
	}

	private func line(_ row: [String], widths: [CGFloat]) -> some View {
		HStack(spacing: 0) {
			ForEach(Array(widths.enumerated()), id: \.offset) { column, width in
				Text(row.indices.contains(column) ? row[column] : "").lineLimit(1).truncationMode(.tail).textSelection(.enabled)
					.frame(width: width, alignment: .leading).padding(.vertical, 5)
			}
		}
		.font(.system(size: 12.5))
	}
}

// MARK: Code

/// The text of a file, colored by the core where it is code, with its lines numbered; the lines a link named are marked
/// and scrolled to once. A new state of the file keeps the reader's place.
struct CodeText: View {
	let text: String
	let language: CodeLanguage
	let lines: ClosedRange<Int>?
	let version: Int

	var body: some View { CodeTextView(letters: Self.letters(text, language: language, lines: lines), lines: lines, version: version) }

	/// The text as the system sets it: the core's colors, and the lines a link named on a ground of their own.
	@MainActor static func letters(_ text: String, language: CodeLanguage, lines: ClosedRange<Int>?) -> NSAttributedString {
		let font = Lettering.mono(12.5)
		let letters = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: PlatformColor(Color.ink)])
		for span in text.spans(as: language) { letters.addAttribute(.foregroundColor, value: PlatformColor(span.ink.color), range: NSRange(span.range, in: text)) }
		if let marked = Self.range(of: lines, in: text) { letters.addAttribute(.backgroundColor, value: PlatformColor(Color.accent.opacity(0.16)), range: marked) }
		return letters
	}

	/// Where lines `lines` stand in the text, counted from 1.
	static func range(of lines: ClosedRange<Int>?, in text: String) -> NSRange? {
		guard let lines else { return nil }
		let all = text as NSString
		var (start, end, line, at) = (-1, all.length, 1, 0)
		while at <= all.length {
			if line == lines.lowerBound, start < 0 { start = at }
			let next = all.range(of: "\n", range: NSRange(location: at, length: all.length - at))
			if line == lines.upperBound {
				end = next.location == NSNotFound ? all.length : next.location
				break
			}
			guard next.location != NSNotFound else { break }
			(at, line) = (next.location + 1, line + 1)
		}
		return start < 0 ? nil : NSRange(location: start, length: max(0, end - start))
	}
}

#if os(macOS)
	/// An NSTextView that only reads, with the numbers of its lines in a ruler beside it.
	private struct CodeTextView: NSViewRepresentable {
		let letters: NSAttributedString
		let lines: ClosedRange<Int>?
		let version: Int

		final class Coordinator {
			var version: Int?
		}

		func makeCoordinator() -> Coordinator { Coordinator() }

		func makeNSView(context _: Context) -> NSScrollView {
			let scroll = NSTextView.scrollableTextView()
			scroll.hasHorizontalScroller = true
			scroll.drawsBackground = false
			guard let view = scroll.documentView as? NSTextView else { return scroll }
			view.isEditable = false
			view.isSelectable = true
			view.drawsBackground = false
			view.textContainerInset = NSSize(width: 6, height: 10)
			// Code does not break into the next line: it scrolls.
			view.isHorizontallyResizable = true
			view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
			view.textContainer?.widthTracksTextView = false
			view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
			let numbers = LineNumbers(scrollView: scroll, orientation: .verticalRuler)
			numbers.clientView = view
			scroll.verticalRulerView = numbers
			scroll.hasVerticalRuler = true
			scroll.rulersVisible = true
			return scroll
		}

		func updateNSView(_ scroll: NSScrollView, context: Context) {
			guard context.coordinator.version != version, let view = scroll.documentView as? NSTextView else { return }
			let isFirst = context.coordinator.version == nil
			context.coordinator.version = version
			let place = scroll.contentView.bounds.origin
			view.textStorage?.setAttributedString(letters)
			(scroll.verticalRulerView as? LineNumbers)?.measure(letters.string as NSString)
			if isFirst, let marked = CodeText.range(of: lines, in: letters.string) {
				// Once laid out: the lines above it are measured then.
				DispatchQueue.main.async {
					view.scrollRangeToVisible(marked)
					view.setSelectedRange(NSRange(location: marked.location, length: 0))
				}
			} else if !isFirst {
				scroll.contentView.scroll(to: place)
				scroll.reflectScrolledClipView(scroll.contentView)
			}
		}
	}

	/// The numbers of the lines on screen, beside the text.
	private final class LineNumbers: NSRulerView {
		/// Where each line of the text starts, counted once for each state of it.
		private var starts = [0]

		func measure(_ text: NSString) {
			var starts = [0]
			var at = 0
			while at < text.length {
				let next = text.range(of: "\n", range: NSRange(location: at, length: text.length - at))
				guard next.location != NSNotFound else { break }
				at = next.location + 1
				starts.append(at)
			}
			self.starts = starts
			ruleThickness = CGFloat(String(starts.count).count) * 8 + 18
			needsDisplay = true
		}

		/// The line a place in the text is on, counted from 0.
		private func lineIndex(at place: Int) -> Int {
			var (low, high) = (0, starts.count - 1)
			while low < high {
				let middle = (low + high + 1) / 2
				if starts[middle] <= place { low = middle } else { high = middle - 1 }
			}
			return low
		}

		override func drawHashMarksAndLabels(in _: NSRect) {
			guard let view = clientView as? NSTextView, let layout = view.layoutManager, let container = view.textContainer, let scroll = scrollView else { return }
			let length = (view.string as NSString).length
			let visible = scroll.contentView.bounds
			let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
			let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
			let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular), .foregroundColor: NSColor(Color.faint)]
			// The first line on screen, and each after it that is.
			var line = lineIndex(at: characters.location)
			while line < starts.count, starts[line] <= min(NSMaxRange(characters), length) {
				let rect = starts[line] < length ? layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: starts[line]), effectiveRange: nil) : layout.extraLineFragmentRect
				let y = rect.minY + view.textContainerInset.height - visible.minY
				let label = "\(line + 1)" as NSString
				let size = label.size(withAttributes: attributes)
				label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y + (rect.height - size.height) / 2), withAttributes: attributes)
				if starts[line] >= length { break }
				line += 1
			}
		}
	}
#else
	/// A UITextView that only reads.
	private struct CodeTextView: UIViewRepresentable {
		let letters: NSAttributedString
		let lines: ClosedRange<Int>?
		let version: Int

		final class Coordinator {
			var version: Int?
		}

		func makeCoordinator() -> Coordinator { Coordinator() }

		func makeUIView(context _: Context) -> UITextView {
			let view = UITextView()
			view.isEditable = false
			view.isSelectable = true
			view.backgroundColor = .clear
			view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 24, right: 10)
			view.alwaysBounceVertical = true
			return view
		}

		func updateUIView(_ view: UITextView, context: Context) {
			guard context.coordinator.version != version else { return }
			let isFirst = context.coordinator.version == nil
			context.coordinator.version = version
			let place = view.contentOffset
			view.attributedText = letters
			if isFirst, let marked = CodeText.range(of: lines, in: letters.string) {
				DispatchQueue.main.async { view.scrollRangeToVisible(marked) }
			} else if !isFirst {
				view.setContentOffset(place, animated: false)
			}
		}
	}
#endif

// MARK: The system's own views

/// A PDF, page after page, as the system draws it; a new state keeps the page.
private struct PDFPages: View {
	let url: URL
	let version: Int

	var body: some View { Pages(url: url, version: version) }

	/// The version it shows.
	final class Shown {
		var version = -1
	}

	@MainActor static func made() -> PDFView {
		let view = PDFView()
		view.autoScales = true
		view.displayMode = .singlePageContinuous
		return view
	}

	/// The document anew only for a new state of the file, at the page the reader was on. The system reads its pages
	/// from the copy as they show.
	@MainActor static func show(_ url: URL, version: Int, in view: PDFView, shown: Shown) {
		guard shown.version != version else { return }
		shown.version = version
		let page = view.currentPage.flatMap { view.document?.index(for: $0) }
		view.document = PDFDocument(url: url)
		if let page, let document = view.document, page < document.pageCount, let at = document.page(at: page) { view.go(to: at) }
	}

	#if os(macOS)
		private struct Pages: NSViewRepresentable {
			let url: URL
			let version: Int
			func makeCoordinator() -> Shown { Shown() }
			func makeNSView(context _: Context) -> PDFView { PDFPages.made() }
			func updateNSView(_ view: PDFView, context: Context) { PDFPages.show(url, version: version, in: view, shown: context.coordinator) }
		}
	#else
		private struct Pages: UIViewRepresentable {
			let url: URL
			let version: Int
			func makeCoordinator() -> Shown { Shown() }
			func makeUIView(context _: Context) -> PDFView { PDFPages.made() }
			func updateUIView(_ view: PDFView, context: Context) { PDFPages.show(url, version: version, in: view, shown: context.coordinator) }
		}
	#endif
}

/// A page of HTML as a browser shows it; scripts run, as in a browser.
private struct HTMLPage: View {
	let url: URL
	let version: Int

	var body: some View { Page(url: url, version: version) }

	/// The version it shows.
	final class Shown {
		var version = -1
	}

	/// From the app's copy, which the page alone may read: the browser reads it, however large.
	@MainActor static func load(_ url: URL, version: Int, in view: WKWebView, shown: Shown) {
		guard shown.version != version else { return }
		shown.version = version
		view.loadFileURL(url, allowingReadAccessTo: url)
	}

	#if os(macOS)
		private struct Page: NSViewRepresentable {
			let url: URL
			let version: Int
			func makeCoordinator() -> Shown { Shown() }
			func makeNSView(context _: Context) -> WKWebView { WKWebView() }
			func updateNSView(_ view: WKWebView, context: Context) { HTMLPage.load(url, version: version, in: view, shown: context.coordinator) }
		}
	#else
		private struct Page: UIViewRepresentable {
			let url: URL
			let version: Int
			func makeCoordinator() -> Shown { Shown() }
			func makeUIView(context _: Context) -> WKWebView { WKWebView() }
			func updateUIView(_ view: WKWebView, context: Context) { HTMLPage.load(url, version: version, in: view, shown: context.coordinator) }
		}
	#endif
}

/// What the system's preview shows of a file: office files, sound, film, and the rest it knows.
struct SystemPreview: View {
	let url: URL
	let version: Int

	var body: some View { Preview(url: url, version: version) }

	#if os(macOS)
		private struct Preview: NSViewRepresentable {
			let url: URL
			let version: Int

			/// The version it shows.
			final class Shown {
				var version = -1
			}

			func makeCoordinator() -> Shown { Shown() }
			func makeNSView(context _: Context) -> QLPreviewView { QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView() }
			/// Anew only for a new state of the file: the same item again would start a film or a sound over.
			func updateNSView(_ view: QLPreviewView, context: Context) {
				guard context.coordinator.version != version else { return }
				context.coordinator.version = version
				view.previewItem = nil
				view.previewItem = url as NSURL
			}
		}
	#else
		private struct Preview: UIViewControllerRepresentable {
			let url: URL
			let version: Int

			final class Coordinator: NSObject, QLPreviewControllerDataSource {
				var url: URL
				var version = -1
				init(url: URL) { self.url = url }
				func numberOfPreviewItems(in _: QLPreviewController) -> Int { 1 }
				func previewController(_: QLPreviewController, previewItemAt _: Int) -> any QLPreviewItem { url as NSURL }
			}

			func makeCoordinator() -> Coordinator { Coordinator(url: url) }

			func makeUIViewController(context: Context) -> QLPreviewController {
				let preview = QLPreviewController()
				preview.dataSource = context.coordinator
				return preview
			}

			func updateUIViewController(_ preview: QLPreviewController, context: Context) {
				guard context.coordinator.version != version else { return }
				(context.coordinator.url, context.coordinator.version) = (url, version)
				preview.reloadData()
			}
		}
	#endif
}

/// A file of the computer as it leaves the app, shared or saved elsewhere: a copy of its own, made as it goes, so that
/// what another app does with it is never shown as the computer's.
nonisolated struct FileCopy: Transferable {
	let url: URL
	let name: String

	/// Once the app has the whole file.
	@MainActor init?(_ read: FileRead) {
		guard let url = read.url else { return nil }
		(self.url, name) = (url, fileNameOf(path: read.path))
	}

	static var transferRepresentation: some TransferRepresentation {
		FileRepresentation(exportedContentType: .data) { copy in SentTransferredFile(try await FileCache.export(copy.url, as: copy.name), allowAccessingOriginalFile: false) }
	}
}
