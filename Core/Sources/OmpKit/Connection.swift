import Foundation
import Network
import OmpRpc

/// What carries the hub's frames: one JSON text each way, whichever way the computer is reached.
public protocol Link: Sendable {
	/// Makes it ready for the hub's frames: the greeting and proof of a paired PC, the start of a process.
	func open() async throws
	func send(_ json: Data) async throws
	func receive() async throws -> Data
	/// Whether the other end still answers in time. One that does not is closed.
	func answers(within seconds: Double) async -> Bool
	func close()
}

/// Makes a link that is not open yet. Asked before every connection, since a network can need work first.
public typealias Opening = @Sendable () async throws -> any Link

/// The one connection to a computer. It connects by itself, again after every loss, and carries the session list, the
/// terminals and all open sessions and screens.
public actor Connection {
	public enum State: Hashable, Sendable {
		case connecting
		case online
		/// Tries again by itself.
		case offline
		/// The PC does not know this phone any more, or the computer cannot be reached until the user does something.
		case refused(String)
	}

	/// What gives a link that stays silent reason for doubt.
	public struct Watch: OptionSet, Sendable {
		public let rawValue: Int
		public init(rawValue: Int) { self.rawValue = rawValue }
		/// The way out of this device changed.
		public static let route = Watch(rawValue: 1)
		/// Nothing came for a while, or an answer is late.
		public static let silence = Watch(rawValue: 2)
	}

	/// The first frame of the hub: its name, and what it can do beyond sessions.
	public struct Ready: Decodable, Hashable, Sendable {
		public var name: String?
		public var features: [String]?
		/// The user's home folder on that computer.
		public var home: String?
	}

	public enum Event: Sendable {
		case state(State)
		case ready(Ready)
		/// Why the last try failed, in words for the user.
		case problem(String)
		case sessions(SessionListChange)
		case terminals(TerminalListChange)
		case screen(ScreenStep)
		case frame(pid: Int, Wire.RpcNotification)
		/// The session ended, or could not be opened.
		case closed(pid: Int)
	}

	public nonisolated let events: AsyncStream<Event>
	private let emit: AsyncStream<Event>.Continuation
	private let opening: Opening
	private let watches: Watch
	private var link: (any Link)?
	/// The connection that is being made.
	private var attempt: (link: any Link, since: ContinuousClock.Instant)?
	/// The way out of the phone: the interface it uses first, and the routers behind it.
	private struct Route: Equatable {
		let leadsOut: Bool
		private let interface: String?
		private let routers: [NWEndpoint]

		init(_ path: NWPath) {
			leadsOut = path.status == .satisfied
			interface = path.availableInterfaces.first?.name
			routers = path.gateways
		}
	}

	private struct Waiting {
		/// The session that was asked; nil for the PC itself.
		var pid: Int?
		let since = ContinuousClock.now
		var finish: @Sendable (Result<Data, any Error>) -> Void
	}
	private var waiting: [String: Waiting] = [:]
	private var calls = 0
	private var running: Task<Void, Never>?
	private var pause: Task<Void, Never>?
	private var state: State?
	/// When the PC was last heard of.
	private var heard = ContinuousClock.now
	private var watching: Task<Void, Never>?

	public init(watching watches: Watch, opening: @escaping Opening) {
		self.watches = watches
		self.opening = opening
		(events, emit) = AsyncStream.makeStream()
	}

	/// A paired PC over its TLS WebSocket.
	public init(to pc: PairedPC, key: any DeviceKey, network: @escaping NetworkPath = { .ephemeral }) {
		self.init(watching: [.route, .silence]) { PairedLink(pc: pc, key: key, socket: try Socket(pc.endpoint, configuration: try await network())) }
	}

	public func start() {
		guard running == nil else { return }
		running = Task { await run() }
		if !watches.isEmpty { watching = Task { await watch() } }
	}

	/// The network under the app can go away without a word: the tunnel stays, and nothing comes through it. So a silent
	/// PC is asked whether it is there, at once when the phone changes networks.
	private func watch() async {
		let watches = watches
		await withTaskGroup(of: Void.self) { group in
			if watches.contains(.route) {
				group.addTask {
					// A monitor that was stopped tells nothing more, so each start has its own.
					let paths = NWPathMonitor()
					await withTaskCancellationHandler {
						// iOS tells of every change, such as of the signal, about every three seconds. Only another way out of the
						// phone, or one after none, can have ended a connection without a word.
						var known: Route?
						for await path in paths {
							let route = Route(path)
							if let known, route != known, route.leadsOut { await self.check(within: 3) }
							known = route
						}
					} onCancel: { paths.cancel() }
				}
			}
			if watches.contains(.silence) {
				group.addTask {
					while !Task.isCancelled {
						try? await Task.sleep(for: .seconds(2))
						// Over a relay, a packet after a pause was seen to take up to 5 seconds.
						if await self.isInDoubt { await self.check(within: 6) }
					}
				}
			}
		}
	}

	/// Nothing comes from the PC, or something was asked and no answer comes: what the PC tells by itself does not show
	/// that it still hears the phone.
	private var isInDoubt: Bool {
		link != nil && (heard.duration(to: .now) > .seconds(8) || waiting.values.contains { $0.since.duration(to: .now) > .seconds(3) })
	}

	/// Ends the connection, as when the app goes to the background.
	public func stop() {
		running?.cancel()
		running = nil
		watching?.cancel()
		watching = nil
		pause?.cancel()
		drop()
		set(.offline)
	}

	/// The phone woke up or changed networks: find out now whether the connection still works.
	public func check(within seconds: Double = 1.5) async {
		pause?.cancel()
		guard let link else {
			// One that began before the phone slept or on another network may never get further.
			if let attempt, attempt.since.duration(to: .now) > .seconds(3) { attempt.link.close() }
			return
		}
		// While the app runs, a silence ends long before this: it slept, and iOS took the connection away meanwhile.
		// Asking it first would only cost the time until no answer comes.
		if watches.contains(.silence), heard.duration(to: .now) > .seconds(60) { return link.close() }
		if await link.answers(within: seconds) { heard = .now }
	}

	private func run() async {
		var failures = 0
		while !Task.isCancelled {
			set(.connecting)
			do {
				try await connect()
				try await receive()
				// Only now has the PC let us in: one that hangs up at once is not asked again right away.
				failures = 0
				while !Task.isCancelled { try await receive() }
			} catch {
				// Stopped: the link may already be that of the next start.
				if Task.isCancelled { return }
				drop()
				if let reason = (error as? LocalizedError)?.errorDescription { emit.yield(.problem(reason)) }
				if case LinkError.refused(let message) = error {
					set(.refused(message))
					running = nil
					watching?.cancel()
					watching = nil
					return
				}
			}
			if Task.isCancelled { return }
			set(.offline)
			failures += 1
			let delay = min(0.25 * pow(2, Double(failures - 1)), 15)
			pause = Task { try? await Task.sleep(for: .seconds(delay)) }
			await pause?.value
		}
	}

	private func connect() async throws {
		let link = try await opening()
		if Task.isCancelled {
			link.close()
			throw CancellationError()
		}
		let since = ContinuousClock.now
		attempt = (link, since)
		// The system waits a minute for a network that takes nothing any more.
		let limit = Task {
			try await Task.sleep(for: .seconds(10))
			link.close()
		}
		defer {
			limit.cancel()
			// After a stop, it may be that of the next start.
			if attempt?.since == since { attempt = nil }
		}
		do {
			try await withTaskCancellationHandler { try await link.open() } onCancel: { link.close() }
			try Task.checkCancellation()
		} catch {
			link.close()
			throw error
		}
		// Only now can others send: the PC refuses a phone whose first message is not the proof. What follows the proof is
		// handled once it is accepted, so there is no need to wait for that.
		self.link = link
		heard = .now
		set(.online)
	}

	private func set(_ next: State) {
		guard state != next else { return }
		state = next
		emit.yield(.state(next))
	}

	private func drop() {
		link?.close()
		link = nil
		let unanswered = waiting.values
		waiting = [:]
		for request in unanswered { request.finish(.failure(LinkError.disconnected)) }
	}

	// MARK: Requests

	/// Runs an RPC command in an open session.
	/// - Parameter opens: opens the session first.
	public func call<Command: WireCommand>(_ command: Command, in pid: Int, opens: Bool = false) async throws -> Command.Response {
		let data = try await request(of: pid, opens: opens) { SessionFrame(s: pid, f: Numbered(id: $0, command: command)) }
		let answer = try JSONDecoder().decode(SessionAnswer<Command.Response>.self, from: data).f
		guard answer.success == true else { throw LinkError.refused(answer.error ?? "\(Command.name) failed") }
		if let result = answer.data { return result }
		// Success without data stands for an empty answer, or for none.
		for empty in ["{}", "null"] {
			if let result = try? JSONDecoder().decode(Command.Response.self, from: Data(empty.utf8)) { return result }
		}
		throw LinkError.protocolMismatch
	}

	public func ask<Response: Decodable & Sendable>(_ request: HubRequest, for _: Response.Type = NoData.self) async throws -> Response {
		let data = try await self.request { Numbered(id: $0, command: request) }
		let answer = try JSONDecoder().decode(Answer<Response>.self, from: data)
		if let error = answer.error { throw LinkError.refused(error) }
		guard let result = answer.data else { throw LinkError.protocolMismatch }
		return result
	}

	/// Sends a frame that has no answer, such as the reply to a question.
	public func send(_ frame: JSONValue, to pid: Int) async throws {
		try await send(SessionFrame(s: pid, f: frame))
	}

	/// Sends a frame to the hub that has no answer, such as what is typed into a screen.
	public func send(_ frame: some Encodable & Sendable) async throws {
		guard let link else { throw LinkError.disconnected }
		try await link.send(JSONEncoder().encode(frame))
	}

	public func close(_ pid: Int) async {
		settle(pid)
		try? await door("close", pid)
	}

	/// Nobody is there any more to answer what the session was asked.
	private func settle(_ pid: Int) {
		for id in waiting.filter({ $0.value.pid == pid }).keys { answer(id, .failure(LinkError.disconnected)) }
	}

	private func door(_ op: String, _ pid: Int) async throws {
		try await send(HubRequest(op: op, pid: pid))
	}

	private func request(of pid: Int? = nil, opens: Bool = false, _ message: (String) -> some Encodable & Sendable) async throws -> Data {
		guard let link else { throw LinkError.disconnected }
		calls += 1
		let id = "c\(calls)"
		let frame = message(id)
		return try await withCheckedThrowingContinuation { continuation in
			waiting[id] = Waiting(pid: pid) { continuation.resume(with: $0) }
			Task {
				do {
					// Nobody waits for it any more once the session was closed.
					if opens, waiting[id] != nil { try await link.send(JSONEncoder().encode(HubRequest(op: "open", pid: pid))) }
					if waiting[id] != nil { try await link.send(JSONEncoder().encode(frame)) }
				} catch { answer(id, .failure(LinkError.disconnected)) }
			}
		}
	}

	private func answer(_ id: String, _ result: Result<Data, any Error>) {
		waiting.removeValue(forKey: id)?.finish(result)
	}

	// MARK: Frames

	private func receive() async throws {
		guard let link else { throw LinkError.disconnected }
		let data = try await link.receive()
		heard = .now
		let head = try JSONDecoder().decode(Head.self, from: data)
		if let pid = head.s {
			if head.f?.type == "response" {
				if let id = head.f?.id { answer(id, .success(data)) }
			} else {
				emit.yield(.frame(pid: pid, try JSONDecoder().decode(IncomingFrame.self, from: data).f))
			}
			return
		}
		if head.t == nil, head.n != nil {
			emit.yield(.screen(try JSONDecoder().decode(ScreenStep.self, from: data)))
			return
		}
		switch head.t {
		case "ready": emit.yield(.ready(try JSONDecoder().decode(Ready.self, from: data)))
		case "sessions": emit.yield(.sessions(try JSONDecoder().decode(SessionListChange.self, from: data)))
		case "terminals": emit.yield(.terminals(try JSONDecoder().decode(TerminalListChange.self, from: data)))
		case "result": if let id = head.id { answer(id, .success(data)) }
		case "closed":
			guard let pid = head.pid else { break }
			settle(pid)
			emit.yield(.closed(pid: pid))
		case "error": throw LinkError.refused(head.message ?? "The PC refused the connection.")
		default: break
		}
	}

	private struct Head: Decodable {
		struct Frame: Decodable {
			var type: String?
			var id: String?
		}
		var t: String?
		var s: Int?
		var f: Frame?
		var id: String?
		var pid: Int?
		var message: String?
		/// The number of a step of a screen. Its view `v` is a name, where the `v` of `ready` is a version.
		var n: Int?
	}

	/// `success` is there on a session's answers only.
	private struct Answer<Response: Decodable>: Decodable {
		var success: Bool?
		var error: String?
		var data: Response?
	}

	private struct SessionAnswer<Response: Decodable>: Decodable { var f: Answer<Response> }

	private struct IncomingFrame: Decodable { var f: Wire.RpcNotification }

	private struct SessionFrame<Frame: Encodable & Sendable>: Encodable, Sendable {
		var s: Int
		var f: Frame
	}

	/// A command together with the id its answer carries.
	private struct Numbered<Command: Encodable & Sendable>: Encodable, Sendable {
		enum Key: String, CodingKey { case id }
		var id: String
		var command: Command

		func encode(to encoder: any Encoder) throws {
			try command.encode(to: encoder)
			var object = encoder.container(keyedBy: Key.self)
			try object.encode(id, forKey: .id)
		}
	}
}
