import OmpKit
import SwiftUI

/// What is left of the accounts, and what the work cost.
struct UsageScreen: View {
	let remote: Remote
	@State private var part = Part.limits
	@State private var usage = Fetched<Usage>()
	@State private var problem: String?
	@State private var signIn: SignInSheet.Purpose?

	private enum Part { case limits, statistics }

	private var providers: [(id: String, accounts: [Usage.Account])] {
		Dictionary(grouping: usage.value?.accounts ?? remote.usage?.accounts ?? [], by: \.provider)
			.map { ($0.key, $0.value.sorted { ($0.held ? 1 : 0, $0.label) < ($1.held ? 1 : 0, $1.label) }) }
			.sorted { Self.place($0.id) < Self.place($1.id) }
	}

	var body: some View {
		Page(title: "Usage", top: Stage.top + 6) {
			Choice(options: [(.limits, "What is left"), (.statistics, "Statistics")], chosen: $part)
			switch part {
			case .limits: limits
			case .statistics: StatsPart(remote: remote)
			}
		}
		.ignoresSafeArea(.container, edges: .top)
		.refreshable { await load() }
		.task(id: remote.isCurrent) { if remote.isCurrent { await load() } }
		.sheet(item: $signIn) { SignInSheet(remote: remote, purpose: $0) { Task { await load() } } }
	}

	@ViewBuilder private var limits: some View {
		if let problem { Text(problem).font(.meta).foregroundStyle(Color.bad) }
		if remote.usage == nil { Waiting(fetched: usage) }
		ForEach(providers, id: \.id) { provider in
			let keys = provider.accounts.filter { $0.isKey == true }
			let accounts = provider.accounts.filter { $0.isKey != true }
			let isAgy = provider.id == "antigravity-cli"
			VStack(alignment: .leading, spacing: 0) {
				Heading(Self.name(provider.id)).padding(.bottom, 4)
				ForEach(accounts) { AccountRow(account: $0, hasOthers: provider.accounts.count > 1, change: change) { signIn = .again } }
				if isAgy {
					Button("Add a Google account", systemImage: "plus") { signIn = .add }.font(.text(14.5, .semibold)).foregroundStyle(Color.accent).labelStyle(TightLabel()).buttonStyle(.plain).frame(minHeight: 44)
				}
				if !keys.isEmpty {
					DisclosureGroup { ForEach(keys) { AccountRow(account: $0, hasOthers: provider.accounts.count > 1, change: change) {} } } label: { Text("\(keys.count) API key\(keys.count == 1 ? "" : "s")").font(.text(14, .medium)).foregroundStyle(Color.quiet) }
						.tint(.faint).padding(.top, 8)
				}
			}
		}
		if usage.value?.accounts.isEmpty == true {
			Text("No accounts yet. Sign in with /login in omp on your PC.").font(.reading).foregroundStyle(Color.quiet)
		}
	}

	private func load() async {
		await usage.load(.usage, from: remote)
		if let fresh = usage.value { remote.show(fresh) }
	}

	private func change(_ request: HubRequest) async {
		do {
			_ = try await remote.ask(request)
			problem = nil
			await load()
		} catch { problem = error.localizedDescription }
	}

	/// The ones most work runs on come first.
	static func place(_ provider: String) -> String { ["anthropic": "0", "antigravity-cli": "1", "openai-codex": "2"][provider] ?? "3\(name(provider))" }

	static func name(_ provider: String) -> String {
		switch provider {
		case "anthropic": "Claude"
		case "openai-codex": "Codex"
		case "antigravity-cli": "agy"
		case "google-antigravity": "Antigravity"
		case "xai-oauth": "Grok"
		case "github-copilot": "Copilot"
		default: provider.replacing("-", with: " ").capitalized
		}
	}
}

/// An account in as few lines as it needs: what is left of each limit, and what keeps sessions from using it.
private struct AccountRow: View {
	let account: Usage.Account
	/// Its provider has more than this one.
	let hasOthers: Bool
	let change: (HubRequest) async -> Void
	let signIn: () -> Void
	@State private var isBusy = false
	@State private var asksUntil = false
	@State private var asksSignOut = false
	@State private var until = Date.now.addingTimeInterval(5 * 3600)

	private var isAgy: Bool { account.provider == "antigravity-cli" }
	private var blocks: [Usage.Block] { (account.blocks ?? []).filter { $0.until > Date.now.timeIntervalSince1970 * 1000 } }

