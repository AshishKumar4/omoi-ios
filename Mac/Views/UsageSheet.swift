import OmpKit
import SwiftUI

/// The accounts of a computer, as the iPhone's Usage shows them: what is left of each, the one sessions take first, a
/// click on another to use it, and adding one in place.
struct UsageSheet: View {
	let computer: Computer
	/// For the pictures: an account of this provider being added, at this sign-in.
	var adding: String?
	var signIn: String?
	@Environment(\.dismiss) private var dismiss
	@Environment(\.sheetClose) private var sheetClose

	var body: some View {
		VStack(spacing: 0) {
			HStack {
				Text("Accounts on \(computer.name)").font(.system(size: 15, weight: .semibold))
				Spacer()
				Button("Done") { dismiss(sheetClose) }.keyboardShortcut(.cancelAction).help("Done (Esc)")
			}
			.padding(.horizontal, 20)
			.padding(.vertical, 14)
			Divider()
			ScrollView {
				VStack(alignment: .leading, spacing: 16) {
					if computer.remote.usage == nil {
						Text(computer.remote.isCurrent ? "Asking \(computer.name)…" : "\(computer.name) is not reached now.").foregroundStyle(Color.quiet)
					}
					AccountsView(remote: computer.remote, adding: adding, signIn: signIn)
				}
				.padding(20)
			}
		}
		.background(Color.page)
		// A computer whose omp predates adding and switching accounts is asked for its usage.
		.task(id: computer.remote.isCurrent) {
			if computer.remote.isCurrent, !computer.remote.features.contains("accounts") { await computer.remote.refreshUsage() }
		}
	}
}
