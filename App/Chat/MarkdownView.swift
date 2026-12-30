import OmpKit
import SwiftUI

struct MarkdownView: View, Equatable {
	let text: String
	/// Still being written: the last words fade in.
	var isWet = false
	var size: CGFloat = 16.5
	/// As wide as there is room, or as its text.
	var fills = true
	/// All of it, where `text` is only the start.
	var whole: String?
	/// Whose text it is, when it is not the session's own.
	var source: String?

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			let blocks = MarkdownBlock.blocks(of: text)
			ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
				view(of: block, isWet: isWet && index == blocks.count - 1).opensToRead(whole ?? text, block: index, from: source)
			}
		}
		.font(.text(size))
		.foregroundStyle(Color.ink)
		.frame(maxWidth: fills ? .infinity : nil, alignment: .leading)
	}

	@ViewBuilder private func view(of block: MarkdownBlock, isWet: Bool) -> some View {
		switch block {
		case .paragraph(let text): Text(isWet ? Self.drying(Self.inline(text)) : Self.inline(text)).lineSpacing(4.5)
		case .heading(let level, let text):
			Text(Self.inline(text)).font(.text(level < 2 ? size + 5 : level == 2 ? size + 2.5 : size + 0.5, .bold)).foregroundStyle(Self.heading(level)).padding(.top, 7)
		case .item(let depth, let marker, let text):
			HStack(alignment: .firstTextBaseline, spacing: 9) {
				if marker == "•" { Circle().fill(Color.accent.opacity(depth > 0 ? 0.55 : 1)).frame(width: 5.5, height: 5.5).offset(y: -3) } else {
					Text(marker).font(.mono(size - 2.5, .semibold)).foregroundStyle(Color.accent).frame(minWidth: 19, alignment: .leading)
				}
				Text(Self.inline(text)).lineSpacing(3.5)
			}
			.padding(.leading, CGFloat(depth) * 18 + 2)
		case .quote(let text):
			Text(Self.inline(text)).italic().lineSpacing(3.5).foregroundStyle(Color.quiet).padding(.leading, 13)
				.overlay(alignment: .leading) { Capsule().fill(Color.accent.opacity(0.7)).frame(width: 3) }
		case .code(let language, let code, let isNested): CodeBlock(language: language, code: code).padding(.leading, isNested ? 20 : 0)
		case .table(let rows, let trailing): TableView(rows: rows, trailing: trailing, size: size)
		case .rule: Rectangle().fill(Color.hair).frame(height: 1).padding(.vertical, 4)
		}
	}

	private static func drying(_ text: AttributedString) -> AttributedString {
		var text = text
		let steps = 5
		var end = text.endIndex
		for step in 0..<steps {
			guard let start = text.characters.index(end, offsetBy: -7, limitedBy: text.startIndex) else { break }
			text[start..<end].foregroundColor = .ink.opacity(0.22 + 0.15 * Double(step))
			end = start
		}
		return text
	}

	/// As in OMP's terminal: a hue for each depth.
	static func heading(_ level: Int) -> Color { .of(level < 2 ? .magenta : level == 2 ? .yellow : .blue2) }

	/// Emphasis, code and links in the colors OMP's terminal gives them.
	static func inline(_ text: String, codeSize: CGFloat = 14) -> AttributedString {
		let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
		var styled = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
		for run in styled.runs {
			if run.inlinePresentationIntent?.contains(.code) == true {
				styled[run.range].font = .mono(codeSize)
				styled[run.range].foregroundColor = .of(.green)
			} else if let link = run.link {
				// A file is on the PC: its name says which, and a tap could not open it.
				let opens = link.scheme?.hasPrefix("http") == true || link.scheme == "mailto"
				if !opens { styled[run.range].link = nil }
				styled[run.range].foregroundColor = .of(opens ? .link : .green)
				styled[run.range].underlineStyle = opens ? .single : nil
			} else if let intent = run.inlinePresentationIntent, intent.contains(.stronglyEmphasized) || intent.contains(.emphasized) {
				styled[run.range].foregroundColor = .of(.magenta)
			}
		}
		return text.contains("://") ? linked(styled) : styled
	}

	private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

	/// Addresses that stand in the text as they are.
	private static func linked(_ text: AttributedString) -> AttributedString {
		var text = text
		let plain = String(text.characters)
		for match in links?.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) ?? [] {
			guard let url = match.url, url.scheme?.hasPrefix("http") == true, let range = Range(match.range, in: text) else { continue }
			guard text[range].runs.allSatisfy({ $0.link == nil && $0.inlinePresentationIntent?.contains(.code) != true }) else { continue }
			text[range].link = url
			text[range].foregroundColor = .of(.link)
			text[range].underlineStyle = .single
		}
		return text
	}
}

