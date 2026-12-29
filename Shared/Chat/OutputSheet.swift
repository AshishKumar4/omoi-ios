import OmpKit
import SwiftUI

/// Everything a tool call put out, which the conversation only starts.
struct OutputSheet: View {
	let step: Step

	var body: some View {
		let isFile = step.kind == .read
		let text = [step.output, step.outputTail ?? ""].filter { !$0.isEmpty }.joined(separator: "\n…\n")
		SheetPage(title: isFile ? step.file : step.title, note: step.subject.isEmpty ? step.tool : step.subject) {
			if let body = step.body { Text(String(body.prefix(60_000)).painted(as: step.language)).font(.code).lineSpacing(2.5).frame(maxWidth: .infinity, alignment: .leading).padding(13).surface(step.kind.color, radius: 15) }
			// Only the start of a very long output: drawing all of it would take longer than reading it.
			let shown = String(text.prefix(60_000))
			Text(isFile ? shown.painted(as: Language(step.file.split(separator: ":").first.map(String.init) ?? "")) : shown.paintedOutput)
				.font(.mono(12)).lineSpacing(2.5).foregroundStyle(isFile ? Color.ink : .quiet).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
			ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up").font(.text(15, .semibold)) }.foregroundStyle(Color.accent)
		}
	}
}
