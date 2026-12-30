import OmpKit
import SwiftUI

/// Every account of a computer, by provider: what is left of each, and the one sessions use. A click on another uses
/// it at once, setting the others aside; adding one goes through its provider's own steps right here.
struct AccountsView: View {
	let remote: Remote
	/// For the pictures: an account of this provider being added, come as far as this sign-in.
	private let signIn: String?
	@State private var problem: String?
	@State private var adding: Adding?

	/// An account being added for this provider, or agy itself signed in again.
	private struct Adding: Equatable {
		var provider: String
		var own = false
	}

	init(remote: Remote, adding provider: String? = nil, signIn: String? = nil) {
		self.remote = remote
		self.signIn = signIn
		_adding = State(initialValue: provider.map { Adding(provider: $0) })
	}

	/// A computer whose omp predates adding accounts shows them, and says so.
	private var canAdd: Bool { remote.features.contains("accounts") }
	private var accounts: [Usage.Account] { remote.usage?.accounts ?? [] }
	private var known: [Provider] { remote.providers ?? [] }

	private var sections: [(id: String, accounts: [Usage.Account])] {
		Dictionary(grouping: accounts, by: \.provider)
			.map { ($0.key, $0.value.sorted { ($0.isKey == true ? 1 : 0, $0.label) < ($1.isKey == true ? 1 : 0, $1.label) }) }
			.sorted { Usage.place(of: $0.id) < Usage.place(of: $1.id) }
	}

	/// Providers an account could be added of that have none yet.
	private var others: [Provider] {
		known.filter { provider in !accounts.contains { $0.provider == provider.id } }.sorted { $0.name < $1.name }
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 26) {
			if let problem { Text(problem).font(.text(13)).foregroundStyle(Color.bad) }
			if !canAdd, remote.usage != nil {
				Text("Update omp on \(remote.name) to add accounts from here.").font(.text(13)).foregroundStyle(Color.quiet)
			}
			ForEach(sections, id: \.id) { section in
				VStack(alignment: .leading, spacing: 0) {
					Heading(Usage.name(of: section.id)).padding(.bottom, 2)
					let keys = section.accounts.filter { $0.isKey == true }
					ForEach(section.accounts) { account in
						AccountLine(
							account: account,
							name: account.isKey == true ? (keys.count > 1 ? "API key \((keys.firstIndex(of: account) ?? 0) + 1)" : "API key") : account.label,
							// The one in use is the one not set aside; a click makes another that one.
							isUsed: !account.held && section.accounts.allSatisfy { $0 == account || $0.held },
							canSignOut: canAdd || account.provider == "antigravity-cli",
							act: act,
							signInAgain: account.problem != nil && account.isKey != true && canAdd && known.contains { $0.id == section.id && $0.signIn } ? { adding = Adding(provider: section.id, own: account.provider == "antigravity-cli") } : nil,
						)
					}
					if canAdd, let provider = known.first(where: { $0.id == section.id }) { add(provider) }
				}
			}
			if canAdd {
				if let provider = others.first(where: { $0.id == adding?.provider }) {
					add(provider)
				} else if !others.isEmpty {
					Menu {
						ForEach(others) { provider in Button(provider.name) { adding = Adding(provider: provider.id) } }
					} label: {
						Label(accounts.isEmpty ? "Add an account" : "Add an account of another provider", systemImage: "plus")
							.font(.text(14, .semibold)).foregroundStyle(Color.accent)
					}
					.quietMenu()
				}
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.task(id: remote.isCurrent && canAdd) {
			guard remote.isCurrent, canAdd else { return }
			do {
				try await remote.refreshProviders()
				problem = nil
			} catch { problem = error.localizedDescription }
		}
	}

	@ViewBuilder private func add(_ provider: Provider) -> some View {
		if adding?.provider == provider.id {
			AddAccount(remote: remote, provider: provider, own: adding?.own == true, signIn: signIn) {
				adding = nil
				Task { await remote.refreshUsage() }
			}
			.padding(.top, 10)
		} else {
			Button("Add account", systemImage: "plus") { adding = Adding(provider: provider.id) }
				.font(.text(14, .semibold)).foregroundStyle(Color.accent).labelStyle(.titleAndIcon).buttonStyle(.plain)
				.frame(minHeight: 40)
				.accessibilityIdentifier("add-\(provider.id)")
		}
	}

	private func act(_ request: HubRequest) async {
		do {
			_ = try await remote.ask(request)
			problem = nil
			await remote.refreshUsage()
		} catch { problem = error.localizedDescription }
	}
}

/// One account: a click uses it; what is left of it below; the rest behind a quiet menu.
private struct AccountLine: View {
	let account: Usage.Account
	let name: String
	/// Sessions use this one: the others of its provider are set aside.
	let isUsed: Bool
	let canSignOut: Bool
	let act: (HubRequest) async -> Void
	let signInAgain: (() -> Void)?
	@State private var isBusy = false
	@State private var asksSignOut = false

