import OmpKit
import SwiftUI

/// What a screen asked the PC for: kept on screen while it is fetched again.
@Observable
final class Fetched<Value: Decodable & Sendable> {
	private(set) var value: Value?
	private(set) var problem: String?
	private(set) var isLoading = false

	func load(_ request: HubRequest, from remote: Remote) async {
		isLoading = true
		defer { isLoading = false }
		do {
			value = try await remote.ask(request, for: Value.self)
			problem = nil
		} catch is CancellationError {
		} catch {
			problem = error.localizedDescription
		}
	}

	func clear() { value = nil }
}

/// Loading, or why there is nothing.
struct FetchState<Value: Decodable & Sendable>: View {
	let fetched: Fetched<Value>

	var body: some View {
		if fetched.value == nil {
			if let problem = fetched.problem, !fetched.isLoading {
				ContentUnavailableView("Could not load this", systemImage: "exclamationmark.triangle", description: Text(problem))
			} else {
				ProgressView()
			}
		}
	}
}
