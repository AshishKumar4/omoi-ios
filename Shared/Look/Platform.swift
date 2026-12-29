import SwiftUI

#if os(iOS)
	import UIKit

	typealias PlatformFont = UIFont
	typealias PlatformColor = UIColor
#else
	import AppKit

	typealias PlatformFont = NSFont
	typealias PlatformColor = NSColor
#endif

/// What the iPhone and the Mac do each in their own way, for the views both show.
enum Platform {
	static func copy(_ text: String) {
		#if os(iOS)
			UIPasteboard.general.string = text
		#else
			NSPasteboard.general.clearContents()
			NSPasteboard.general.setString(text, forType: .string)
		#endif
	}

	static func color(_ rgb: UInt32) -> PlatformColor {
		let (red, green, blue) = (CGFloat(rgb >> 16 & 0xFF) / 255, CGFloat(rgb >> 8 & 0xFF) / 255, CGFloat(rgb & 0xFF) / 255)
		#if os(iOS)
			return UIColor(red: red, green: green, blue: blue, alpha: 1)
		#else
			return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
		#endif
	}

	/// One color in dark mode, another in light mode. SwiftUI resolves colors off the main thread too.
	static func color(night: PlatformColor, day: PlatformColor) -> Color {
		#if os(iOS)
			Color(uiColor: UIColor { @Sendable traits in traits.userInterfaceStyle == .dark ? night : day })
		#else
			Color(nsColor: NSColor(name: nil) { @Sendable appearance in appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day })
		#endif
	}
}

extension Color {
	init(platform color: PlatformColor) {
		#if os(iOS)
			self.init(uiColor: color)
		#else
			self.init(nsColor: color)
		#endif
	}
}

extension PlatformFont {
	var bold: PlatformFont { with(.bold) }
	var italic: PlatformFont { with(.italic) }

	private enum Trait { case bold, italic }

	private func with(_ trait: Trait) -> PlatformFont {
		#if os(iOS)
			let symbolic: UIFontDescriptor.SymbolicTraits = trait == .bold ? .traitBold : .traitItalic
			return fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(symbolic)).map { UIFont(descriptor: $0, size: 0) } ?? self
		#else
			let symbolic: NSFontDescriptor.SymbolicTraits = trait == .bold ? .bold : .italic
			return NSFont(descriptor: fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(symbolic)), size: 0) ?? self
		#endif
	}
}

extension View {
	/// A field for names, paths and codes, which nothing corrects.
	func plainInput() -> some View {
		#if os(iOS)
			textInputAutocapitalization(.never).autocorrectionDisabled()
		#else
			autocorrectionDisabled()
		#endif
	}
}
