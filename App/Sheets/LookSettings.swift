import SwiftUI

/// One of a few, side by side.
struct Choice<Value: Hashable>: View {
	let options: [(value: Value, name: String)]
	@Binding var chosen: Value
	@Namespace private var place

	var body: some View {
		HStack(spacing: 3) {
			ForEach(options, id: \.value) { option in
				let isChosen = option.value == chosen
				Button { withAnimation(.snappy(duration: 0.24)) { chosen = option.value } } label: {
					Text(option.name).font(.text(14, .semibold)).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(isChosen ? Color.inverse : .quiet).frame(maxWidth: .infinity).frame(height: 36)
						.background { if isChosen { Capsule().fill(Color.accent).matchedGeometryEffect(id: "chosen", in: place) } }
						.contentShape(.capsule)
				}
				.buttonStyle(.plain)
				.accessibilityAddTraits(isChosen ? .isSelected : [])
			}
		}
		.padding(3)
		.background(Color.card, in: .capsule)
		.overlay { Capsule().strokeBorder(Color.hair, lineWidth: 0.8) }
		.sensoryFeedback(.selection, trigger: chosen)
	}
}

/// How the app looks: OMP's themes, dark or light, and how large the words are.
struct LookPage: View {
	@Environment(\.colorScheme) private var scheme

	var body: some View {
		@Bindable var look = Look.shared
		ScrollView {
			VStack(alignment: .leading, spacing: 28) {
				Choice(options: [(.system, "Automatic"), (.dark, "Dark"), (.light, "Light")], chosen: $look.mode)
				VStack(alignment: .leading, spacing: 12) {
					HStack {
						Heading("Theme")
						Spacer()
						NavigationLink("All \(Theme.all.count)") { ThemeGallery() }.font(.text(14, .semibold)).foregroundStyle(Color.accent)
					}
					LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
						ForEach(Self.favorites(isDark: scheme == .dark)) { ThemeCard(theme: $0) }
					}
				}
				VStack(alignment: .leading, spacing: 12) {
					Heading("Text size")
					MarkdownView(text: "The pool starts **once**, in `pool.ts`. Every file shares it.").padding(14).surface()
					HStack(spacing: 14) {
						Text("A").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.quiet)
						Slider(value: $look.size, in: 0.85...1.25, step: 0.05).tint(.accent).sensoryFeedback(.selection, trigger: look.size)
						Text("A").font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.quiet)
					}
				}
			}
			.padding(20)
		}
		.background(Color.page)
		.navigationTitle("Look")
		.navigationBarTitleDisplayMode(.inline)
	}

	/// The PC's own theme, the one in use, and a few that differ.
	private static func favorites(isDark: Bool) -> [Theme] {
		let look = Look.shared
		let names = isDark
			? [look.pc.dark ?? "titanium", look.darkTheme.name, "dark-tokyo-night", "dark-synthwave", "dark-catppuccin", "dark-github", "dark-gruvbox", "obsidian"]
			: [look.pc.light ?? "light", look.lightTheme.name, "light-github", "light-catppuccin", "light-solarized", "light-dawn", "porcelain"]
		var seen: Set<String> = []
		return names.filter { seen.insert($0).inserted }.compactMap(Theme.named)
	}
}

/// A theme as a small conversation in its own colors.
private struct ThemeCard: View {
	let theme: Theme

	var body: some View {
		let look = Look.shared
		let isChosen = (theme.isDark ? look.darkTheme : look.lightTheme).name == theme.name
		Button {
			withAnimation(.smooth(duration: 0.3)) {
				// The PC's theme is followed, also when it changes there.
				if theme.isDark { look.dark = theme.name == look.pc.dark ? nil : theme.name } else { look.light = theme.name == look.pc.light ? nil : theme.name }
			}
		} label: {
			VStack(alignment: .leading, spacing: 8) {
				VStack(alignment: .leading, spacing: 6) {
					Capsule().fill(theme[.accent].opacity(0.45)).frame(width: 52, height: 11).frame(maxWidth: .infinity, alignment: .trailing)
					HStack(spacing: 2) { ForEach([Tint.magenta2, .green, .blue2, .yellow, .cyan, .magenta], id: \.self) { Capsule().fill(theme[$0]).frame(height: 4) } }
					VStack(alignment: .leading, spacing: 4) {
						line([(.green, 14), (.yellow, 10), (.string, 30)])
						line([(.keyword, 18), (.function, 22), (.number, 9)])
						line([(.comment, 44)])
					}
					.padding(7)
					.frame(maxWidth: .infinity, alignment: .leading)
					.background(theme[.card], in: .rect(cornerRadius: 7))
					line([(.ink, 60)])
					line([(.quiet, 42), (.code, 16)])
				}
				.padding(10)
				.background(theme[.page], in: .rect(cornerRadius: 16, style: .continuous))
				.overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(isChosen ? Color.accent : .hair, lineWidth: isChosen ? 2.5 : 0.8) }
				HStack(spacing: 5) {
					Text(theme.title).font(.text(13, isChosen ? .bold : .medium)).foregroundStyle(isChosen ? Color.accent : .quiet).lineLimit(1)
					if theme.name == (theme.isDark ? look.pc.dark : look.pc.light) { Image(systemName: "desktopcomputer").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.faint).accessibilityLabel("The theme of your PC") }
				}
				.padding(.leading, 4)
			}
		}
		.buttonStyle(PressDown())
		.sensoryFeedback(.impact(weight: .light), trigger: isChosen) { _, now in now }
		.accessibilityAddTraits(isChosen ? .isSelected : [])
	}

	private func line(_ parts: [(Tint, CGFloat)]) -> some View {
		HStack(spacing: 3) { ForEach(Array(parts.enumerated()), id: \.offset) { _, part in Capsule().fill(theme[part.0]).frame(width: part.1, height: 4) } }
	}
}

struct ThemeGallery: View {
	@Environment(\.colorScheme) private var scheme

	var body: some View {
		let isDark = scheme == .dark
		ScrollView {
			LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 18) {
				ForEach(Theme.all.filter { $0.isDark == isDark }.sorted { $0.title < $1.title }) { ThemeCard(theme: $0) }
			}
			.padding(18)
		}
		.background(Color.page)
		.navigationTitle(isDark ? "Dark themes" : "Light themes")
		.navigationBarTitleDisplayMode(.inline)
	}
}
