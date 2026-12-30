import Observation
import OmpKit
import SwiftUI
import Tailnet
import UIKit

@Observable
final class AppModel {
	private(set) var remote: Remote?
	/// What pairing does now, or nil.
	private(set) var pairingStep: PairingStep?
	var problem: String?
	/// Tailscale's page where the user lets this phone into their network.
	var joinPage: URL?
	@ObservationIgnored private var tailnet: Tailnet?

	init() {
		#if DEBUG
			if ProcessInfo.processInfo.environment["OMP_RESET"] != nil { try? Vault.clear() }
		#endif
		// What the connection does, where a measure fetches it from the phone.
		LinkLog.write(to: URL.documentsDirectory.appending(path: "link.log"))
		do {
			if let (pc, key) = try Vault.load() { remote = Remote(pc, key: key, network: path(to: pc.endpoint.host)) }
		} catch {
			problem = error.localizedDescription
		}
	}

	/// A Tailscale address is reached through the app's own Tailscale, any other one directly.
	private func path(to host: String) -> NetworkPath {
		guard Tailnet.reaches(host) else { return { _ in .ephemeral } }
		let tailnet = tailnet ?? Tailnet(name: "omp-iphone", note: LinkLog.note) { [weak self] page in await MainActor.run { self?.joinPage = page } }
		self.tailnet = tailnet
		return { misses in try await tailnet.configuration(misses: misses) }
	}

	func connect(with text: String) async {
		guard pairingStep == nil else { return }
		guard let code = PairingCode(text) else {
			problem = "This is not a pairing code. Run omp remote pair on your PC and scan the code it shows."
			return
		}
		pairingStep = .joining
		problem = nil
		defer { pairingStep = nil }
		do {
			let key = try EnclaveKey()
			let pc = try await pair(code, as: UIDevice.current.name, key: key, network: path(to: code.host)) { step in
				await MainActor.run { self.pairingStep = step }
			}
			try Vault.save(pc, key: key)
			let remote = Remote(pc, key: key, network: path(to: pc.endpoint.host))
			await remote.start()
			withAnimation { self.remote = remote }
		} catch {
			problem = error.localizedDescription
		}
	}

	func forget() async {
		await remote?.forget()
		await tailnet?.leave()
		tailnet = nil
		do { try Vault.clear() } catch { problem = error.localizedDescription }
		withAnimation { remote = nil }
	}

	/// The time iOS gives the app in the background; to be given back once, by whoever is first.
	private final class Errand {
		private var id = UIBackgroundTaskIdentifier.invalid
		/// What is done in it; iOS can want the time back before that is through.
		var task: Task<Void, Never>?

		init() {
			id = UIApplication.shared.beginBackgroundTask { [weak self] in
				self?.task?.cancel()
				// iOS ends an app that has not given it back when this returns.
				self?.end()
			}
		}

		func end() {
			guard id != .invalid else { return }
			UIApplication.shared.endBackgroundTask(id)
			id = .invalid
		}
	}

	/// Holds the connection while the owner is in another app for a moment, and lets go of it after that.
	@ObservationIgnored private var leaving: Task<Void, Never>?

	private func leave(_ remote: Remote) {
		leaving?.cancel()
		let end = ContinuousClock.now + .seconds(25)
		let errand = Errand()
		let task = Task {
			defer { errand.end() }
			await remote.save()
			try? await Task.sleep(until: end)
			if Task.isCancelled { return }
			await remote.save()
			// The owner may have come back while that was written; the connection is theirs again then.
			if Task.isCancelled { return }
			await remote.stop()
		}
		errand.task = task
		leaving = task
	}

	/// The app is away: in the background, or not started yet.
	@ObservationIgnored private var isAway = true

	/// The way back begins at `inactive`, about 0.3 s before `active` (median of 79 returns): the connection starts there.
	func phase(_ phase: ScenePhase) async {
		switch phase {
		case .inactive, .active:
			guard isAway else { return }
			isAway = false
			await tailnet?.resume()
			guard let remote else { return }
			leaving?.cancel()
			await remote.start()
			await remote.check()
		case .background:
			isAway = true
			if let remote { leave(remote) }
		@unknown default: break
		}
	}
}
