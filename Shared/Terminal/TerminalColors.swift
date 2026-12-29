import OmpKit
import SwiftUI

/// The 256 colors of a terminal, the first 16 taken from the theme, so that a program looks as the rest of the app.
@MainActor enum TerminalColors {
	static var foreground: PlatformColor { PlatformColor(Color.ink) }
	static var background: PlatformColor { PlatformColor(Color.page) }

	/// Black and white swap their part in a light theme: black text stays readable on the page.
	private static let sixteen: [(night: Tint, day: Tint)] = [
		(.card, .ink), (.bad, .bad), (.green, .green), (.yellow, .yellow), (.blue, .blue), (.magenta, .magenta), (.cyan, .cyan), (.quiet, .raised),
		(.faint, .faint), (.removed, .removed), (.green2, .green2), (.yellow2, .yellow2), (.blue2, .blue2), (.magenta2, .magenta2), (.cyan2, .cyan2), (.ink, .card),
	]

	static func color(_ color: TerminalColor) -> PlatformColor {
		switch color {
		case .rgb(let rgb): return Platform.color(rgb)
		case .index(let index) where index < 16:
			let (night, day) = sixteen[max(index, 0)]
			return PlatformColor(Platform.color(night: PlatformColor(Color.of(night)), day: PlatformColor(Color.of(day))))
		case .index(let index) where index < 232:
			// xterm's cube: 0, 95, 135, 175, 215, 255.
			let steps: [UInt32] = [0, 95, 135, 175, 215, 255]
			let cube = index - 16
			return Platform.color(steps[cube / 36] << 16 | steps[cube / 6 % 6] << 8 | steps[cube % 6])
		case .index(let index):
			let gray = UInt32(8 + 10 * (min(index, 255) - 232))
			return Platform.color(gray << 16 | gray << 8 | gray)
		}
	}
}
