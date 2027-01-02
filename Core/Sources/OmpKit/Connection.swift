import Foundation
import Synchronization
import Network
import OmpRpc

/// What carries the hub's frames: one JSON text each way, whichever way the computer is reached.
public protocol Link: Sendable {
	/// Makes it ready for the hub's frames: the greeting and proof of a paired PC, the start of a process.
	func open() async throws
	func send(_ json: Data) async throws
	func receive() async throws -> Data
	/// Whether the other end still answers in time. A late answer closes nothing: whether the link goes is the
	/// connection's call, as a slow line answers late too.
	func answers(within seconds: Double) async -> Bool
	func close()
	/// Its other end answered once it was reached (a PC's greeting), before it is opened. One that answers only once
	/// opened (a process that says it is ready) is opened beside the live link before that one is let go.
	var answersWhenReached: Bool { get }
}

extension Link {
	public var answersWhenReached: Bool { false }
}

/// A link reached beside the live one, and whether it was opened already.
private struct Spare: Sendable {
	let link: any Link
	let isOpen: Bool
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
		/// The same for the same computer and user, whatever name it is reached by: what the app keeps of its files is
		/// kept by it.
		public var machine: String?
	}

	public enum Event: Sendable {
		case state(State)
		/// The live link does not answer (true), or did just now (false). It is kept meanwhile: a slow line goes on.
		case silent(Bool)
		case ready(Ready)
		/// Why the last try failed, in words for the user.
		case problem(String)
		case sessions(SessionListChange)
		case terminals(TerminalListChange)
		/// A step of adding an account.
		case signIn(SignInFrame)
		case screen(ScreenStep)
		/// A frame of an open session, as the hub carries it: the shared core reads it.
		case message(pid: Int, Data)
		/// The session ended, or could not be opened.
		case closed(pid: Int)
		/// The answer to a request that is state, such as a follow's snapshot: applied where the events are handled,
		/// after every frame that came before it and before every one after it.
		case answered(Answered)
		/// A file or folder the app watches changed, or is gone.
		case changed(FileChange)
	}

	/// An answer to apply in its place among the events, and the request that waits until it is applied.
	public final class Answered: Sendable {
		private let apply: @MainActor @Sendable () -> Void
		private let waiting: Mutex<CheckedContinuation<Void, any Error>?>

		init(_ apply: @escaping @MainActor @Sendable () -> Void, for waiting: CheckedContinuation<Void, any Error>? = nil) {
			self.apply = apply
			self.waiting = Mutex(waiting)
		}

		@MainActor public func callAsFunction() {
			apply()
			waiting.withLock { $0.take() }?.resume()
		}

		/// Nobody handles the events any more: the request has no answer.
		deinit { waiting.withLock { $0.take() }?.resume(throwing: LinkError.disconnected) }
	}

	public nonisolated let events: AsyncStream<Event>
	private let emit: AsyncStream<Event>.Continuation
	/// Makes a try, given the tries in a row that got no greeting before it, and until when it may be greeted, whatever it
	/// has to do first.
	private let opening: @Sendable (_ misses: Int, _ end: ContinuousClock.Instant) async throws -> any Link
	/// After each of these in turn without a greeting, one more try starts beside the ones before; after the last one
	/// again and again. None: one try at a time.
	private let racing: [Duration]
	/// How long the greeting of a try may take, on a line whose usual time is not known.
	private let patience: Duration
	private let watches: Watch
	private var link: (any Link)?
	/// Since when the link is live.
	private var live = ContinuousClock.now
	/// The connection being made: its tries, and since when.
	private var attempt: (reaching: Task<Spare, any Error>, since: ContinuousClock.Instant)?
	/// A connection reached beside a check of the live one: taken at once if that one does not answer.
	private var spare: Task<Spare, any Error>?
	/// Tries in a row that got no greeting (`NetworkPath`).
	private var misses = 0
	/// How long the last try that was greeted took, from its start: the line's own pace, which a second try beside a slow
	/// one waits for before it starts.
	private var greetedIn: Duration?
	/// Connections in a row that did not become live: the wait before the next one doubles with each.
	private var failures = 0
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
		/// A command the user waits for (a name, a stop): its session's channel stays open until it is answered.
		var holds = false
		var finish: @Sendable (Result<Data, any Error>) -> Void
	}
	private var waiting: [String: Waiting] = [:]
	/// Lists and reads that go on, by the id of their request: their frames go there as they come.
	private var streams: [String: AsyncThrowingStream<Data, any Error>.Continuation] = [:]
	/// The sessions this app opened, and whether each still is: the hub hears a session's commands only between its
	/// opening and its closing on this link, and drops all else unanswered. One closed since is asked nothing until it
	/// is opened again.
	private var channels: [Int: Bool] = [:]
	/// The sessions followed ahead of need: the PC sends what the user looks at first.
	private var ahead: Set<Int> = []
	/// Sessions let go while a command the user waits for was on its way: closed once it is answered.
	private var closingAfter: Set<Int> = []
	private var calls = 0
	private var running: Task<Void, Never>?
	private var pause: Task<Void, Never>?
	private var state: State?
	/// When the PC was last heard of.
	private var heard = ContinuousClock.now
	/// When the app last ran, as its watch tells every two seconds: longer ago, it was suspended.
	private var awake = ContinuousClock.now
	/// It was suspended since the last check.
	private var hasSlept = false
	/// The apps were told that the live link does not answer.
	private var isSilenceTold = false
	private var watching: Task<Void, Never>?

	/// One try at a time: a process, or a link of a test.
	public init(watching watches: Watch, opening: @escaping Opening) {
		self.init(watching: watches, racing: []) { _, _ in try await opening() }
	}

	init(watching watches: Watch, racing: [Duration], patience: Duration = .seconds(30), opening: @escaping @Sendable (_ misses: Int, _ end: ContinuousClock.Instant) async throws -> any Link) {
		self.watches = watches
		self.racing = racing
		self.patience = patience
		self.opening = opening
		(events, emit) = AsyncStream.makeStream()
	}

	/// A paired PC over its TLS WebSocket. A try whose greeting has not come after 1.2 s (about seven in ten that come
	/// at all come by then, over the relay) gets a second beside it, one whose has not after 3.5 s a third, and so on
	/// (`racing`): measured returns waited 1 s, 5 s and 10 s and more on a path that a new try finds working.
	public init(to pc: PairedPC, key: any DeviceKey, network: @escaping NetworkPath = { _ in .ephemeral }) {
		self.init(watching: [.route, .silence], racing: Self.racing) { misses, end in
			try await PairedLink.reach(pc, key: key, configuration: try await network(misses), until: end)
		}
	}

	/// How long after the one before it a try begins. A line that fell silent, as an airplane's, answers none of those begun
	/// meanwhile for a while after it is back: the next one is never more than some five seconds away, or the time the
	/// line takes to greet.
	static let racing: [Duration] = [.milliseconds(1200), .milliseconds(2300), .milliseconds(4500), .seconds(5)]

	/// When the tries of a round begin after its first, one `steps` after the other and the last of them again and again,
	/// on a line that greets in `paced`: each gets that time before the next one, since on a slow line a try beside
	/// another only costs.
	static func tries(each steps: [Duration], paced: Duration, within patience: Duration) -> [Duration] {
		guard let last = steps.last else { return [] }
		var (at, times) = (max(steps[0], paced * 1.5), [Duration]())
		while at < patience {
			times.append(at)
			at += max(times.count < steps.count ? steps[times.count] : last, paced)
		}
		return times
	}

	public func start() {
		guard running == nil else { return }
		(misses, awake, hasSlept) = (0, .now, false)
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
							// Not waited for: a check can take long, and the next way out may come before it ends.
							if let known, route != known, route.leadsOut { Task { await self.check(within: 3, isNewRoute: true) } }
							known = route
						}
					} onCancel: { paths.cancel() }
				}
			}
			group.addTask {
				// Apart from the checks, which can take long.
				while !Task.isCancelled {
					await self.runs()
					try? await Task.sleep(for: .seconds(2))
				}
			}
			if watches.contains(.silence) {
				group.addTask {
					while !Task.isCancelled {
						try? await Task.sleep(for: .seconds(2))
						// Over a relay, a packet after a pause was seen to take up to 5 seconds. A short silence is only asked
						// about; after a longer one another connection is reached beside it.
						guard await self.isInDoubt else { continue }
						let isSilent = await self.isSilent
						await self.check(within: isSilent ? 6 : 4, beside: isSilent)
					}
				}
			}
		}
	}

	private func runs() {
		if awake.duration(to: .now) > .seconds(6) { hasSlept = true }
		awake = .now
	}

	/// Nothing comes from the PC, or something was asked and no answer comes: what the PC tells by itself does not show
	/// that it still hears the phone.
	private var isInDoubt: Bool {
		link != nil && (heard.duration(to: .now) > .seconds(4) || waiting.values.contains { $0.since.duration(to: .now) > .seconds(3) })
	}

	private var isSilent: Bool { link != nil && heard.duration(to: .now) > .seconds(8) }

	/// Ends the connection, as when the app goes to the background.
	public func stop() {
		running?.cancel()
		running = nil
		watching?.cancel()
		watching = nil
		pause?.cancel()
		letGoOfSpare()
		drop()
		set(.offline)
	}

	/// The phone woke up or changed networks: find out now whether the connection still works. What failed before does
	/// not make the next try wait.
	/// - Parameters:
	///   - beside: another connection is reached while the live one is asked. Not for a request that is only slow while
	///     the PC still tells things: that would make a connection every two seconds of it.
	///   - isNewRoute: the phone's way out is another one now.
	public func check(within seconds: Double = 1.5, beside: Bool = true, isNewRoute: Bool = false) async {
		pause?.cancel()
		failures = 0
		runs()
		let isAnotherLine = isNewRoute || hasSlept
		hasSlept = false
		if isAnotherLine {
			// What was begun or measured before tells nothing of the line there is now.
			letGoOfSpare()
			greetedIn = nil
		}
		guard let link else {
			// One that began before the phone slept or on another network may never get further, and the misses were of that
			// time. Any other goes on: on a slow line it may be about to come through.
			if let attempt, isAnotherLine {
				misses = 0
				attempt.reaching.cancel()
			}
			return
		}
		// While the app runs, a silence ends long before this: it slept, and iOS took the connection away meanwhile.
		// Asking it first would only cost the time until no answer comes.
		if watches.contains(.silence), heard.duration(to: .now) > .seconds(60) {
			LinkLog.note("link check silent=\(LinkLog.ms(since: heard) / 1000)s")
			return link.close()
		}
		// Another connection is reached while the live one is asked (make before break). The live one goes only once
		// that one is greeted and the live one stayed silent all the while: a line that is only slow, or silent for some
		// seconds as on a plane, keeps its connection and all it carries. One not needed is closed before it proves
		// anything.
		let (start, checked) = (ContinuousClock.now, live)
		if beside, spare == nil { spare = Task { try await reachBeside() } }
		let reaching = spare
		let doubt = Task {
			do { try await Task.sleep(for: Self.unanswered) } catch { return }
			tellSilence(since: start)
		}
		let answers = await link.answers(within: seconds)
		doubt.cancel()
		LinkLog.note("link check ping=\(answers ? "ok" : "late") ms=\(LinkLog.ms(since: start))\(reaching == nil ? "" : answers ? " spare=closed" : " spare=kept")")
		if answers {
			hears(asked: true)
			if let reaching, spare == reaching { letGoOfSpare() }
			return
		}
		tellSilence(since: start)
		guard let reaching, spare == reaching else { return }
		guard (try? await reaching.value) != nil else {
			if spare == reaching { spare = nil }
			return
		}
		// Still the link that was asked, silent since it was asked.
		if self.link != nil, live == checked, heard < start, spare == reaching {
			LinkLog.note("link check replaced silent=\(LinkLog.ms(since: heard))ms")
			link.close()
		} else if spare == reaching {
			letGoOfSpare()
		}
	}

	/// An answer that takes longer than this is told of: what shows may be old by now.
	private static let unanswered = Duration.seconds(2.5)

	private func tellSilence(since asked: ContinuousClock.Instant) {
		guard link != nil, heard < asked, !isSilenceTold else { return }
		isSilenceTold = true
		emit.yield(.silent(true))
	}

	/// The PC told something, or answered (`asked`), which no frame tells of.
	private func hears(asked: Bool = false) {
		heard = .now
		guard isSilenceTold || asked else { return }
		isSilenceTold = false
		emit.yield(.silent(false))
	}

	private func letGoOfSpare() {
		guard let spare else { return }
		self.spare = nil
		spare.cancel()
		Task { try? await spare.value.link.close() }
	}

	private func run() async {
		while !Task.isCancelled {
			set(.connecting)
			let began = ContinuousClock.now
			do {
				try await connect()
				try await receive()
				// Only now has the PC let us in.
				failures = 0
				while !Task.isCancelled { try await receive() }
			} catch {
				if link != nil { LinkLog.note("link lost after=\(LinkLog.ms(since: live))ms") }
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
			// The first try again goes at once: a link that was live, or a check that found it dead, wants it back now. Where
			// nothing answers, as on an airplane's line that comes and goes, it is never longer than a few seconds from one
			// try to the next, and those that took their time have waited already. A PC that answers and lets nobody in, as
			// while this Mac is locked, is asked less often.
			let delay = failures < 2 ? 0 : min(0.25 * pow(2, Double(failures - 2)), misses > 0 ? 5 : 15)
			pause = Task { try? await Task.sleep(until: began + .seconds(delay)) }
			await pause?.value
		}
	}

	private func connect() async throws {
		let since = ContinuousClock.now
		// One reached beside a check of the link before is taken first.
		let reaching = spare ?? Task { Spare(link: try await reach(counting: true), isOpen: false) }
		spare = nil
		attempt = (reaching, since)
		defer {
			// After a stop, it may be that of the next start.
			if attempt?.since == since { attempt = nil }
		}
		let reached = try await withTaskCancellationHandler { try await reaching.value } onCancel: { reaching.cancel() }
		let link = reached.link
		// Let go meanwhile, as one over the network the phone left: nothing is proved over it.
		if reaching.isCancelled || Task.isCancelled {
			link.close()
			throw CancellationError()
		}
		misses = 0
		// The system waits a minute for a network that takes nothing any more.
		let limit = Task {
			try await Task.sleep(for: Self.openingLimit)
			link.close()
		}
		defer { limit.cancel() }
		do {
			if !reached.isOpen { try await withTaskCancellationHandler { try await link.open() } onCancel: { link.close() } }
			// The same while it proved itself.
			if reaching.isCancelled || Task.isCancelled { throw CancellationError() }
		} catch {
			link.close()
			throw error
		}
		// Only now can others send: the PC refuses a phone whose first message is not the proof. What follows the proof is
		// handled once it is accepted, so there is no need to wait for that.
		LinkLog.note("link proved ms=\(LinkLog.ms(since: since))")
		self.link = link
		(heard, live) = (.now, .now)
		set(.online)
	}

	/// A link beside the live one that shows its other end answers: greeted, or else opened, so that the live one is let go
	/// only for one that works.
	/// How long opening a link may take: the system would wait a minute for a network that takes nothing any more.
	private static let openingLimit = Duration.seconds(10)

	private func reachBeside() async throws -> Spare {
		let link = try await reach(counting: false)
		if link.answersWhenReached { return Spare(link: link, isOpen: false) }
		// As long as any opening may take: one that never says it is ready holds nothing up.
		let limit = Task {
			try await Task.sleep(for: Self.openingLimit)
			link.close()
		}
		defer { limit.cancel() }
		do {
			try await withTaskCancellationHandler { try await link.open() } onCancel: { link.close() }
		} catch {
			link.close()
			throw error
		}
		return Spare(link: link, isOpen: true)
	}

	/// The first try that reaches the computer. One with no greeting after each time of `racing` gets another beside it,
	/// over a way the app's network mends first (`NetworkPath`); the first greeted is kept, and the others are closed
	/// before they prove anything, since the PC lets a newer connection of this phone replace the older one.
	/// - Parameter counting: its tries count as misses when none is greeted. Those of a spare do not: one let go because
	///   the live link answered tells nothing of the way.
	private func reach(counting: Bool) async throws -> any Link {
		let (opening, before, start, paced) = (opening, misses, ContinuousClock.now, greetedIn)
		// Its greeting gets twice the line's usual time more than any line's 30 s: on a plane one in five connections took
		// 9 s before the first word of TLS, and those given up after 12 s began it all again. All tries end with the first
		// one's time, and others begin: waiting for the last one's left half a minute without a new one. One that is cut off
		// begins again at once, which costs its greeting once more; tries without an end piled up where nothing came.
		let patience = patience + (paced ?? .zero) * 2
		enum Try: Sendable {
			case greeted(any Link, number: Int)
			/// Nothing yet after a time of `racing`.
			case due
			case over
		}
		return try await withThrowingTaskGroup(of: Try.self) { group in
			func begin(_ number: Int) {
				LinkLog.note("link try n=\(number) misses=\(before + number)")
				group.addTask { .greeted(try await opening(before + number, start + patience), number: number) }
			}
			begin(0)
			for wait in Self.tries(each: racing, paced: paced ?? .zero, within: patience) {
				group.addTask {
					do { try await Task.sleep(until: start + wait) } catch { return .over }
					return .due
				}
			}
			var (started, trying) = (1, 1)
			var greeted: (any Link)?
			var failure: (any Error)?
			while let next = await group.nextResult() {
				switch next {
				case .success(.greeted(let link, let number)):
					trying -= 1
					guard greeted == nil, !Task.isCancelled else {
						link.close()
						continue
					}
					LinkLog.note("link hello try=\(number) ms=\(LinkLog.ms(since: start))")
					if number == 0 { greetedIn = start.duration(to: .now) }
					greeted = link
					group.cancelAll()
				case .success(.due) where greeted == nil && trying > 0:
					begin(started)
					(started, trying) = (started + 1, trying + 1)
				case .success: break
				case .failure(let error):
					trying -= 1
					// The PC's own word ends them all; otherwise the first reason is the one to tell.
					if case LinkError.refused = error {
						failure = error
						group.cancelAll()
					} else if failure == nil {
						failure = error
					}
					if trying == 0, greeted == nil { group.cancelAll() }
				}
			}
			// Given up, as for another route: what it missed tells nothing of the one after it.
			if Task.isCancelled {
				greeted?.close()
				throw CancellationError()
			}
			if counting { misses = greeted == nil ? before + started : 0 }
			guard let greeted else { throw failure ?? CancellationError() }
			return greeted
		}
	}

	private func set(_ next: State) {
		guard state != next else { return }
		state = next
		emit.yield(.state(next))
	}

	private func drop() {
		link?.close()
		link = nil
		isSilenceTold = false
		channels = channels.mapValues { _ in false }
		closingAfter = []
		let unanswered = waiting.values
		waiting = [:]
		for request in unanswered { request.finish(.failure(LinkError.disconnected)) }
		let cut = streams.values
		streams = [:]
		for stream in cut { stream.finish(throwing: LinkError.disconnected) }
	}

	/// Asks for a list or a file, whose frames come in pieces under the request's id: each as it comes, the last one
	/// last. The computer sends them at the pace of the line, beside all else. Who reads them gives them up by letting
	/// them go, as a task that ends or is cancelled does: the computer sends no more then, nor does the app keep any.
	public func pieces(_ request: HubRequest) -> Pieces {
		calls += 1
		let id = "c\(calls)"
		let (frames, stream) = AsyncThrowingStream.makeStream(of: Data.self)
		let pieces = Pieces(frames) { [weak self] in Task { await self?.stop(reading: id) } }
		guard let link else {
			stream.finish(throwing: LinkError.disconnected)
			return pieces
		}
		streams[id] = stream
		let frame = Numbered(id: id, command: request)
		Task {
			do { try await link.send(JSONEncoder().encode(frame)) } catch { streams.removeValue(forKey: id)?.finish(throwing: LinkError.disconnected) }
		}
		return pieces
	}

	/// Gives up a list or read: nothing more of it comes, and the computer sends no more.
	private func stop(reading id: String) async {
		guard let stream = streams.removeValue(forKey: id) else { return }
		stream.finish()
		_ = try? await ask(.stop(reading: id))
	}

	/// The frames of a list or read on their way. Let go, it gives them up: the computer sends no more of them.
	public final class Pieces: AsyncSequence, Sendable {
		public typealias Element = Data
		private let frames: AsyncThrowingStream<Data, any Error>
		private let stop: @Sendable () -> Void

		init(_ frames: AsyncThrowingStream<Data, any Error>, stop: @escaping @Sendable () -> Void) { (self.frames, self.stop) = (frames, stop) }

		deinit { stop() }

		/// Holds them while they are read.
		public struct Iterator: AsyncIteratorProtocol {
			let pieces: Pieces
			var frames: AsyncThrowingStream<Data, any Error>.Iterator
			public mutating func next() async throws -> Data? { try await frames.next() }
		}

		public func makeAsyncIterator() -> Iterator { Iterator(pieces: self, frames: frames.makeAsyncIterator()) }
	}

	// MARK: Requests

	/// Runs an RPC command in an open session.
	/// - Parameter opens: opens the session first.
	/// Runs an RPC command the user waits for in a session: its channel stays open until the answer came.
	/// - Parameter opens: opens the session first.
	public func call<Command: WireCommand>(_ command: Command, in pid: Int, opens: Bool = false) async throws -> Command.Response {
		try Self.answer(of: Command.self, in: try await request(of: pid, opens: opens, holds: true) { SessionFrame(s: pid, f: Numbered(id: $0, command: command)) })
	}

	/// Runs an RPC command whose answer is state of the session, such as a follow: `apply` gets it in its place among
	/// the session's frames, where the events are handled, so that it undoes nothing that came after it.
	public func call<Command: WireCommand>(
		_ command: Command, in pid: Int, opens: Bool = false, applying apply: @escaping @MainActor @Sendable (Command.Response) -> Void
	) async throws {
		try await inOrder(apply, decoding: { try Self.answer(of: Command.self, in: $0) }) { finish in
			send(of: pid, opens: opens, { SessionFrame(s: pid, f: Numbered(id: $0, command: command)) }, finish: finish)
		}
	}

	/// Runs a command the shared core made (its JSON, without an id) in an open session: `answer` gets the hub's message
	/// with the session's answer in its place among the events, which the core reads, or why there is none.
	/// - Parameter opens: opens the session first.
	public func call(_ command: Data, in pid: Int, opens: Bool, answer: @escaping @MainActor @Sendable (Result<Data, any Error>) -> Void) {
		let emit = emit
		let failed: @Sendable (any Error) -> Void = { error in Task { @MainActor in answer(.failure(error)) } }
		let json: JSONValue
		do { json = try JSONDecoder().decode(JSONValue.self, from: command) } catch {
			failed(error)
			return
		}
		send(of: pid, opens: opens, { SessionFrame(s: pid, f: Numbered(id: $0, command: json)) }) { result in
			switch result {
			case .success(let message): emit.yield(.answered(Answered { answer(.success(message)) }))
			case .failure(let error): failed(error)
			}
		}
	}

	public func ask<Response: Decodable & Sendable>(_ request: HubRequest, for _: Response.Type = NoData.self) async throws -> Response {
		try Self.answer(of: Response.self, in: try await self.request { Numbered(id: $0, command: request) })
	}

	/// Asks the computer for state that frames change later, such as the terminals: `apply` gets the answer in its place
	/// among the frames.
	public func ask<Response: Decodable & Sendable>(
		_ request: HubRequest, for _: Response.Type, applying apply: @escaping @MainActor @Sendable (Response) -> Void
	) async throws {
		try await inOrder(apply, decoding: { try Self.answer(of: Response.self, in: $0) }) { finish in
			send(of: nil, opens: false, { Numbered(id: $0, command: request) }, finish: finish)
		}
	}

	/// What a session answered a command.
	private static func answer<Command: WireCommand>(of _: Command.Type, in data: Data) throws -> Command.Response {
		let answer = try JSONDecoder().decode(SessionAnswer<Command.Response>.self, from: data).f
		guard answer.success == true else { throw LinkError.refused(answer.error ?? "\(Command.name) failed") }
		if let result = answer.data { return result }
		// Success without data stands for an empty answer, or for none.
		for empty in ["{}", "null"] {
			if let result = try? JSONDecoder().decode(Command.Response.self, from: Data(empty.utf8)) { return result }
		}
		throw LinkError.protocolMismatch
	}

	/// What the computer itself answered a request.
	private static func answer<Response: Decodable>(of _: Response.Type, in data: Data) throws -> Response {
		let answer = try JSONDecoder().decode(Answer<Response>.self, from: data)
		if let error = answer.error { throw LinkError.refused(error) }
		guard let result = answer.data else { throw LinkError.protocolMismatch }
		return result
	}

	/// Sends a request whose answer goes into the events in its place, as they are received, and returns once it was
	/// applied there. A refusal or a lost connection has nothing to apply, and ends the wait at once.
	private func inOrder<Response: Sendable>(
		_ apply: @escaping @MainActor @Sendable (Response) -> Void, decoding decode: @escaping @Sendable (Data) throws -> Response,
		_ send: (@escaping @Sendable (Result<Data, any Error>) -> Void) -> Void
	) async throws {
		let emit = emit
		try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<Void, any Error>) in
			send { result in
				switch result.flatMap({ data in Result { try decode(data) } }) {
				case .success(let response): emit.yield(.answered(Answered({ apply(response) }, for: waiting)))
				case .failure(let error): waiting.resume(throwing: error)
				}
			}
		}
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

	/// The session is followed ahead of need, or looked at now. Of one open already the computer hears it at once.
	public func follows(_ pid: Int, ahead isAhead: Bool) async {
		guard isAhead != ahead.contains(pid) else { return }
		if isAhead { ahead.insert(pid) } else { ahead.remove(pid) }
		if channels[pid] == true { try? await send(HubRequest(op: "open", pid: pid, later: isAhead ? true : nil)) }
	}

	public func close(_ pid: Int) async {
		// A command the user waits for is answered first; what else was asked has nobody to answer it.
		if waiting.values.contains(where: { $0.pid == pid && $0.holds }) {
			closingAfter.insert(pid)
			for (id, request) in waiting where request.pid == pid && !request.holds { answer(id, .failure(LinkError.disconnected)) }
			return
		}
		closingAfter.remove(pid)
		channels[pid] = false
		ahead.remove(pid)
		settle(pid)
		try? await door("close", pid)
	}

	/// Nobody is there any more to answer what the session was asked.
	private func settle(_ pid: Int, because reason: LinkError = .disconnected) {
		for id in waiting.filter({ $0.value.pid == pid }).keys { answer(id, .failure(reason)) }
	}


	private func door(_ op: String, _ pid: Int) async throws {
		try await send(HubRequest(op: op, pid: pid))
	}

	private func request(
		of pid: Int? = nil, opens: Bool = false, holds: Bool = false, _ message: (String) -> some Encodable & Sendable
	) async throws -> Data {
		guard link != nil else { throw LinkError.disconnected }
		return try await withCheckedThrowingContinuation { continuation in
			send(of: pid, opens: opens, holds: holds, message) { continuation.resume(with: $0) }
		}
	}

	/// Sends a request; `finish` gets its answer, or why there is none.
	private func send(
		of pid: Int?, opens: Bool, holds: Bool = false, _ message: (String) -> some Encodable & Sendable,
		finish: @escaping @Sendable (Result<Data, any Error>) -> Void
	) {
		guard let link else { return finish(.failure(LinkError.disconnected)) }
		if let pid {
			if opens {
				channels[pid] = true
				closingAfter.remove(pid)
			} else if channels[pid] == false { return finish(.failure(LinkError.closed)) }
		}
		calls += 1
		let id = "c\(calls)"
		let frame = message(id)
		waiting[id] = Waiting(pid: pid, holds: holds, finish: finish)
		Task {
			do {
				// Nobody waits for it any more once the session was closed.
				if opens, waiting[id] != nil {
					let later = pid.map { ahead.contains($0) } == true ? true : nil
					try await link.send(JSONEncoder().encode(HubRequest(op: "open", pid: pid, later: later)))
				}
				if waiting[id] != nil { try await link.send(JSONEncoder().encode(frame)) }
			} catch { answer(id, .failure(LinkError.disconnected)) }
		}
	}

	private func answer(_ id: String, _ result: Result<Data, any Error>) {
		guard let request = waiting.removeValue(forKey: id) else { return }
		request.finish(result)
		// The last command that held a session let go meanwhile: it closes now.
		if let pid = request.pid, closingAfter.contains(pid), !waiting.values.contains(where: { $0.pid == pid && $0.holds }) {
			// Unless it was opened again before this runs.
			Task { if closingAfter.contains(pid) { await close(pid) } }
		}
	}

	// MARK: Frames

	private func receive() async throws {
		guard let link else { throw LinkError.disconnected }
		let data = try await link.receive()
		hears()
		let head = try JSONDecoder().decode(Head.self, from: data)
		if let pid = head.s {
			if head.f?.type == "response" {
				if let id = head.f?.id { answer(id, .success(data)) }
			} else {
				emit.yield(.message(pid: pid, data))
			}
			return
		}
		if head.t == nil, head.n != nil {
			emit.yield(.screen(try JSONDecoder().decode(ScreenStep.self, from: data)))
			return
		}
		switch head.t {
		case "ready":
			emit.yield(.ready(try JSONDecoder().decode(Ready.self, from: data)))
			// The computer paces what it sends by the pongs: a word never waits behind a file or a page. A hub of the paired
			// transport pings by itself, and takes this for nothing.
			try? await link.send(JSONEncoder().encode(Pong(n: 0)))
		case "ping": if let n = head.n { try? await link.send(JSONEncoder().encode(Pong(n: n))) }
		case "read", "list":
			guard let id = head.id, let stream = streams[id] else { break }
			stream.yield(data)
			let piece = try JSONDecoder().decode(Piece.self, from: data)
			if piece.end == true || piece.error != nil || (head.t == "list" && piece.more != true) {
				streams.removeValue(forKey: id)?.finish()
			}
		case "changed": emit.yield(.changed(try JSONDecoder().decode(FileChange.self, from: data)))
		case "sessions": emit.yield(.sessions(try JSONDecoder().decode(SessionListChange.self, from: data)))
		case "terminals": emit.yield(.terminals(try JSONDecoder().decode(TerminalListChange.self, from: data)))
		case "signIn": emit.yield(.signIn(try JSONDecoder().decode(SignInFrame.self, from: data)))
		case "result": if let id = head.id { answer(id, .success(data)) }
		case "closed":
			guard let pid = head.pid else { break }
			channels[pid] = false
			settle(pid, because: .closed)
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
		/// The number of a step of a screen, or of a ping. Its view `v` is a name, where the `v` of `ready` is a version.
		var n: Int?
	}

	/// A piece of a list or read: the last one, one of more to come, or why it failed. Read for those alone: the `end` of
	/// a screen is a word, and a frame that cannot be read ends the link.
	private struct Piece: Decodable {
		var end: Bool?
		var more: Bool?
		var error: String?
	}

	/// The answer to a ping of the computer.
	private struct Pong: Encodable, Sendable {
		var op = "pong"
		var n: Int
	}

	/// `success` is there on a session's answers only.
	private struct Answer<Response: Decodable>: Decodable {
		var success: Bool?
		var error: String?
		var data: Response?
	}

	private struct SessionAnswer<Response: Decodable>: Decodable { var f: Answer<Response> }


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
