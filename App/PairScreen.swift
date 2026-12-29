import SwiftUI
import VisionKit

struct PairScreen: View {
	@Environment(AppModel.self) private var model

	var body: some View {
		ScrollView {
			VStack(spacing: 18) {
				OmoiMark()
				Text("Connect your PC").font(.largeTitle.bold())
				Text("Run \(Text("omp remote pair").font(.body.monospaced()).foregroundStyle(Color.ink)) on it, then scan the code it shows.")
					.foregroundStyle(Color.quiet)
					.multilineTextAlignment(.center)
				if let problem = model.problem {
					Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Color.bad)
				}
				if case .compare(let digits)? = model.pairingStep { compare(digits) } else { scanner }
				Text("The key stays in this iPhone’s Secure Enclave. Remove the phone from your PC at any time.")
					.font(.footnote)
					.foregroundStyle(Color.faint)
					.multilineTextAlignment(.center)
			}
			.padding(24)
			.frame(maxWidth: 480)
			.frame(maxWidth: .infinity)
		}
		.background(Color.page)
	}

	@ViewBuilder private var scanner: some View {
		if DataScannerViewController.isSupported {
			CodeScanner { text in Task { await model.connect(with: text) } }
				.frame(height: 300)
				.clipShape(.rect(cornerRadius: 28))
				.overlay {
					if let step = model.pairingStep {
						VStack(spacing: 14) {
							ProgressView().controlSize(.large)
							Text(step == .joining ? "Joining your Tailscale network…" : "Connecting to your PC…").font(.callout.weight(.medium))
						}
						.frame(maxWidth: .infinity, maxHeight: .infinity)
						.background(.ultraThinMaterial)
					}
				}
				.accessibilityLabel("Camera, looking for the pairing code")
		}
		PasteButton(payloadType: String.self) { texts in
			guard let text = texts.first else { return }
			Task { await model.connect(with: text) }
		}
		.buttonBorderShape(.capsule)
	}

	private func compare(_ digits: String) -> some View {
		VStack(alignment: .leading, spacing: 10) {
			Text("Check that your PC shows the same code, then confirm it there.").font(.callout).foregroundStyle(Color.quiet)
			HStack {
				Text("\(digits.prefix(3)) \(digits.suffix(3))").font(.system(size: 34, weight: .medium, design: .monospaced))
				Spacer()
				ProgressView()
			}
		}
		.padding(18)
		.background(Color.card, in: .rect(cornerRadius: 20))
		.accessibilityElement(children: .combine)
	}
}

private struct CodeScanner: UIViewControllerRepresentable {
	let found: (String) -> Void

	func makeCoordinator() -> Coordinator { Coordinator(found: found) }

	func makeUIViewController(context: Context) -> DataScannerViewController {
		let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
		scanner.delegate = context.coordinator
		return scanner
	}

	func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
		if !scanner.isScanning { try? scanner.startScanning() }
	}

	final class Coordinator: DataScannerViewControllerDelegate {
		private let found: (String) -> Void
		private var last: String?

		init(found: @escaping (String) -> Void) { self.found = found }

		func dataScanner(_: DataScannerViewController, didAdd items: [RecognizedItem], allItems _: [RecognizedItem]) {
			for case .barcode(let code) in items {
				guard let text = code.payloadStringValue, text != last else { continue }
				last = text
				found(text)
			}
		}
	}
}
