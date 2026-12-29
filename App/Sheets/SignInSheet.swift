import OmpKit
import SwiftUI

/// Signs agy in to a Google account. Google's own page does it; the user brings the code it shows back here.
struct SignInSheet: View {
	enum Purpose: String, Identifiable {
		/// One more account beside agy's own.
		case add
		/// agy itself, which was signed out.
		case again
		var id: Self { self }
	}

	let remote: Remote
	let purpose: Purpose
	let done: () -> Void
	@State private var signIn: SignIn?
	@State private var code = ""
	@State private var isBusy = false
	@State private var problem: String?
	@State private var page: URL?
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		SheetPage(title: purpose == .add ? "Add a Google account" : "Sign agy in") {
			if let problem { Text(problem).font(.meta).foregroundStyle(Color.bad) }
			if let warning = signIn?.warning {
				VStack(alignment: .leading, spacing: 14) {
					Label("At your own risk", systemImage: "exclamationmark.triangle.fill").font(.text(16, .bold)).foregroundStyle(Color.attention)
					Text(warning).font(.text(15)).lineSpacing(3)
					if purpose == .add { Text("Google may also restrict accounts that it sees used together to get past its limits.").font(.text(15)).lineSpacing(3) }
				}
				Button("Accept and go on") { Task { await begin(accepted: true) } }.buttonStyle(ProminentButton()).disabled(isBusy)
			} else if let link = signIn?.url.flatMap(URL.init) {
				step(1, "Sign in with Google") {
					Button("Open Google") { page = link }.buttonStyle(ProminentButton())
				}
				step(2, "Copy the code Google shows, and bring it here") {
					HStack(spacing: 10) {
						TextField("Code", text: $code).font(.mono(15)).textInputAutocapitalization(.never).autocorrectionDisabled()
							.padding(.horizontal, 14).frame(height: 46).background(Color.card, in: .rect(cornerRadius: 14, style: .continuous))
							.accessibilityIdentifier("code")
						PasteButton(payloadType: String.self) { texts in Task { @MainActor in code = texts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" } }.labelStyle(.iconOnly).tint(.accent).buttonBorderShape(.capsule)
					}
					Button { Task { await finish() } } label: { if isBusy { ProgressView().tint(.inverse) } else { Text("Finish") } }.buttonStyle(ProminentButton()).disabled(code.isEmpty || isBusy)
				}
			} else if problem == nil { ProgressView().frame(maxWidth: .infinity).padding(.top, 60) } else {
				Button("Try again") { Task { await begin(accepted: false) } }.buttonStyle(ProminentButton())
			}
		}
		.task { await begin(accepted: false) }
		.sheet(item: Binding(get: { page.map(Link.init) }, set: { page = $0?.url })) { WebPage(url: $0.url).ignoresSafeArea() }
	}

	private struct Link: Identifiable {
		let url: URL
		var id: URL { url }
	}

	private func step(_ number: Int, _ title: String, @ViewBuilder content: () -> some View) -> some View {
		VStack(alignment: .leading, spacing: 12) {
			HStack(spacing: 10) {
				Text("\(number)").font(.mono(13, .bold)).foregroundStyle(Color.inverse).frame(width: 24, height: 24).background(Color.accent, in: .circle)
				Text(title).font(.text(16, .semibold))
			}
			content()
		}
	}

	private func begin(accepted: Bool) async {
		isBusy = true
		defer { isBusy = false }
		do {
			signIn = try await remote.ask(.signIn(adding: purpose == .add, accepted: accepted), for: SignIn.self)
			problem = nil
		} catch { problem = error.localizedDescription }
	}

	private func finish() async {
		guard let id = signIn?.id else { return }
		isBusy = true
		defer { isBusy = false }
		do {
			_ = try await remote.ask(.finish(id, with: code))
			done()
			dismiss()
		} catch {
			problem = error.localizedDescription
			// A code works once: the next try is a sign-in of its own.
			(signIn, code) = (nil, "")
		}
	}
}
