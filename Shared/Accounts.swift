import OmpKit
import SwiftUI

/// Every account of a computer, by provider: what is left of each, the one sessions take first, and how to change
/// that. A click on another account uses it at once; adding one goes through its provider's own steps right here.
struct AccountsView: View {
	let remote: Remote
	/// For the pictures: an account of this provider being added, come as far as this sign-in.
	private let signIn: String?
	@State private var problem: String?
	@State private var adding: Adding?

	init(remote: Remote, adding provider: String? = nil, signIn: String? = nil) {
		self.remote = remote
		self.signIn = signIn
		_adding = State(initialValue: provider.map { Adding(provider: $0) })
	}

	/// An account being added for this provider, or agy itself signed in again.
	private struct Adding: Equatable {
		var provider: String
		var own = false
	}

	/// A computer whose omp predates adding and choosing accounts shows them, and says so.
	private var canChange: Bool { remote.features.contains("accounts") }
	private var accounts: [Usage.Account] { remote.accounts?.accounts ?? remote.usage?.accounts ?? [] }
	private var known: [Accounts.Provider] { remote.accounts?.providers ?? [] }

	private var sections: [(id: String, accounts: [Usage.Account])] {
		Dictionary(grouping: accounts, by: \.provider)
			.map { ($0.key, $0.value.sorted { ($0.held ? 1 : 0, $0.isKeyRow ? 1 : 0, $0.label) < ($1.held ? 1 : 0, $1.isKeyRow ? 1 : 0, $1.label) }) }
			.sorted { Usage.place(of: $0.id) < Usage.place(of: $1.id) }
	}

	/// Providers one could add an account of that have none yet.
	private var others: [Accounts.Provider] {
		known.filter { provider in !accounts.contains { $0.provider == provider.id } }.sorted { $0.name < $1.name }
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 26) {
			if let problem { Text(problem).font(.text(13)).foregroundStyle(Color.bad) }
			if !canChange, remote.usage != nil {
				Text("Update omp on \(remote.name) to add and switch accounts from here.").font(.text(13)).foregroundStyle(Color.quiet)
			}
			ForEach(sections, id: \.id) { section in
				VStack(alignment: .leading, spacing: 0) {
					Heading(Usage.name(of: section.id)).padding(.bottom, 2)
					let keys = section.accounts.filter(\.isKeyRow)
					ForEach(section.accounts) { account in
						AccountLine(
							account: account,
							name: account.isKeyRow ? (keys.count > 1 ? "API key \((keys.firstIndex(of: account) ?? 0) + 1)" : "API key") : account.label,
							hasOthers: section.accounts.count > 1,
							canChange: canChange,
							act: act,
							signInAgain: account.provider == "antigravity-cli" && account.problem != nil ? { adding = Adding(provider: section.id, own: true) } : nil,
						)
					}
					if canChange, let provider = known.first(where: { $0.id == section.id }) { add(provider) }
				}
			}
			if canChange {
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
		.task(id: remote.isCurrent && canChange) {
			guard remote.isCurrent, canChange else { return }
			do {
				try await remote.refreshAccounts()
				problem = nil
			} catch { problem = error.localizedDescription }
		}
	}

	@ViewBuilder private func add(_ provider: Accounts.Provider) -> some View {
		if adding?.provider == provider.id {
			AddAccount(remote: remote, provider: provider, own: adding?.own == true, signIn: signIn) { adding = nil }.padding(.top, 10)
		} else {
			Button("Add account", systemImage: "plus") { adding = Adding(provider: provider.id) }
				.font(.text(14, .semibold)).foregroundStyle(Color.accent).labelStyle(.titleAndIcon).buttonStyle(.plain)
				.frame(minHeight: 40)
				.accessibilityIdentifier("add-\(provider.id)")
		}
	}

	/// The computer tells every client the accounts as they are after an act: the screen changes when that comes.
	private func act(_ request: HubRequest) async {
		do {
			_ = try await remote.ask(request)
			problem = nil
		} catch { problem = error.localizedDescription }
	}
}

/// One account: a click uses it; what is left of it below; the rest behind a quiet menu.
private struct AccountLine: View {
	let account: Usage.Account
	let name: String
	let hasOthers: Bool
	let canChange: Bool
	let act: (HubRequest) async -> Void
	let signInAgain: (() -> Void)?
	@State private var isBusy = false
	@State private var asksSignOut = false

	private var inUse: Bool { account.inUse == true }
	private var allModels: Usage.Block? { account.liveBlocks.filter(\.scope.isEmpty).max { $0.until < $1.until } }

	var body: some View {
		VStack(alignment: .leading, spacing: 7) {
			HStack(spacing: 10) {
				Button(action: use) {
					HStack(spacing: 10) {
						Image(systemName: inUse ? "checkmark.circle.fill" : "circle")
							.font(.system(size: 17, weight: inUse ? .semibold : .regular))
							.foregroundStyle(inUse ? Color.accent : Color.faint)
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
				.disabled(!canChange || isBusy || account.credentialId == nil)
				.accessibilityLabel(inUse ? "\(name), in use" : "Use \(name)")
				if canChange, account.credentialId != nil { menu }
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
		} message: { Text("Sessions working on it stop at their next step, and take another account if there is one.") }
	}

	/// How it stands, in a few words.
	@ViewBuilder private var standing: some View {
		if let problem = account.problem {
			Text(problem).font(.text(12.5)).foregroundStyle(Color.bad).lineLimit(2)
		} else if let hold = account.hold {
			Text(hold.until.map { "On hold until \(Self.time($0))" } ?? "On hold").font(.text(12.5)).foregroundStyle(Color.attention)
		} else if let block = allModels {
			Text("Ran out; back \(Self.time(block.until))").font(.text(12.5)).foregroundStyle(Color.bad)
		} else {
			let left = account.left.map { "\(Int($0))% left" }
			let words = [left, inUse ? "in use" : nil].compactMap(\.self).joined(separator: " · ")
			if !words.isEmpty { Text(words.prefix(1).uppercased() + words.dropFirst()).font(.text(12.5)).foregroundStyle(Color.quiet) }
		}
	}

	private var menu: some View {
		Menu {
			if hasOthers { Button("Use only this one", systemImage: "arrow.left.arrow.right") { run { .useOnly($0, $1) } } }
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
			if !account.liveBlocks.isEmpty { Button("Try it again now", systemImage: "arrow.clockwise") { run { .unblock($0, $1) } } }
			Divider()
			Button("Sign out…", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { asksSignOut = true }
		} label: {
			Image(systemName: "ellipsis").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.faint).frame(width: 30, height: 30).contentShape(.rect)
		}
		.quietMenu()
		.disabled(isBusy)
		.accessibilityLabel("More for \(name)")
	}

	/// Use it now: one on hold is released first, or nothing would take it.
	private func use() {
		guard !inUse else { return }
		run(account.held ? [{ .release($0, $1) }, { .use($0, $1) }] : [{ .use($0, $1) }])
	}

	private func run(_ request: @escaping (String, Int) -> HubRequest) { run([request]) }

	private func run(_ requests: [(String, Int) -> HubRequest]) {
		guard let id = account.credentialId else { return }
		let requests = requests.map { $0(account.provider, id) }
		isBusy = true
		Task {
			for request in requests { await act(request) }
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
	let provider: Accounts.Provider
	/// agy itself, signed in again.
	let own: Bool
	let done: () -> Void
	@State private var byKey = false
	@State private var accepted = false
	@State private var key = ""
	@State private var signIn: String?

	init(remote: Remote, provider: Accounts.Provider, own: Bool, signIn: String? = nil, done: @escaping () -> Void) {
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
