import OmpKit
import SwiftUI

/// The colors of a theme, in the order scripts/themes.ts writes them.
enum Tint: Int, CaseIterable {
	case page, card, raised, line, ink, quiet, faint, accent, good, bad, warning
	case green, blue, cyan, yellow, magenta, green2, blue2, cyan2, yellow2, magenta2
	case heading, link, code, added, removed
	case keyword, string, number, type, function, variable, comment, punctuation, think, thought
}

/// One of OMP's own terminal themes.
struct Theme: Decodable, Identifiable {
	let name: String
	let isDark: Bool
	let colors: [UInt32]
	var id: String { name }

	init(from decoder: any Decoder) throws {
		var list = try decoder.unkeyedContainer()
		name = try list.decode(String.self)
		isDark = try list.decode(Int.self) == 1
		var hex = try list.decode(String.self)[...]
		var colors: [UInt32] = []
		while !hex.isEmpty {
			colors.append(UInt32(hex.prefix(6), radix: 16) ?? 0)
			hex = hex.dropFirst(6)
		}
		self.colors = colors
	}

	subscript(_ tint: Tint) -> Color { Color(uiColor: Self.color(colors[tint.rawValue])) }

	/// `dark-tokyo-night` is Tokyo Night.
	var title: String {
		let words = name.split(separator: "-").filter { ($0 != "dark" && $0 != "light") || name.count < 6 }
		return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
	}

	fileprivate static func color(_ rgb: UInt32) -> UIColor {
		UIColor(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
	}

	static let all: [Theme] = {
		guard let file = Bundle.main.url(forResource: "Themes", withExtension: "json"), let data = try? Data(contentsOf: file) else { return [] }
		return (try? JSONDecoder().decode([Theme].self, from: data)) ?? []
	}()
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
		case everything, steps, answers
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
		colors = Tint.allCases.map { tint in
			let (night, day) = (Theme.color(dark[tint.rawValue]), Theme.color(light[tint.rawValue]))
			// SwiftUI resolves colors off the main thread too.
			return Color(uiColor: UIColor { @Sendable traits in traits.userInterfaceStyle == .dark ? night : day })
		}
	}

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

	/// The color a name always has, such as an agent's or a project's.
	static func own(_ name: String) -> Color {
		let hues: [Tint] = [.blue2, .yellow2, .magenta, .cyan, .green2, .warning, .magenta2, .blue]
		return of(hues[Int(name.stableHash % UInt64(hues.count))])
	}
}

extension String {
	/// The same in every launch, unlike `hashValue`.
	var stableHash: UInt64 {
		var hash = utf8.reduce(14_695_981_039_346_656_037 as UInt64) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
		// The last letters alone decide the low bits otherwise.
		hash ^= hash >> 33
		return (hash &* 0xff51_afd7_ed55_8ccd) >> 7
	}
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