	private var blocks: [Usage.Block] { (account.blocks ?? []).filter { $0.until > Date.now.timeIntervalSince1970 * 1000 } }
	private var allModels: Usage.Block? { blocks.filter(\.scope.isEmpty).max { $0.until < $1.until } }

	var body: some View {
		VStack(alignment: .leading, spacing: 7) {
			HStack(spacing: 10) {
				Button(action: use) {
					HStack(spacing: 10) {
						Image(systemName: isUsed ? "checkmark.circle.fill" : account.held ? "pause.circle" : "circle")
							.font(.system(size: 17, weight: isUsed ? .semibold : .regular))
							.foregroundStyle(isUsed ? Color.accent : Color.faint)
						VStack(alignment: .leading, spacing: 2) {
							Text(name).font(.text(15, .semibold)).foregroundStyle(account.held ? Color.quiet : .ink).lineLimit(1).truncationMode(.middle)
							standing
						}
						Spacer(minLength: 0)
						if isBusy { ProgressView().controlSize(.small) }
					}
					.contentShape(.rect)
				}
				.buttonStyle(.plain)
				// The one in use is not dimmed: it is the one to see.
				.disabled(isBusy || account.credentialId == nil)
				.accessibilityLabel(isUsed ? "\(name), in use" : "Use \(name)")
				if account.credentialId != nil { menu }
			}
			if let signInAgain {
				Button("Sign in again", action: signInAgain).font(.text(14, .semibold)).foregroundStyle(Color.accent).buttonStyle(.plain)
			}
			let provider = Usage.name(of: account.provider)
			ForEach(Array(account.limits.enumerated()), id: \.offset) { _, limit in
				LimitLine(limit: limit, label: limit.label.hasPrefix(provider) ? String(limit.label.dropFirst(provider.count + 1)) : limit.label)
					.opacity(account.held ? 0.45 : 1)
			}
			.padding(.leading, 27)
		}
		.padding(.vertical, 11)
		.overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 0.7) }
		.confirmationDialog("Sign out of \(name)?", isPresented: $asksSignOut, titleVisibility: .visible) {
			Button("Sign out", role: .destructive) { run { .signOut($0, $1) } }
		} message: { Text("Sessions working on it stop at their next step.") }
	}

	/// How it stands, in a few words.
	@ViewBuilder private var standing: some View {
		if let problem = account.problem {
			Text(problem).font(.text(12.5)).foregroundStyle(Color.bad).lineLimit(2)
		} else if let hold = account.hold {
			Text(hold.until.map { "Resting until \(Self.time($0))" } ?? "Resting").font(.text(12.5)).foregroundStyle(Color.quiet)
		} else if let block = allModels {
			Text("Ran out; back \(Self.time(block.until))").font(.text(12.5)).foregroundStyle(Color.bad)
		} else {
			let words = [account.left.map { "\(Int($0))% left" }, isUsed ? "in use" : nil].compactMap(\.self).joined(separator: " · ")
			if !words.isEmpty { Text(words.prefix(1).uppercased() + words.dropFirst()).font(.text(12.5)).foregroundStyle(Color.quiet) }
		}
	}

	private var menu: some View {
		Menu {
			if account.held {
				Button("Release", systemImage: "play.fill") { run { .release($0, $1) } }
			} else {
				Button("Hold", systemImage: "pause.fill") { run { .hold($0, $1) } }
				Menu("Hold until", systemImage: "clock") {
					Button("In 1 hour") { run { .hold($0, $1, until: .now.addingTimeInterval(3600)) } }
					Button("In 5 hours") { run { .hold($0, $1, until: .now.addingTimeInterval(5 * 3600)) } }
					Button("Tomorrow at 9") { run { .hold($0, $1, until: Calendar.current.nextDate(after: .now, matching: DateComponents(hour: 9), matchingPolicy: .nextTime)) } }
					if let next = account.limits.compactMap(\.resetsAt).max(), next > Date.now.timeIntervalSince1970 * 1000 {
						Button("Until its limits reset, \(Self.time(next))") { run { .hold($0, $1, until: Date(timeIntervalSince1970: next / 1000)) } }
					}
				}
			}
			ForEach(account.familyHolds ?? [], id: \.self) { hold in
				Button("Use for \(hold.family.capitalized) again", systemImage: "play.fill") { run { .release($0, $1, family: hold.family) } }
			}
			if !blocks.isEmpty { Button("Try it again now", systemImage: "arrow.clockwise") { run { .unblock($0, $1) } } }
			if canSignOut {
				Divider()
				Button("Sign out…", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { asksSignOut = true }
			}
		} label: {
			Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.faint).frame(width: 30, height: 30).contentShape(.rect)
		}
		.quietMenu()
		.disabled(isBusy)
		.accessibilityLabel("More for \(name)")
	}

	/// Use it now: the computer sets the provider's others aside, and takes this one off a hold.
	private func use() {
		guard !isUsed else { return }
		run { .use($0, $1) }
	}

	private func run(_ request: (String, Int) -> HubRequest) {
		guard let id = account.credentialId else { return }
		let request = request(account.provider, id)
		isBusy = true
		Task {
			await act(request)
			isBusy = false
		}
	}

	private static func time(_ ms: Double) -> String {
		let date = Date(timeIntervalSince1970: ms / 1000)
		return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
	}
}

