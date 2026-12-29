import MetricKit
import OmpKit

/// What iOS tells of a crash, a long hang or too much memory of this app, as soon as it runs again. It goes to the
/// owner's PC, which can say where in the code it was, and nowhere else.
enum CrashReports {
	private static let manager = MetricManager()

	static func collect(for remote: @escaping () -> Remote?) async {
		for await report in manager.diagnosticReports {
			if case .diskWriteException = report.result { continue }
			guard let data = try? JSONEncoder().encode(report) else { continue }
			remote()?.report(String(decoding: data, as: UTF8.self))
		}
	}
}
