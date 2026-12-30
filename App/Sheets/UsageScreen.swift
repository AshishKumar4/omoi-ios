import OmpKit
import SwiftUI

/// What is left of the accounts, and what the work cost.
struct UsageScreen: View {
	let remote: Remote
	@State private var part = Part.limits
	@State private var usage = Fetched<Usage>()

	private enum Part { case limits, statistics }

	var body: some View {
		Page(title: "Usage", top: Stage.top + 6) {
			Choice(options: [(.limits, "Accounts"), (.statistics, "Statistics")], chosen: $part)
			switch part {
			case .limits:
				if remote.usage == nil { Waiting(fetched: usage) }
				AccountsView(remote: remote)
			case .statistics: StatsPart(remote: remote)
			}
		}
		.ignoresSafeArea(.container, edges: .top)
		.refreshable { await load() }
		.task(id: remote.isCurrent) { if remote.isCurrent { await load() } }
	}

	/// A computer with accounts to change tells them itself; one whose omp is older is asked for its usage.
	private func load() async {
		if remote.features.contains("accounts") {
			try? await remote.refreshAccounts()
		} else {
			await usage.load(.usage, from: remote)
			if let fresh = usage.value { remote.show(fresh) }
		}
	}
}
