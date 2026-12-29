import SwiftUI
import UIKit

extension View {
	/// A screen that draws its own head. Hiding the system's one turns the swipe back off, so this turns it on again.
	func ownHead() -> some View { toolbarVisibility(.hidden, for: .navigationBar).background { SwipeBack().accessibilityHidden(true) } }
}

/// Lets a swipe go back, from the edge or from anywhere, as on any other screen of an iPhone.
private struct SwipeBack: UIViewControllerRepresentable {
	func makeUIViewController(context _: Context) -> Finder { Finder() }
	func updateUIViewController(_: Finder, context _: Context) {}

	final class Finder: UIViewController, UIGestureRecognizerDelegate {
		override func viewDidAppear(_ animated: Bool) {
			super.viewDidAppear(animated)
			for swipe in [navigationController?.interactivePopGestureRecognizer, navigationController?.interactiveContentPopGestureRecognizer] {
				swipe?.delegate = self
				swipe?.isEnabled = true
			}
		}

		func gestureRecognizerShouldBegin(_ swipe: UIGestureRecognizer) -> Bool {
			guard let navigation = navigationController, navigation.viewControllers.count > 1, navigation.transitionCoordinator == nil else { return false }
			// A table or code that is scrolled to the side scrolls back first.
			var view = navigation.view.hitTest(swipe.location(in: navigation.view), with: nil)
			while let current = view {
				if let scroll = current as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1, scroll.contentOffset.x > 1 { return false }
				view = current.superview
			}
			return true
		}
	}
}
