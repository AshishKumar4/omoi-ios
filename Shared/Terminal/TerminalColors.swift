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

	/// What a run of `style` is drawn in, and what is under it: nil is the page. Text that its ground would hide takes the
	/// page's own or its ink, whichever shows: a theme has one green for text and for what is under it, so in a light one
	/// black on green would be dark on dark, and white on the page nothing at all.
	static func drawn(_ style: TerminalStyle, isText: Bool) -> (text: PlatformColor, ground: PlatformColor?) {
		let isReverse = style.traits.contains(.reverse)
		let (over, under) = isReverse ? (style.background, style.foreground) : (style.foreground, style.background)
		let text = over.map(color) ?? (isReverse ? background : foreground)
		let ground = under.map(color) ?? (isReverse ? foreground : nil)
		guard isText, over != nil || under != nil else { return (text, ground) }
		let level = brightness(ground ?? background)
		func contrast(_ color: PlatformColor) -> CGFloat {
			let other = brightness(color)
			return (max(level, other) + 0.05) / (min(level, other) + 0.05)
		}
		// Faint text on the page or on gray is meant to be faint: only what nobody could see changes there.
		guard contrast(text) < (under.map(isHue) ?? false ? 3 : 1.5) else { return (text, ground) }
		return (contrast(foreground) > contrast(background) ? foreground : background, ground)
	}

	/// One of the theme's colors other than its black, white and grays.
	private static func isHue(_ color: TerminalColor) -> Bool {
		guard case .index(let index) = color else { return false }
		return (1...6).contains(index) || (9...14).contains(index)
	}

	/// How bright a color looks, 0 to 1, as WCAG counts it.
	private static func brightness(_ color: PlatformColor) -> CGFloat {
		guard let parts = CGColorSpace(name: CGColorSpace.sRGB).flatMap({ color.cgColor.converted(to: $0, intent: .defaultIntent, options: nil) })?.components, parts.count >= 3 else { return 0 }
		let (red, green, blue) = (linear(parts[0]), linear(parts[1]), linear(parts[2]))
		return 0.2126 * red + 0.7152 * green + 0.0722 * blue
	}

	private static func linear(_ part: CGFloat) -> CGFloat { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
}
