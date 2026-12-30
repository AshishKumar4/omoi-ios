import OmpKit
import SwiftUI

extension Usage {
	/// Where a provider comes in a list: the ones used most first, then by name.
	static func place(of provider: String) -> String { ["anthropic": "0", "antigravity-cli": "1", "openai-codex": "2"][provider] ?? "3\(name(of: provider))" }

	/// The name the owner knows a provider by.
	static func name(of provider: String) -> String {
		switch provider {
		case "anthropic": "Claude"
		case "openai-codex": "Codex"
		case "antigravity-cli": "agy"
		case "google-antigravity": "Antigravity"
		case "xai-oauth": "Grok"
		case "github-copilot": "Copilot"
		default: provider.replacing("-", with: " ").capitalized
		}
	}
}

/// One limit on one line.
struct LimitLine: View {
	let limit: Usage.Limit
	let label: String

	var body: some View {
		HStack(spacing: 10) {
			Text(label).font(.text(13)).foregroundStyle(Color.quiet).lineLimit(1).minimumScaleFactor(0.72).frame(width: 118, alignment: .leading)
			Bar(left: limit.left ?? 0).frame(height: 5)
			Text(limit.left.map { "\(Int($0))%" } ?? "–").font(.mono(12.5, .semibold)).foregroundStyle(limit.left.map { Bar.color($0) } ?? .faint).frame(width: 40, alignment: .trailing)
			Text(resets).font(.mono(12)).foregroundStyle(Color.faint).frame(width: 52, alignment: .trailing)
		}
		.lineLimit(1)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel("\(label), \(Int(limit.left ?? 0)) percent left")
	}

	private var resets: String {
		guard let at = limit.resetsAt, at / 1000 > Date.now.timeIntervalSince1970 else { return "" }
		return Elapsed.text(Int(at / 1000 - Date.now.timeIntervalSince1970))
	}
}