/// Adds an account of one provider, in place: its sign-in page, then the code or address to bring back; or a key.
struct AddAccount: View {
	let remote: Remote
	let provider: Provider
	/// agy itself, signed in again.
	let own: Bool
	let done: () -> Void
	@State private var byKey = false
	@State private var accepted = false
	@State private var key = ""
	@State private var signIn: String?

	init(remote: Remote, provider: Provider, own: Bool, signIn: String? = nil, done: @escaping () -> Void) {
		self.remote = remote
		self.provider = provider
		self.own = own
		self.done = done
		_signIn = State(initialValue: signIn)
	}

	@State private var typed = ""
	@State private var problem: String?
	@State private var isBusy = false
	#if os(iOS)
		@State private var page: URL?
	#else
		@Environment(\.openURL) private var openURL
	#endif

	private var steps: [SignInStep] { signIn.flatMap { remote.signIns[$0] } ?? [] }
	private var last: SignInStep? { steps.last }
	private var isOver: Bool { last?.kind == .done || last?.kind == .failed }

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			HStack {
				Text(own ? "Sign \(provider.name) in again" : "Add a \(provider.name) account").font(.text(16, .semibold))
				Spacer()
				if last?.kind != .done { Button("Cancel", action: cancel).font(.text(14)).foregroundStyle(Color.quiet).buttonStyle(.plain) }
			}
			if let problem { Text(problem).font(.text(13)).foregroundStyle(Color.bad) }
			if signIn == nil { start } else { progress }
		}
		.padding(16)
		.background(Color.card, in: .rect(cornerRadius: 14, style: .continuous))
		.onChange(of: last) { _, step in
			guard step?.kind == .done else { return }
			Task {
				try? await Task.sleep(for: .seconds(1.5))
				finish()
			}
		}
		#if os(iOS)
			.sheet(item: Binding(get: { page.map(Page.init) }, set: { page = $0?.url })) { WebPage(url: $0.url).ignoresSafeArea() }
		#endif
	}

	/// How it is added, and what it puts at risk.
	@ViewBuilder private var start: some View {
		if provider.key, provider.signIn, !own {
			Picker("How", selection: $byKey) {
				Text("Sign in").tag(false)
				Text("API key").tag(true)
			}
			.pickerStyle(.segmented)
			.labelsHidden()
		}
		if byKey {
			SecureField("Paste the key", text: $key).font(.mono(15)).field()
			Button { begin() } label: { busyLabel("Add the key") }.buttonStyle(ProminentButton()).disabled(key.isEmpty || isBusy)
		} else if let warning = provider.warning, !accepted {
			Label("At your own risk", systemImage: "exclamationmark.triangle.fill").font(.text(14, .bold)).foregroundStyle(Color.attention)
			Text(warning).font(.text(14)).lineSpacing(3)
			Button("Accept and sign in") {
				accepted = true
				begin()
			}
			.buttonStyle(ProminentButton())
		} else {
			Button { begin() } label: { busyLabel("Sign in") }.buttonStyle(ProminentButton()).disabled(isBusy)
		}
	}

	/// The sign-in's steps so far: the page to open stays, the step that waits for the user is at the end.
	@ViewBuilder private var progress: some View {
		if let link = steps.last(where: { $0.kind == .open })?.url.flatMap(URL.init), !isOver {
			if let instructions = steps.last(where: { $0.kind == .open })?.instructions {
				Text(instructions).font(.text(14)).foregroundStyle(Color.quiet)
			}
			Button("Open the sign-in page") { open(link) }.buttonStyle(ProminentButton())
		}
		if let last {
			switch last.kind {
			case .progress: Label(last.message ?? "Waiting…", systemImage: "hourglass").font(.text(14))
			case .paste, .ask: answer(last)
			case .done: Label("Added \(last.account?.label ?? provider.name)", systemImage: "checkmark.circle.fill").font(.text(15, .semibold)).foregroundStyle(Color.good)
			case .failed:
				Text(last.reason ?? "It did not work.").font(.text(14)).foregroundStyle(Color.bad)
				Button("Try again") {
					finishSignIn()
					begin()
				}
				.buttonStyle(ProminentButton())
			case .open: EmptyView()
			}
		} else {
			ProgressView().frame(maxWidth: .infinity)
		}
	}

	/// What the step asks for: one of its choices, or a field; a paste goes in at once.
	@ViewBuilder private func answer(_ step: SignInStep) -> some View {
		Text(step.message ?? "Paste the code here.").font(.text(14))
		if let choices = step.choices {
			ForEach(choices, id: \.self) { choice in
				Button(choice) { reply(choice) }.font(.text(14, .semibold)).buttonStyle(.plain).foregroundStyle(Color.accent).frame(minHeight: 36)
			}
		} else {
			HStack(spacing: 10) {
				Group {
					if step.secret == true { SecureField(step.placeholder ?? "", text: $typed) } else { TextField(step.placeholder ?? "Code or address", text: $typed) }
				}
				.font(.mono(15)).field()
				.accessibilityIdentifier("code")
				#if os(iOS)
					PasteButton(payloadType: String.self) { texts in Task { @MainActor in typed = texts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" } }
						.labelStyle(.iconOnly).tint(.accent).buttonBorderShape(.capsule)
				#endif
			}
			Button { reply(typed) } label: { busyLabel("Go on") }.buttonStyle(ProminentButton()).disabled((typed.isEmpty && step.allowEmpty != true) || isBusy)
		}
	}

	private func busyLabel(_ title: String) -> some View {
		Group { if isBusy { ProgressView() } else { Text(title) } }
	}

	private func open(_ link: URL) {
		#if os(iOS)
			page = link
		#else
			openURL(link)
		#endif
	}

	private func begin() {
		isBusy = true
		problem = nil
		let request = HubRequest.add(provider.id, signingIn: !byKey, accepted: accepted, own: own, key: byKey ? key : nil)
		// A key is sent once, and kept nowhere here.
		key = ""
		Task {
			defer { isBusy = false }
			do { signIn = try await remote.add(request) } catch { problem = error.localizedDescription }
		}
	}

	private func reply(_ text: String) {
		guard let signIn, let n = steps.lastIndex(where: \.asks).map({ $0 + 1 }) else { return }
		isBusy = true
		typed = ""
		Task {
			defer { isBusy = false }
			do { _ = try await remote.ask(.reply(signIn, step: n, text)) } catch { problem = error.localizedDescription }
		}
	}

	private func cancel() {
		if let signIn, !isOver { Task { _ = try? await remote.ask(.cancel(signIn)) } }
		finish()
	}

	private func finishSignIn() {
		if let signIn { remote.forget(signIn: signIn) }
		signIn = nil
	}

	private func finish() {
		finishSignIn()
		done()
	}

	#if os(iOS)
		private struct Page: Identifiable {
			let url: URL
			var id: URL { url }
		}
	#endif
}

extension View {
	/// A menu that shows only its label, quietly, on both platforms.
	func quietMenu() -> some View {
		#if os(macOS)
			menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
		#else
			buttonStyle(.plain)
		#endif
	}

	/// A text field on a card of its own.
	fileprivate func field() -> some View {
		textFieldStyle(.plain)
			#if os(iOS)
				.textInputAutocapitalization(.never)
			#endif
			.autocorrectionDisabled()
			.padding(.horizontal, 12)
			.frame(height: 42)
			.background(Color.raised, in: .rect(cornerRadius: 11, style: .continuous))
	}
}
