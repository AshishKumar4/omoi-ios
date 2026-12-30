import OmpKit
import SwiftUI

/// What is left of each account of a computer, as the iPhone's Usage shows it: every limit with when it resets, the
/// accounts set aside, blocked or with a problem, and what can be done with each: use only it, hold it, release it.
struct UsageSheet: View {
	let computer: Computer
	@Environment(\.dismiss) private var dismiss
	@Environment(\.sheetClose) private var sheetClose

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
				Button("Done") { dismiss(sheetClose) }.keyboardShortcut(.cancelAction).help("Done (Esc)")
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
							ForEach(provider.accounts) { account in
								AccountLimits(account: account, hasOthers: provider.accounts.count > 1) { request in await change(request) }
							}
						}
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(20)
			}
		}
		.task(id: computer.remote.isCurrent) { if computer.remote.isCurrent { await computer.remote.refreshUsage() } }
		.alert("Not changed", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }), actions: { Button("OK") {} }, message: { Text(problem ?? "") })
	}

	@State private var problem: String?

	private func change(_ request: HubRequest) async {
		do {
			_ = try await computer.remote.ask(request)
			await computer.remote.refreshUsage()
		} catch { problem = error.localizedDescription }
	}
}

/// An account: its name, how it stands, each of its limits, and a menu to change it.
private struct AccountLimits: View {
	let account: Usage.Account
	let hasOthers: Bool
	let change: (HubRequest) async -> Void
	@State private var isBusy = false

	private var blocks: [Usage.Block] { (account.blocks ?? []).filter { $0.until > Date.now.timeIntervalSince1970 * 1000 } }

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack(spacing: 8) {
				Text(account.label).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(account.held ? Color.quiet : .ink).lineLimit(1).truncationMode(.middle)
				if isBusy { ProgressView().controlSize(.mini) }
				if let hold = account.hold { state(hold.until.map { "held until \(Self.time($0))" } ?? "held", .attention) }
				if let block = blocks.max(by: { $0.until < $1.until }) { state("blocked until \(Self.time(block.until))", .bad) }
				ForEach(account.familyHolds ?? [], id: \.self) { state("\($0.family) held", .attention) }
				Spacer(minLength: 0)
				if account.credentialId != nil { menu }
			}
			if let problem = account.problem { Text(problem).font(.system(size: 12.5)).foregroundStyle(Color.bad).lineLimit(2) }
			let provider = Usage.name(of: account.provider)
			ForEach(Array(account.limits.enumerated()), id: \.offset) { _, limit in
				LimitLine(limit: limit, label: limit.label.hasPrefix(provider) ? String(limit.label.dropFirst(provider.count + 1)) : limit.label).opacity(account.held ? 0.45 : 1)
			}
		}
		.padding(.vertical, 10)
		.overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 0.7) }
		.contextMenu { actions }
	}

	private var menu: some View {
		Menu { actions } label: { Image(systemName: "ellipsis.circle") }
			.menuStyle(.borderlessButton)
			.menuIndicator(.hidden)
			.fixedSize()
			.disabled(isBusy)
			.help("Change \(account.label)")
	}

	@ViewBuilder private var actions: some View {
		if hasOthers { Button("Use Only This Account") { run { .use($0, $1) } } }
		if account.held { Button("Release the Hold") { run { .release($0, $1) } } } else { Button("Hold") { run { .hold($0, $1) } } }
		Menu("Hold Until") {
			Button("In 1 Hour") { run { .hold($0, $1, until: .now.addingTimeInterval(3600)) } }
			Button("In 5 Hours") { run { .hold($0, $1, until: .now.addingTimeInterval(5 * 3600)) } }
			Button("Tomorrow, 9 in the Morning") { run { .hold($0, $1, until: Calendar.current.nextDate(after: .now, matching: DateComponents(hour: 9), matchingPolicy: .nextTime)) } }
			if let next = account.limits.compactMap(\.resetsAt).max(), next > Date.now.timeIntervalSince1970 * 1000 {
				Button("Its Last Limit Is New, \(Self.time(next))") { run { .hold($0, $1, until: Date(timeIntervalSince1970: next / 1000)) } }
			}
		}
		ForEach(account.familyHolds ?? [], id: \.self) { hold in
			Button("Allow \(hold.family.capitalized) Again") { run { .release($0, $1, family: hold.family) } }
		}
		if !blocks.isEmpty { Button("Clear Its Blocks") { run { .unblock($0, $1) } } }
	}

	private func state(_ text: String, _ color: Color) -> some View {
		Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(color)
	}

	private func run(_ request: (String, Int) -> HubRequest) {
		guard let id = account.credentialId else { return }
		let request = request(account.provider, id)
		isBusy = true
		Task {
			await change(request)
			isBusy = false
		}
	}

	private static func time(_ ms: Double) -> String {
		let date = Date(timeIntervalSince1970: ms / 1000)
		return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
	}
}
