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
		do {
			if let (pc, key) = try Vault.load() { remote = Remote(pc, key: key, network: path(to: pc.endpoint.host)) }
		} catch {
			problem = error.localizedDescription
		}
	}

	/// A Tailscale address is reached through the app's own Tailscale, any other one directly.
	private func path(to host: String) -> NetworkPath {
		guard Tailnet.reaches(host) else { return { .ephemeral } }
		let tailnet = tailnet ?? Tailnet(name: "omp-iphone") { page in await MainActor.run { self.joinPage = page } }
		self.tailnet = tailnet
		return { try await tailnet.configuration() }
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

	/// Holds the connection while the owner is in another app for a moment.
	@ObservationIgnored private var leaving: Task<Void, Never>?
	@ObservationIgnored private var errand = UIBackgroundTaskIdentifier.invalid

	private func leave(_ remote: Remote) {
		endErrand()
		errand = UIApplication.shared.beginBackgroundTask { [weak self] in
			// iOS wants it back sooner, and ends an app that has not given it back when this returns.
			self?.leaving?.cancel()
			self?.endErrand()
		}
		leaving = Task { [weak self] in
			await remote.save()
			try? await Task.sleep(for: .seconds(25))
			if Task.isCancelled { return }
			await remote.stop()
			self?.endErrand()
		}
	}

	private func endErrand() {
		guard errand != .invalid else { return }
		UIApplication.shared.endBackgroundTask(errand)
		errand = .invalid
	}

	func phase(_ phase: ScenePhase) async {
		guard let remote else { return }
		switch phase {
		case .active:
			leaving?.cancel()
			leaving = nil
			endErrand()
			await remote.start()
			await remote.check()
		case .background:
			leave(remote)
		default: break
		}
	}
}
