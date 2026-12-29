import Foundation
import Network
import OmpRpc

/// The one connection to the PC. It connects by itself, again after every loss, and carries the session list and all
/// open sessions.
public actor Connection {
	public enum State: Hashable, Sendable {
		case connecting
		case online
		/// Tries again by itself.
		case offline
		/// The PC does not know this phone any more.
		case refused(String)
	}

	public enum Event: Sendable {
		case state(State)
		case sessions(SessionListChange)
		case frame(pid: Int, Wire.RpcNotification)
		/// The session ended, or could not be opened.
		case closed(pid: Int)
	}

	public nonisolated let events: AsyncStream<Event>
	private let emit: AsyncStream<Event>.Continuation
	private let pc: PairedPC
	private let key: any DeviceKey
	private let network: NetworkPath
	private var socket: Socket?
	/// The connection that is being made.
	private var attempt: (socket: Socket, since: ContinuousClock.Instant)?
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

	public init(to pc: PairedPC, key: any DeviceKey, network: @escaping NetworkPath = { .ephemeral }) {
		self.pc = pc
		self.key = key
		self.network = network
		(events, emit) = AsyncStream.makeStream()
	}

	public func start() {
		guard running == nil else { return }
		running = Task { await run() }
		watching = Task { await watch() }
	}

	/// The network under the app can go away without a word: the tunnel stays, and nothing comes through it. So a silent
	/// PC is asked whether it is there, at once when the phone changes networks.
	private func watch() async {
		await withTaskGroup(of: Void.self) { group in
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
			group.addTask {
				while !Task.isCancelled {
					try? await Task.sleep(for: .seconds(2))
					// Over a relay, a packet after a pause was seen to take up to 5 seconds.
					if await self.isInDoubt { await self.check(within: 6) }
				}
			}
		}
	}

	/// Nothing comes from the PC, or something was asked and no answer comes: what the PC tells by itself does not show
	/// that it still hears the phone.
	private var isInDoubt: Bool {
		socket != nil && (heard.duration(to: .now) > .seconds(8) || waiting.values.contains { $0.since.duration(to: .now) > .seconds(3) })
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
		guard let socket else {
			// One that began before the phone slept or on another network may never get further.
			if let attempt, attempt.since.duration(to: .now) > .seconds(3) { attempt.socket.close() }
			return
		}
		if await socket.answers(within: seconds) { heard = .now }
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
				// Stopped: the socket may already be that of the next start.
				if Task.isCancelled { return }
				drop()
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
		let configuration = try await network()
		try Task.checkCancellation()
		let socket = try Socket(pc.endpoint, configuration: configuration)
		let since = ContinuousClock.now
		attempt = (socket, since)
		// The system waits a minute for a network that takes nothing any more.
		let limit = Task {
			try await Task.sleep(for: .seconds(10))
			socket.close()
		}
		defer {
			limit.cancel()
			// After a stop, it may be that of the next start.
			if attempt?.since == since { attempt = nil }
		}
		do {
			try await withTaskCancellationHandler {
				guard let nonce = try await Greeting.first(from: socket).nonce else { throw LinkError.protocolMismatch }
				try await socket.send(Proof(pc, key: key, nonce: nonce))
			} onCancel: { socket.close() }
			try Task.checkCancellation()
		} catch {
			socket.close()
			throw error
		}
		// Only now can others send: the PC refuses a phone whose first message is not the proof. What follows the proof is
		// handled once it is accepted, so there is no need to wait for that.
		self.socket = socket
		heard = .now
		set(.online)
	}

	private func set(_ next: State) {
		guard state != next else { return }
		state = next
		emit.yield(.state(next))
	}

	private func drop() {
		socket?.close()
		socket = nil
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
		guard let socket else { throw LinkError.disconnected }
		try await socket.send(SessionFrame(s: pid, f: frame))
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
		guard let socket else { throw LinkError.disconnected }
		try await socket.send(HubRequest(op: op, pid: pid))
	}

	private func request(of pid: Int? = nil, opens: Bool = false, _ message: (String) -> some Encodable & Sendable) async throws -> Data {
		guard let socket else { throw LinkError.disconnected }
		calls += 1
		let id = "c\(calls)"
		let frame = message(id)
		return try await withCheckedThrowingContinuation { continuation in
			waiting[id] = Waiting(pid: pid) { continuation.resume(with: $0) }
			Task {
				do {
					// Nobody waits for it any more once the session was closed.
					if opens, waiting[id] != nil { try await socket.send(HubRequest(op: "open", pid: pid)) }
					if waiting[id] != nil { try await socket.send(frame) }
				} catch { answer(id, .failure(LinkError.disconnected)) }
			}
		}
	}

	private func answer(_ id: String, _ result: Result<Data, any Error>) {
		waiting.removeValue(forKey: id)?.finish(result)
	}

	// MARK: Frames

	private func receive() async throws {
		guard let socket else { throw LinkError.disconnected }
		let data = try await socket.receive()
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
		switch head.t {
		case "sessions": emit.yield(.sessions(try JSONDecoder().decode(SessionListChange.self, from: data)))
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