private struct CodeBlock: View {
	let language: String
	let code: String
	@State private var copied = false
	@State private var isOpen = false
	@Environment(\.reveal) private var reveal

	private static let few = 18

	/// Commands and plain text break into the next line. Code does not, nor what is drawn with characters.
	private var breaks: Bool {
		guard ["", "text", "txt", "sh", "bash", "shell", "zsh", "console", "markdown", "md"].contains(language.lowercased()) else { return false }
		return !code.contains(/[│├└┌┐┘┤─━═║╔╗]|\S {3,}\S/)
	}

	var body: some View {
		let lines = code.count { $0 == "\n" } + 1
		let shown = isOpen || lines <= Self.few + 4 ? code : code.split(separator: "\n", omittingEmptySubsequences: false).prefix(Self.few).joined(separator: "\n")
		VStack(alignment: .leading, spacing: 0) {
			HStack {
				Text(language.isEmpty ? "text" : language).font(.mono(11.5, .semibold)).foregroundStyle(Color.faint)
				Spacer()
				Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "square.on.square") {
					UIPasteboard.general.string = code
					copied = true
				}
				.font(.text(12, .semibold)).foregroundStyle(copied ? Color.good : .faint).labelStyle(TightLabel()).buttonStyle(.plain)
			}
			.padding(.horizontal, 12)
			.frame(height: 32)
			.background(Color.raised.opacity(0.6))
			// Lines of a drawing have to touch.
			let text = Text(shown.painted(as: Language(language))).font(.code).lineSpacing(code.contains(/[│║]/) ? 0 : 2.5).padding(12)
			if breaks { text.frame(maxWidth: .infinity, alignment: .leading) } else { ScrollView(.horizontal) { text.fixedSize() }.scrollIndicators(.hidden).fadesAtSide() }
			if shown.count < code.count {
				Button("Show all \(lines) lines") { reveal { isOpen = true } }.font(.text(13, .semibold)).foregroundStyle(Color.accent).buttonStyle(.plain).padding([.horizontal, .bottom], 12)
			}
		}
		.surface(radius: 14)
	}
}

/// A message on its way: it waits for the PC, or was refused.
struct PendingView: View {
	let message: Pending
	let session: Session

	var body: some View {
		VStack(alignment: .trailing, spacing: 6) {
			PromptBubble(prompt: Turn.Prompt(text: message.text, images: message.images.count)).opacity(0.6)
			if let problem = message.problem {
				Text(problem).font(.meta).foregroundStyle(Color.bad)
				HStack(spacing: 18) {
					Button("Discard") { session.discard(message.id) }.foregroundStyle(Color.quiet)
					Button("Try again") { session.retry(message.id) }.bold().foregroundStyle(Color.accent)
				}
				.font(.meta)
			} else if let unwritten = message.unwritten {
				// Not sent while it cannot be noted as sent: after a restart it would go out a second time.
				Text("Not sent yet: it could not be saved (\(unwritten)). It goes once it can.").font(.meta).foregroundStyle(Color.bad)
			} else {
				Label(message.isTaken ? "On your PC, waits for the agent" : session.isCurrent ? "Sending" : "Waits for your PC", systemImage: "clock").font(.text(12.5)).foregroundStyle(Color.faint)
			}
		}
		.frame(maxWidth: .infinity, alignment: .trailing)
	}
}