	var body: some View {
		VStack(alignment: .leading, spacing: 7) {
			HStack(spacing: 8) {
				Text(account.label).font(.text(15, .semibold)).foregroundStyle(account.held ? Color.quiet : .ink).lineLimit(1).truncationMode(.middle)
				Spacer(minLength: 0)
				if account.credentialId != nil { menu }
			}
			if let problem = account.problem {
				HStack {
					Text(problem).font(.text(13)).foregroundStyle(Color.bad).lineLimit(2)
					Spacer(minLength: 8)
					if isAgy { Button("Sign in", action: signIn).font(.text(14, .semibold)).foregroundStyle(Color.accent).buttonStyle(.plain) }
				}
			}
			let provider = UsageScreen.name(account.provider)
			ForEach(Array(account.limits.enumerated()), id: \.offset) { _, limit in LimitLine(limit: limit, label: limit.label.hasPrefix(provider) ? String(limit.label.dropFirst(provider.count + 1)) : limit.label).opacity(account.held ? 0.45 : 1) }
		}
		.padding(.vertical, 11)
		.overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 0.7) }
		.sheet(isPresented: $asksUntil) { untilSheet }
		.confirmationDialog("Sign out of \(account.label)?", isPresented: $asksSignOut, titleVisibility: .visible) {
			Button("Sign out", role: .destructive) { run { .signOut($0, $1) } }
		} message: { Text("Sessions that run on this account stop with an error at their next step.") }
		.accessibilityElement(children: .contain)
	}

	/// Says how the account stands, and changes it.
	private var menu: some View {
		Menu {
			if hasOthers { Button("Use only this account", systemImage: "arrow.left.arrow.right") { run { .use($0, $1) } } }
			if account.held { Button("Release the hold", systemImage: "play.fill") { run { .release($0, $1) } } } else {
				Button("Soft hold", systemImage: "pause.fill") { run { .hold($0, $1) } }
			}
			Menu("Hold until…", systemImage: "clock") {
				Button("In 1 hour") { run { .hold($0, $1, until: .now.addingTimeInterval(3600)) } }
				Button("In 5 hours") { run { .hold($0, $1, until: .now.addingTimeInterval(5 * 3600)) } }
				Button("Tomorrow, 9 in the morning") { run { .hold($0, $1, until: Calendar.current.nextDate(after: .now, matching: DateComponents(hour: 9), matchingPolicy: .nextTime)) } }
				if let next = account.limits.compactMap(\.resetsAt).max(), next > Date.now.timeIntervalSince1970 * 1000 {
					Button("Its last limit is new, \(Self.time(next))") { run { .hold($0, $1, until: Date(timeIntervalSince1970: next / 1000)) } }
				}
				Button("Another time…") { asksUntil = true }
			}
			ForEach(account.familyHolds ?? [], id: \.self) { hold in
				Button("Allow \(hold.family.capitalized) again", systemImage: "play.fill") { run { .release($0, $1, family: hold.family) } }
			}
			if !blocks.isEmpty { Button("Clear its blocks", systemImage: "lock.open.fill") { run { .unblock($0, $1) } } }
			if isAgy, account.problem == nil { Button("Sign out…", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { asksSignOut = true } }
		} label: {
			HStack(spacing: 5) {
				if isBusy { ProgressView().controlSize(.mini) }
				if let hold = account.hold { state("pause.fill", hold.until.map { "Held until \(Self.time($0))" } ?? "Held", .attention) } else if let block = blocks.max(by: { $0.until < $1.until }) {
					state("lock.fill", "\(blocks.count > 1 ? "\(blocks.count) blocks" : block.scope.isEmpty ? "Blocked" : "\(Self.scope(block.scope)) blocked") until \(Self.time(block.until))", .bad)
				} else if account.problem == nil { state("checkmark", "Ready", .good) }
				ForEach(account.familyHolds ?? [], id: \.self) { state("pause.fill", $0.family.capitalized, .attention) }
				Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.faint).frame(width: 30, height: 30)
			}
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.disabled(isBusy)
		.accessibilityLabel("Change \(account.label)")
	}

	private func state(_ icon: String, _ text: String, _ color: Color) -> some View {
		HStack(spacing: 4) {
			Image(systemName: icon).font(.system(size: 9, weight: .bold))
			Text(text).font(.text(12.5, .semibold)).lineLimit(1)
		}
		.foregroundStyle(color)
	}

	private var untilSheet: some View {
		VStack(alignment: .leading, spacing: 18) {
			Text("Hold until").font(.text(22, .bold))
			DatePicker("Until", selection: $until, in: Date.now...).datePickerStyle(.compact).labelsHidden()
			Button("Hold") {
				asksUntil = false
				run { .hold($0, $1, until: until) }
			}
			.buttonStyle(ProminentButton())
		}
		.padding(24)
		.presentationDetents([.height(230)])
		.sheetLook()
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

	/// `tier:fable` is about Fable.
	private static func scope(_ scope: String) -> String { (scope.split(separator: ":").last.map(String.init) ?? scope).capitalized }
	private static func time(_ ms: Double) -> String {
		let date = Date(timeIntervalSince1970: ms / 1000)
		return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
	}
}

/// One limit on one line.
private struct LimitLine: View {
	let limit: Usage.Limit
	let label: String

	var body: some View {
		HStack(spacing: 10) {
			Text(label).font(.text(13)).foregroundStyle(Color.quiet).lineLimit(1).minimumScaleFactor(0.72).frame(width: 118, alignment: .leading)
			Bar(left: limit.left ?? 0).frame(height: 5)
			Text(limit.left.map { "\(Int($0))%" } ?? "–").font(.mono(12.5, .semibold)).foregroundStyle(limit.left.map { Bar.color($0) } ?? .faint).frame(width: 40, alignment: .trailing)
			Text(resets).font(.mono(12)).foregroundStyle(Color.faint).frame(width: 52, alignment: .trailing)
		}
		.lineLimit(1)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel("\(label), \(Int(limit.left ?? 0)) percent left")
	}

	private var resets: String {
		guard let at = limit.resetsAt, at / 1000 > Date.now.timeIntervalSince1970 else { return "" }
		return Elapsed.text(Int(at / 1000 - Date.now.timeIntervalSince1970))
	}
}
