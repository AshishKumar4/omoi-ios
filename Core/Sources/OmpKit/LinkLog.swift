import Foundation
import Synchronization
import os

/// What the connection does and when, to find where a return to the computer spends its time: each line goes to the
/// system's log (omp, link) and, once the app names a file, to its end as `<epoch seconds.ms> <text>`, the form the
/// tailnet's own lines have, so that both line up by their time.
public enum LinkLog {
	private static let logger = Logger(subsystem: "omp", category: "link")
	private static let file = Mutex<URL?>(nil)
	private static let writes = DispatchQueue(label: "omp.link-log")
	/// A file past this starts anew: lines of the last days are what a measure reads.
	private static let most: UInt64 = 30 * 1024 * 1024

	/// Where the lines go as well: on the iPhone into its Documents, where a measure fetches it.
	public static func write(to place: URL) { file.withLock { $0 = place } }

	public static func note(_ text: String) {
		logger.notice("\(text, privacy: .public)")
		guard let place = file.withLock({ $0 }) else { return }
		let line = Data((String(format: "%.3f ", Date.now.timeIntervalSince1970) + text + "\n").utf8)
		writes.async {
			let manager = FileManager.default
			let size = (try? manager.attributesOfItem(atPath: place.path)[.size] as? UInt64) ?? 0
			guard size > 0, size < most, let end = try? FileHandle(forWritingTo: place) else {
				try? manager.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
				try? line.write(to: place)
				return
			}
			defer { try? end.close() }
			_ = try? end.seekToEnd()
			try? end.write(contentsOf: line)
		}
	}

	/// Milliseconds since `start`, as the lines give them.
	static func ms(since start: ContinuousClock.Instant) -> Int {
		let took = start.duration(to: .now)
		return Int(took.components.seconds * 1000 + took.components.attoseconds / 1_000_000_000_000_000)
	}
}
