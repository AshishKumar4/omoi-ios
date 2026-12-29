import OmpKit
import SwiftUI
import Vision

/// Pairs a PC as the iPhone does, from the link of `omp remote pair` or a picture of its code; both screens then show
/// the same six digits, and the PC's user confirms them.
struct PairSheet: View {
	let desk: Desk
	@State private var text = ""
	@State private var step: PairingStep?
	@State private var problem: String?
	@State private var isTargeted = false
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Text("Pair a PC").font(.system(size: 18, weight: .bold))
			Text("Run `omp remote pair` on the PC. Paste the link of its code, or drop a picture of the code here.").font(.system(size: 13)).foregroundStyle(Color.quiet)
			TextField("omp-remote://pair?…", text: $text).textFieldStyle(.roundedBorder).plainInput().onSubmit { pair(text) }
			RoundedRectangle(cornerRadius: 10, style: .continuous)
				.strokeBorder(isTargeted ? Color.accent : Color.hair, style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
				.frame(height: 90)
				.overlay { Label("A picture of the code", systemImage: "qrcode").font(.system(size: 13)).foregroundStyle(Color.faint) }
				.dropDestination(for: Data.self, action: { items, _ in read(items) }, isTargeted: { isTargeted = $0 })
			switch step {
			case .compare(let digits):
				Text("Your PC shows \(digits.prefix(3)) \(digits.dropFirst(3)) as well? Confirm it there.").font(.system(size: 15, weight: .semibold))
			case .joining, .connecting: ProgressView().controlSize(.small)
			case nil: EmptyView()
			}
			if let problem { Text(problem).font(.system(size: 12.5)).foregroundStyle(Color.bad) }
			HStack {
				Spacer()
				Button("Cancel", role: .cancel) { dismiss() }
				Button("Pair") { pair(text) }.buttonStyle(.borderedProminent).disabled(text.isEmpty || step != nil)
			}
		}
		.padding(22)
		.frame(width: 460)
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
		guard let code = PairingCode(text) else {
			problem = "This is not a pairing code. Run omp remote pair on your PC and use the code it shows."
			return
		}
		problem = nil
		step = .joining
		Task {
			defer { step = nil }
			do {
				let key = try EnclaveKey()
				let pc = try await OmpKit.pair(code, as: Host.current().localizedName ?? "Mac", key: key) { next in await MainActor.run { step = next } }
				await desk.add(.paired(pc, key: key.stored))
				dismiss()
			} catch { problem = error.localizedDescription }
		}
	}
}
