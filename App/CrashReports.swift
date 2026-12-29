import MetricKit
import OmpKit
import OmpRpc

/// What iOS tells of a crash or a long hang of this app, at its next start. The reports go to the owner's PC, which can
/// say where in the code it was, and nowhere else.
final class CrashReports: NSObject, MXMetricManagerSubscriber {
	static let shared = CrashReports()
	private nonisolated static let folder = URL.applicationSupportDirectory.appending(path: "crashes", directoryHint: .isDirectory)

	func start() { MXMetricManager.shared.add(self) }

	nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
		for payload in payloads where !(payload.crashDiagnostics ?? []).isEmpty || !(payload.hangDiagnostics ?? []).isEmpty {
			try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
			try? payload.jsonRepresentation().write(to: Self.folder.appending(path: "\(UUID().uuidString).json"))
		}
	}

	/// Each stays on the phone until the PC has it.
	func deliver(to remote: Remote) async {
		let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
		for file in files {
			guard let data = try? Data(contentsOf: file), let report = try? JSONDecoder().decode(JSONValue.self, from: data), (try? await remote.ask(.crash(report))) != nil else { continue }
			try? FileManager.default.removeItem(at: file)
		}
	}
}
