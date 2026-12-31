import OmpKit
import SwiftUI

/// The colors of a theme, in the order the shared core keeps them (`Tint` of its theme.rs).
enum Tint: Int, CaseIterable {
	case page, card, raised, line, ink, quiet, faint, accent, good, bad, warning
	case green, blue, cyan, yellow, magenta, green2, blue2, cyan2, yellow2, magenta2
	case heading, link, code, added, removed
	case keyword, string, number, type, function, variable, comment, punctuation, think, thought
}

/// One of OMP's own terminal themes, as the shared core keeps them.
struct Theme: Identifiable {
	let name: String
	/// `dark-tokyo-night` is Tokyo Night.
	let title: String
	let isDark: Bool
	let colors: [UInt32]
	var id: String { name }

	subscript(_ tint: Tint) -> Color { Color(platform: Platform.color(colors[tint.rawValue])) }

	static let all: [Theme] = themes().map { Theme(name: $0.name, title: $0.title, isDark: $0.isDark, colors: $0.colors) }
	static func named(_ name: String) -> Theme? { all.first { $0.name == name } }
}

/// How the app looks: the theme of the PC unless the owner picks another, how large, and how much of the work shows.
@MainActor @Observable final class Look {
	static let shared = Look()

	enum Mode: String, CaseIterable {
		case system, dark, light
		var scheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
	}

	/// How much of a session's work the conversation shows.
	enum Detail: String, CaseIterable {
		case everything, steps
	}

	/// Nil follows the PC.
	var dark: String? { didSet { keep("dark", dark) } }
	var light: String? { didSet { keep("light", light) } }
	var mode: Mode { didSet { keep("mode", mode.rawValue) } }
	var detail: Detail { didSet { keep("detail", detail.rawValue) } }
	/// 1 is the size the design starts from.
	var size: Double { didSet { keep("size", String(size)) } }
	/// What omp uses on the PC.
	var pc: SessionListChange.Theme { didSet { keep("pc.dark", pc.dark); keep("pc.light", pc.light) } }
	private var colors: [Color] = []

	private init() {
		let kept = { (name: String) in UserDefaults.standard.string(forKey: "look.\(name)") }
		dark = kept("dark")
		light = kept("light")
		mode = kept("mode").flatMap(Mode.init) ?? .system
		detail = kept("detail").flatMap(Detail.init) ?? .steps
		size = kept("size").flatMap(Double.init) ?? 1
		pc = SessionListChange.Theme(dark: kept("pc.dark"), light: kept("pc.light"))
		mixColors()
	}

	private func keep(_ name: String, _ value: String?) {
		UserDefaults.standard.set(value, forKey: "look.\(name)")
		mixColors()
	}

	var darkTheme: Theme { Theme.named(dark ?? pc.dark ?? "") ?? Theme.named("titanium") ?? Theme.all[0] }
	var lightTheme: Theme { Theme.named(light ?? pc.light ?? "") ?? Theme.named("light-github") ?? Theme.all[0] }

	private func mixColors() {
		let (dark, light) = (darkTheme.colors, lightTheme.colors)
		colors = Tint.allCases.map { Platform.color(night: Platform.color(dark[$0.rawValue]), day: Platform.color(light[$0.rawValue])) }
	}

	/// Another word with each change of the colors, for what is kept painted.
	var themes: String { [dark, light, pc.dark, pc.light].map { $0 ?? "" }.joined(separator: "/") }

	subscript(_ tint: Tint) -> Color { colors[tint.rawValue] }
}

@MainActor extension Color {
	static func of(_ tint: Tint) -> Color { Look.shared[tint] }
	static var page: Color { of(.page) }
	static var card: Color { of(.card) }
	static var raised: Color { of(.raised) }
	/// Between one thing and the next.
	static var hair: Color { of(.line) }
	static var ink: Color { of(.ink) }
	static var quiet: Color { of(.quiet) }
	static var faint: Color { of(.faint) }
	static var accent: Color { of(.accent) }
	static var good: Color { of(.good) }
	static var attention: Color { of(.warning) }
	static var bad: Color { of(.bad) }
	/// On ink.
	static var inverse: Color { of(.page) }

	/// The color a name always has, such as an agent's or a project's, as in every app.
	static func own(_ name: String) -> Color { of(Tint(rawValue: Int(ownTint(name: name)))!) }
}

extension String {
	/// The same in every launch, unlike `hashValue`, and in every app.
	var stableHash: UInt64 { OmoiCore.stableHash(text: self) }
}

@MainActor extension Font {
	static func text(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size * Look.shared.size, weight: weight) }
	static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size * Look.shared.size, weight: weight, design: .monospaced) }
	static func figure(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font { .system(size: size * Look.shared.size, weight: weight, design: .rounded) }
	static var reading: Font { text(16.5) }
	static var meta: Font { text(13.5, .medium) }
	static var code: Font { mono(12.5) }
}

@MainActor extension ShapeStyle where Self == LinearGradient {
	/// Only on what is alive.
	static var alive: LinearGradient { LinearGradient(colors: [.of(.cyan), .accent, .of(.magenta)], startPoint: .leading, endPoint: .trailing) }
}

@MainActor extension Step.Kind {
	var color: Color {
		switch self {
		case .run: .of(.green)
		case .code: .of(.warning)
		case .read: .of(.blue2)
		case .search: .of(.cyan)
		case .edit: .of(.yellow)
		case .web: .of(.blue)
		case .agent, .message: .of(.magenta)
		case .todo: .accent
		case .ask: .attention
		case .memory: .of(.magenta2)
		case .wait, .other: .quiet
		}
	}
}

extension Step.Kind {
	var icon: String {
		switch self {
		case .run: "terminal.fill"
		case .code: "curlybraces"
		case .read: "doc.text.fill"
		case .search: "magnifyingglass"
		case .edit: "pencil.line"
		case .web: "globe"
		case .agent: "point.3.filled.connected.trianglepath.dotted"
		case .message: "bubble.left.fill"
		case .todo: "checklist"
		case .wait: "hourglass"
		case .ask: "questionmark.bubble.fill"
		case .memory: "brain.fill"
		case .other: "hammer.fill"
		}
	}
}
