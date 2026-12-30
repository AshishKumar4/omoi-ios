import Foundation

/// What is worked out once for the same words and kept while memory allows: the system lets it go when it needs the room.
/// For what a view's body asks again and again (it is asked once more for each change around it), where working it out
/// costs more than a look-up.
@MainActor final class Remembered<Value> {
	private final class Kept {
		let value: Value
		init(_ value: Value) { self.value = value }
	}

	private let kept = NSCache<NSString, Kept>()

	func callAsFunction(_ key: String, make: () -> Value) -> Value {
		if let found = kept.object(forKey: key as NSString) { return found.value }
		let value = make()
		kept.setObject(Kept(value), forKey: key as NSString)
		return value
	}
}
