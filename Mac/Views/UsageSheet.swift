import OmpKit
import SwiftUI

/// What is left of each account of a computer, as the iPhone's Usage shows it: every limit with when it resets, and the
/// accounts set aside or with a problem. Changing them stays on the iPhone and in omp for now.
struct UsageSheet: View {
	let computer: Computer
	@Environment(\.dismiss) private var dismiss

	private var providers: [(id: String, accounts: [Usage.Account])] {
		Dictionary(grouping: computer.remote.usage?.accounts ?? [], by: \.provider)
			.map { ($0.key, $0.value.sorted { ($0.held ? 1 : 0, $0.label) < ($1.held ? 1 : 0, $1.label) }) }
			.sorted { Usage.place(of: $0.id) < Usage.place(of: $1.id) }
	}

	var body: some View {
		VStack(spacing: 0) {
			HStack {
				Text("Usage on \(computer.name)").font(.system(size: 15, weight: .semibold))
				Spacer()
				Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
			}
			.padding(.horizontal, 20)
			.padding(.vertical, 14)
			Divider()
			ScrollView {
				VStack(alignment: .leading, spacing: 24) {
					if computer.remote.usage == nil {
						Text(computer.remote.isCurrent ? "Asking \(computer.name)…" : "\(computer.name) is not reached now.").foregroundStyle(Color.quiet)
					} else if providers.isEmpty {
						Text("No accounts yet. Sign in with /login in omp on \(computer.name).").foregroundStyle(Color.quiet)
					}
					ForEach(providers, id: \.id) { provider in
						VStack(alignment: .leading, spacing: 4) {
							Text(Usage.name(of: provider.id)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.faint)
							ForEach(provider.accounts) { AccountLimits(account: $0) }
						}
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(20)
			}
		}
		.task(id: computer.remote.isCurrent) { if computer.remote.isCurrent { await computer.remote.refreshUsage() } }
	}
}

/// An account: its name, what keeps sessions from it, and each of its limits.
private struct AccountLimits: View {
	let account: Usage.Account

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack(spacing: 8) {
				Text(account.label).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(account.held ? Color.quiet : .ink).lineLimit(1).truncationMode(.middle)
				if account.held { Text("set aside").font(.system(size: 11.5)).foregroundStyle(Color.faint) }
			}
			if let problem = account.problem { Text(problem).font(.system(size: 12.5)).foregroundStyle(Color.bad).lineLimit(2) }
			let provider = Usage.name(of: account.provider)
			ForEach(Array(account.limits.enumerated()), id: \.offset) { _, limit in
				LimitLine(limit: limit, label: limit.label.hasPrefix(provider) ? String(limit.label.dropFirst(provider.count + 1)) : limit.label).opacity(account.held ? 0.45 : 1)
			}
		}
		.padding(.vertical, 10)
		.overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 0.7) }
	}
}
