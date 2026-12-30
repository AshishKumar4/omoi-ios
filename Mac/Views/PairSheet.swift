import OmpKit
import SwiftUI
import Vision

/// Pairs a PC as the iPhone does, in a sheet of the settings.
struct PairSheet: View {
	let desk: Desk
	@Environment(\.dismiss) private var dismiss
	@Environment(\.sheetClose) private var sheetClose

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Text("Pair a PC").font(.system(size: 18, weight: .bold))
			PairForm(desk: desk) { dismiss() }
			HStack {
				Spacer()
				Button("Cancel", role: .cancel) { dismiss(sheetClose) }.keyboardShortcut(.cancelAction).help("Cancel (Esc)")
			}
		}
		.padding(22)
		.frame(width: 480)
	}
}

/// The way to pair: the command to run on the PC, then its link pasted here or a picture of its code dropped here. Both
/// screens then show the same six digits, and the PC's user confirms them.
struct PairForm: View {
	let desk: Desk
	/// The PC is paired and added.
	let paired: () -> Void
	@State private var text = ""
	@State private var step: PairingStep?
	@State private var problem: String?
	@State private var isTargeted = false
	@State private var isCopied = false
	/// The pairing on its way; it ends when the form goes.
	@State private var pairing: Task<Void, Never>?

	private static let command = "omp remote pair"

	var body: some View {
		form.onDisappear { pairing?.cancel() }
	}

	private var form: some View {
		VStack(alignment: .leading, spacing: 12) {
			Text("1. On your PC, run").font(.system(size: 13)).foregroundStyle(Color.quiet)
			HStack(spacing: 10) {
				Text(Self.command).font(.system(size: 13, weight: .semibold, design: .monospaced)).textSelection(.enabled)
				Spacer(minLength: 0)
				Button(isCopied ? "Copied" : "Copy") {
					Platform.copy(Self.command)
					isCopied = true
				}
				.buttonStyle(.borderless)
				.font(.system(size: 12))
			}
			.padding(.horizontal, 12)
			.frame(height: 34)
			.background(Color.raised, in: .rect(cornerRadius: 8, style: .continuous))
			Text("2. Paste the link it shows.").font(.system(size: 13)).foregroundStyle(Color.quiet)
			HStack(spacing: 10) {
				TextField("omp-remote://pair?…", text: $text).textFieldStyle(.roundedBorder).plainInput().onSubmit { pair(text) }
				Button("Pair") { pair(text) }.buttonStyle(.borderedProminent).disabled(text.isEmpty || step != nil)
			}
			Text("Or take a picture of its code (⌘⇧4) and drop it here.").font(.system(size: 12)).foregroundStyle(Color.faint)
			RoundedRectangle(cornerRadius: 10, style: .continuous)
				.strokeBorder(isTargeted ? Color.accent : Color.hair, style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
				.frame(height: 64)
				.overlay { Label("A picture of the code", systemImage: "qrcode").font(.system(size: 12.5)).foregroundStyle(Color.faint) }
				.dropDestination(for: Data.self, action: { items, _ in read(items) }, isTargeted: { isTargeted = $0 })
			switch step {
			case .compare(let digits):
				Text("3. Your PC shows \(digits.prefix(3)) \(digits.dropFirst(3)) as well? Confirm it there.").font(.system(size: 15, weight: .semibold))
			case .joining, .connecting:
				HStack(spacing: 8) {
					ProgressView().controlSize(.small)
					Text("Reaching your PC").font(.system(size: 13)).foregroundStyle(Color.quiet)
				}
			case nil: EmptyView()
			}
			if let problem { Text(problem).font(.system(size: 12.5)).foregroundStyle(Color.bad) }
		}
	}

	/// The code in a picture, as the iPhone's camera reads it.
	private func read(_ items: [Data]) -> Bool {
		for data in items {
			let request = VNDetectBarcodesRequest()
			request.symbologies = [.qr]
			try? VNImageRequestHandler(data: data).perform([request])
			if let link = request.results?.compactMap(\.payloadStringValue).first {
				text = link
				pair(link)
				return true
			}
		}
		problem = "There is no code in that picture."
		return false
	}

	private func pair(_ text: String) {
		guard step == nil else { return }
		guard let code = PairingCode(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
			problem = "This is not a pairing link. Run omp remote pair on your PC and paste the link it shows."
			return
		}
		problem = nil
		step = .joining
		pairing = Task {
			defer { step = nil }
			do {
				// Made in this Mac's Secure Enclave: its wrapped form is kept in the app's settings, useless elsewhere, and no
				// keychain asks for a password.
				let key = try EnclaveKey()
				let pc = try await OmpKit.pair(code, as: Host.current().localizedName ?? "Mac", key: key) { next in await MainActor.run { step = next } }
				// Closed meanwhile: the user has given up on it.
				try Task.checkCancellation()
				await desk.add(.paired(pc, key: key.stored))
				paired()
			} catch is CancellationError {
			} catch { problem = error.localizedDescription }
		}
	}
}
