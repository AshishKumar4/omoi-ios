import AppKit
import Foundation
import Observation
import OmpKit

/// How a computer is reached.
enum Place: Codable, Hashable {
	/// This Mac, through `omp remote stdio`.
	case here
	/// Another computer, through the user's own ssh and a host of their configuration.
	case ssh(String)
	/// A PC paired as the iPhone is, with this Mac's key: the Secure Enclave's own wrapping of it, useless elsewhere.
	case paired(PairedPC, key: Data)

	/// Names the computer in this app, and what is kept of it, from one start to the next.
	var id: String {
		switch self {
		case .here: "here"
		case .ssh(let host): "ssh-\(host)"
		case .paired(let pc, _): pc.device
		}
	}

	/// How it is called until it says its own name.
	var title: String {
		switch self {
		case .here: Host.current().localizedName ?? "This Mac"
		case .ssh(let host): host
		case .paired(let pc, _): pc.name
		}
	}

	func connection() -> Connection {
		switch self {
		case .here:
			Connection(watching: []) {
				guard let command = PipeLink.Command.here(path: await ShellEnvironment.path()) else {
					throw LinkError.refused("omp is not installed on this Mac, or not on the PATH of your shell.")
				}
				return PipeLink(command)
			}
		// A network can go away under ssh without a word, also after a sleep on the same network: a new way out of the Mac,
		// and a silence, are worth a question.
		case .ssh(let host): Connection(watching: [.route, .silence]) { PipeLink(.ssh(host)) }
		case .paired(let pc, let stored):
			if let key = try? EnclaveKey(stored: stored) {
				Connection(to: pc, key: key)
			} else {
				Connection(watching: []) { throw LinkError.refused("This Mac's key for \(pc.name) is gone. Pair it again.") }
			}
		}
	}

	var pc: PairedPC? { if case .paired(let pc, _) = self { pc } else { nil } }
}

/// One computer, with its own connection and state. One that is away keeps what was last known.
@MainActor @Observable final class Computer: Identifiable {
	enum Condition: Equatable {
		case live
		case reconnecting
		/// It cannot be reached until the user does something, or for a reason it says.
		case away(String?)
	}

	let place: Place
	let remote: Remote
	var id: String { place.id }
	/// The name the owner gave it here, in place of the one it says itself.
	var given: String?
	/// Closed, and not ended yet: the sidebar leaves them out while they can be undone.
	var hidden: Set<Item> = []
	var name: String { given ?? remote.name }

	init(_ place: Place, remote: Remote? = nil) {
		self.place = place
		self.remote = remote ?? Remote(name: place.title, copy: place.id, connection: place.connection(), pc: place.pc)
		self.remote.followsTerminals = true
	}

	var condition: Condition {
		if case .refused(let reason) = remote.state { return .away(reason) }
		if remote.isCurrent { return .live }
		return remote.isLate ? .away(remote.problem) : .reconnecting
	}

	/// Tries again now, also after a refusal the user did something about.
	func retry() async {
		await remote.stop()
		await remote.start()
	}

	// MARK: Sessions on screen

	/// How many parts show each session: it is let go once none does. A session resumed in another process is the
	/// same one, whatever its process.
	private var shown: [ObjectIdentifier: Int] = [:]

	func show(_ pid: Int) -> Session {
		let session = remote.session(pid)
		shown[ObjectIdentifier(session), default: 0] += 1
		return session
	}

	func hide(_ session: Session) {
		let id = ObjectIdentifier(session)
		shown[id, default: 1] -= 1
		guard shown[id] == 0 else { return }
		shown[id] = nil
		// A part that takes it meanwhile, as when parts are rearranged, keeps it: it is let go only if none shows it then.
		Task { [weak self] in
			guard let self, shown[id] == nil else { return }
			await remote.close(session)
		}
	}
}

/// All computers of this Mac, in the order the user gave them.
@MainActor @Observable final class Desk {
	static let shared = Desk(places: Desk.saved)

	private(set) var computers: [Computer]
	/// Kept from one start to the next; a desk of made-up computers keeps nothing.
	private let keeps: Bool
	/// Sessions and terminals closed with Undo, for every window.
	let closing = Closing()
	/// What a notification was clicked for: the window in front opens it.
	var asked: Item?
	/// A sidebar row, or a part by its header, on its way to a part of any window: only a part takes it, and only that drag.
	var dragged: Dragged?

	init(places: [Place]) {
		computers = places.map { Computer($0) }
		keeps = true
		let names = UserDefaults.standard.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
		for computer in computers { computer.given = names[computer.id] }
	}

	init(computers: [Computer]) {
		self.computers = computers
		keeps = false
	}

	func start() async {
		for computer in computers { await computer.remote.start() }
		guard waking == nil else { return }
		// After a sleep, a connection can be dead without a word, and the watches would take seconds to find out: each
		// computer is asked at once, with another connection reached beside it.
		waking = Task { [weak self] in
			for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification) {
				guard let self else { return }
				for computer in computers { await computer.remote.check() }
			}
		}
	}

	@ObservationIgnored private var waking: Task<Void, Never>?

	func computer(_ id: String) -> Computer? { computers.first { $0.id == id } }

	/// Everything kept of each computer is written down.
	func save() async {
		for computer in computers { await computer.remote.save() }
	}

	func add(_ place: Place) async {
		guard computer(place.id) == nil else { return }
		let computer = Computer(place)
		computers.append(computer)
		remember()
		await computer.remote.start()
	}

	func remove(_ computer: Computer) async {
		computers.removeAll { $0 === computer }
		remember()
		await computer.remote.forget()
	}

	private static let key = "computers"
	private static let namesKey = "computer.names"

	/// The owner's own name for it; an empty one gives it back its own.
	func rename(_ computer: Computer, to name: String) {
		let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		computer.given = name.isEmpty ? nil : name
		guard keeps else { return }
		var names = UserDefaults.standard.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
		names[computer.id] = computer.given
		UserDefaults.standard.set(names, forKey: Self.namesKey)
	}

	/// None the first time: the user pairs a PC, or adds one, before any is tried.
	private static var saved: [Place] {
		UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Place].self, from: $0) } ?? []
	}

	/// Whether omp is on this Mac, on the PATH of the user's shell; nil until it was looked for.
	private(set) var hasOmpHere: Bool?

	/// It asks the user's login shell for its PATH once; a desk of made-up computers asks nothing.
	func lookForOmpHere() async {
		guard keeps, hasOmpHere == nil else { return }
		hasOmpHere = PipeLink.Command.here(path: await ShellEnvironment.path()) != nil
	}

	/// Which computers there are, in their order.
	private func remember() {
		guard keeps else { return }
		UserDefaults.standard.set(try? JSONEncoder().encode(computers.map(\.place)), forKey: Self.key)
	}
}
