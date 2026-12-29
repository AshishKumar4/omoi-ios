import SwiftUI

/// The shape of the screen: what sits beside the Dynamic Island, and where content starts.
enum Stage {
	/// The island of an iPhone 18 Pro Max, and how far it reaches out on each side when it has something to show.
	static let island = CGSize(width: 94.7, height: 36.7)
	static let wing: CGFloat = 40
	/// Middle of the island, from the top of the screen.
	static let earCenter: CGFloat = 33
	/// Where the live line hangs, just under the island.
	static let line: CGFloat = 54
	static let top: CGFloat = 62
	static let side: CGFloat = 18
}

/// The band beside the island, where the status bar would be.
struct Ears<Left: View, Right: View>: View {
	/// The island is out on both sides.
	var isWide = false
	@ViewBuilder let left: Left
	@ViewBuilder let right: Right

	var body: some View {
		HStack(spacing: 0) {
			left.frame(maxWidth: .infinity, alignment: .leading)
			Color.clear.frame(width: Stage.island.width + (isWide ? Stage.wing * 2 + 10 : 16))
			right.frame(maxWidth: .infinity, alignment: .trailing)
		}
		// The corners of the screen are 7 points in at this height.
		.padding(.horizontal, 15)
		.frame(height: 44)
		.padding(.top, Stage.earCenter - 22)
		.frame(maxWidth: .infinity, alignment: .top)
	}
}

extension View {
	/// What is beside the island is small to look at and not to touch.
	func earTouch(_ side: Alignment) -> some View { frame(minWidth: 64, minHeight: 44, alignment: side).contentShape(.rect) }
}

struct EarButton: View {
	let title: String
	let icon: String
	let action: () -> Void

	var body: some View {
		Button(title, systemImage: icon, action: action)
			.labelStyle(.iconOnly)
			.font(.system(size: 18, weight: .semibold))
			.frame(width: 44, height: 44)
			.contentShape(.rect)
			.foregroundStyle(Color.ink)
	}
}

/// Content fades out behind the bar at the bottom.
struct BottomFade: View {
	var body: some View {
		LinearGradient(stops: [.init(color: .page.opacity(0), location: 0), .init(color: .page.opacity(0.9), location: 0.55), .init(color: .page, location: 1)], startPoint: .top, endPoint: .bottom)
			.padding(.top, -26)
			.ignoresSafeArea(edges: .bottom)
			.allowsHitTesting(false)
	}
}

extension View {
	/// What scrolls fades out before it reaches the band beside the island.
	func fadesUnderEars(reach: CGFloat = 20) -> some View {
		mask {
			VStack(spacing: 0) {
				LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: (Stage.top - 8) / (Stage.top + reach)), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom).frame(height: Stage.top + reach)
				Color.black
			}
			.ignoresSafeArea()
		}
	}
}
