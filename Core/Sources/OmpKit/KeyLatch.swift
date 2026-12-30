import Observation

/// Ctrl and Alt of a phone's key row: they stay for the next key, and a second tap holds them until a third.
@MainActor @Observable public final class KeyLatch {
	public enum State: Sendable {
		case off, once, held

		/// What a tap makes of it.
		public var next: Self {
			switch self {
			case .off: .once
			case .once: .held
			case .held: .off
			}
		}
	}

	public var control = State.off
	public var alt = State.off

	public init() {}

	/// What a key is with Ctrl and Alt as they stand; one that stays for one key is let go after it. A paste and the mouse
	/// keep them for the next key.
	public func apply(to input: ScreenInput) -> ScreenInput {
		switch input {
		case .paste, .mouse: return input
		case .text, .key: break
		}
		let applied = input.modified(control: control != .off, alt: alt != .off)
		if control == .once { control = .off }
		if alt == .once { alt = .off }
		return applied
	}
}
