import Foundation

/// How what shows stands to what is: the one truth of every sign that something goes on.
public enum Freshness: Hashable, Sendable {
	/// It shows what is now.
	case live
	/// The computer is being reached, or has not answered yet: this is what was at `asOf`, where that is known.
	case catchingUp(asOf: Date?)
	/// The connection stands, and no answer came since `since`: what shows may be old.
	case silent(since: Date)

	public var isLive: Bool { self == .live }
}
