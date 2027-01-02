import Foundation
import Observation
import OmoiCore
import OmpRpc

/// A computer and all its sessions and terminals, as the app shows them.
@MainActor @Observable
public final class Remote {
	/// What the computer calls itself, once it said so.
	public private(set) var name: String
	/// The paired PC behind it, when it is one.
	public let pc: PairedPC?
	public internal(set) var state = Connection.State.connecting
	/// How often the connection came up: what was asked for under one connection is known to have lasted while it is
	/// the same.
	public private(set) var connections = 0
	/// Why it could not be reached the last time it was tried.
	public internal(set) var problem: String?
	/// What its hub can do beyond sessions, such as `terminals`.
	public internal(set) var features: Set<String> = []
	/// The user's home folder there, once it said so.
	public internal(set) var home: String? {
		didSet { relist() }
	}
	/// The list is the PC's current one, not only what the phone last saw.
	public internal(set) var isCurrent = false { didSet { watchDelay() } }
	/// It takes longer than anyone should notice; until then there is nothing to say about it.
	public private(set) var isLate = false
	/// When the list was live last, also before the app was started anew.
	public private(set) var asOf: Date?
	/// When each conversation was live last, by its id: also of those read from their kept copies.
	@ObservationIgnored private var stopped: [String: Date] = [:]
	/// What `asOf` and `stopped` are kept as.
	struct AsOf: Codable {
		var list: Date?
		var sessions: [String: Date]
	}
	/// Since when the live connection gives no answer.
	private var silentSince: Date?
	/// When the computer told something last.
	@ObservationIgnored var heardAt = Date.now
	/// When each session was last looked at, by its id: epoch milliseconds.
	public private(set) var seen: [String: Double] {
		didSet { relist() }
	}
	/// The time of the answer read here last, by conversation: the computer lists it as unread until it heard so.
	private var read: [String: Double] = [:]
	/// Those this connection told the computer of.
	@ObservationIgnored private var heard: [String: Double] = [:]
	/// By conversation, the answer this app told the owner of; those from before it began need no telling.
	@ObservationIgnored private var told: [String: Double] = [:]
	@ObservationIgnored private let began = Date.now.timeIntervalSince1970 * 1000
	/// Replaced whole only through `show(_:)`, which keeps `list` with them.
	public private(set) var sessions: [HubSession] = [] {
		didSet {
			listing.sessions = try! JSONEncoder().encode(sessions)
			relist()
		}
	}
	/// What this computer lists, in the one order of every client, as the shared core makes it.
	public private(set) var listed: [Listed] = []
	/// What the shared core lists this computer from, kept as the list and terminals change; several computers are listed
	/// at once from theirs (`list(computers:)`).
	public private(set) var listing = Listing(sessions: Data("[]".utf8), terminals: Data("[]".utf8), home: nil, seen: nil)
	/// The themes of its terminal, once known.
	public private(set) var theme: SessionListChange.Theme?
	/// What is left of each account, as last asked.
	public internal(set) var usage: Usage? {
		didSet { usageLook = usage.flatMap { try? JSONEncoder().encode($0) }.flatMap { OmoiCore.usageLook(usage: $0) } }
	}
	/// The accounts as the apps show them, by the shared core's rules: providers in order and by name, the one in use,
	/// what is left of each, the foot of the list.
	public private(set) var usageLook: UsageLook?
	/// The providers an account can be added of, once asked.
	public internal(set) var providers: [Provider]?
	/// The steps of each account being added, by its sign-in, in their order.
	public internal(set) var signIns: [String: [SignInStep]] = [:]
	/// Its tmux windows, only while they are followed; in no order a view shows: the list's is the core's (`listed`).
	public private(set) var terminals: [Terminal] = []
	/// Asks for the terminals, now and after each new connection, once the computer can tell them.
	public var followsTerminals = false { didSet { askTerminals() } }
	var terminalList: [String: Terminal] = [:] {
		didSet {
			terminals = Array(terminalList.values)
			listing.terminals = try! JSONEncoder().encode(terminals)
			relist()
		}
	}
	/// The screens open now, by the name each view has on the wire.
	@ObservationIgnored var screens: [String: Screen] = [:]
	/// The last pictures of terminals closed lately, the newest last.
	@ObservationIgnored var pictures: [Screen.Picture] = []
	private var list: [Int: HubSession] = [:]
	var open: [Int: Session] = [:]
	/// How many sessions are followed at once, for whatever reason. The computer lets a client have eight open: one is left
	/// for a command to a session nobody follows; more such commands at a time make room for themselves.
	private static let mostAtOnce = 7
	/// How many of them stay followed, those on screen among them. Those shown last stay as they are now while others are
	/// looked at: opened again, each is there at once with what came meanwhile. On a phone each takes of its network and
	/// battery.
	#if os(iOS)
		@ObservationIgnored var mostFollowed = 4
	#else
		@ObservationIgnored var mostFollowed = mostAtOnce
	#endif
	/// Sessions let go lately, with all they hold, the newest last: one opened again shows at once as it was left, and is
	/// followed from there on, as after a break.
	@ObservationIgnored private var rested: [Session] = []
	/// The session that opens with its agents, when one is on its way there.
	@ObservationIgnored public var opensAgents: Int?
	#if DEBUG
		/// What a made-up PC answers.
		@ObservationIgnored public var demoAnswer: @MainActor (HubRequest) -> Data? = { _ in nil }
		/// The files of a made-up PC, by their paths: where each is, its bytes, or that it is a folder.
		@ObservationIgnored public var demoFile: (@MainActor (String) -> (path: String, data: Data?, isFolder: Bool)?)?
		/// The folders of a made-up PC.
		@ObservationIgnored public var demoFolder: (@MainActor (String) -> [FileEntry]?)?
		/// The pictures of an entry of a made-up PC, or of a file by its path.
		@ObservationIgnored public var demoPictures: (@MainActor (String) -> [Data]?)?
	#endif
	/// Where a session went on that was resumed in another process, and its conversation: only while no other
	/// conversation runs under the old number.
	@ObservationIgnored private var successors: [Int: (pid: Int, conversation: String)] = [:]
	@ObservationIgnored let connection: Connection
	/// Where the files read of this computer are kept: by the machine it says it is, else for this connection alone.
	@ObservationIgnored public private(set) var fileCache: FileCache
	/// Who watches the files and folders shown, each by its token.
	@ObservationIgnored var watchers: [UUID: FileWatcher] = [:]
	/// How often it was reached: a read that broke off tells by it whether the computer came back since it began.
	@ObservationIgnored var reaches = 0
	/// The name this device keeps what it knows of the computer under.
	@ObservationIgnored private let copyName: String
	@ObservationIgnored private let copy: LocalCopy
	/// The user's tmux keys as they were read last, by tmux server; under no name those of an earlier start, of whichever
	/// server. They stand in until they are read again.
	@ObservationIgnored private var tmuxKeys: [String?: Bindings] = [:]
	/// Something typed in a terminal was left before the connection came back, and was not sent.
	public struct TypingLost: Identifiable, Hashable, Sendable {
		public let id = UUID()
		public var pane: Terminal.Pane
	}

	/// What the user is told of it.
	public func sentence(_ lost: TypingLost) -> String {
		let title = terminals.first { $0.panes.contains { $0.id == lost.pane.id } }?.title ?? "a terminal"
		return "Not sent: what you typed in \(title) while \(name) was away."
	}

	public internal(set) var typingLost: TypingLost?
	/// How long the app took to come back, in seconds, the last times.
	public private(set) var returns: [Double]
	@ObservationIgnored private var startedAt: ContinuousClock.Instant?
	/// Since when this connection is live: what a return waits for is measured from here (`LinkLog`).
	@ObservationIgnored private var onlineAt = ContinuousClock.now
	@ObservationIgnored private var listening: Task<Void, Never>?
	@ObservationIgnored private var delay: Task<Void, Never>?
	@ObservationIgnored private var reporting: Task<Void, Never>?
	/// The sessions brought up to date right now, by their processes.
	@ObservationIgnored private var warmed: [Int: Session] = [:]
	/// The processes a command the user waits for runs in, each once for each command: none gives way before its answer.
	@ObservationIgnored private var commanded: [Int] = []
	/// The copies of conversations with something kept to send that no session sends yet. Each goes out once its
	/// session is in the list, whenever that is, whether it is warmed or not.
	@ObservationIgnored private var waiting: Set<String> = []
	/// What was written for sessions that did not know their conversation yet, before the app ended: drafts now.
	public private(set) var notes: [StartingNote]
	/// Each note's bytes, by its process: the core restores a draft from them.
	@ObservationIgnored private var noted: [Int64: Data] = [:]

	/// - Parameter copy: names what this device keeps of the computer.
	public init(name: String, copy id: String, connection: Connection, pc: PairedPC? = nil) {
		self.name = name
		self.pc = pc
		self.connection = connection
		copy = LocalCopy(id: id)
		copyName = id
		fileCache = FileCache(copy: id, machine: nil)
		seen = copy.seen()
		returns = copy.returns()
		tmuxKeys[nil] = copy.tmuxKeys()
		let was = copy.asOf()
		(asOf, stopped) = (was?.list, was?.sessions ?? [:])
		let kept = copy.startingNotes()
		notes = kept.map(\.note)
		noted = Dictionary(kept.map { ($0.note.pid, $0.bytes) }, uniquingKeysWith: { _, last in last })
		show(copy.sessions())
		let events = connection.events
		listening = Task { [weak self] in
			for await event in events { self?.receive(event) }
		}
		findWaiting()
		// What was kept of single connections before goes: a file shown of one may still be open until then.
		Task { [fileCache] in await FileCache.removeOnce(of: id, but: fileCache) }
	}

	public convenience init(_ pc: PairedPC, key: any DeviceKey, network: @escaping NetworkPath = { _ in .ephemeral }) {
		self.init(name: pc.name, copy: pc.device, connection: Connection(to: pc, key: key, network: network), pc: pc)
	}

	deinit { listening?.cancel() }

	public func start() async {
		if state != .online {
			startedAt = .now
			delay?.cancel()
			delay = nil
			isLate = false
		}
		await connection.start()
	}
	/// How the list stands to what is on the computer now.
	public var freshness: Freshness { isCurrent ? answering : .catchingUp(asOf: asOf) }
	/// How a session stands to what it is now. One that ended is what it was.
	public func freshness(of session: Session) -> Freshness {
		if session.hasEnded { return .live }
		return state == .online && session.showsNow ? answering : .catchingUp(asOf: session.asOf)
	}
	private var answering: Freshness { silentSince.map(Freshness.silent) ?? .live }

	/// The computer goes on without telling of a session: `tell` says why to the core. It was live until it was heard last.
	private func stops(_ session: Session, _ tell: (Conversation) -> Void) {
		if session.showsNow {
			session.asOf = heardAt
			if let id = session.sessionId { stopped[id] = heardAt }
		}
		tell(session.conversation)
	}

	/// Lets go of the connection. What is on the phone was saved before.
	public func stop() async { await connection.stop() }
	/// Keeps everything on the phone, as before it sleeps: what the sessions read so far is taken in first, and what the
	/// user sent is kept the moment it is sent.
	public func save() async {
		for session in Array(open.values) { await session.conversation.caughtUp() }
		copy.save(sessions: listing.sessions)
		if isCurrent {
			asOf = heardAt
			for session in open.values where session.showsNow { if let id = session.sessionId { stopped[id] = heardAt } }
		}
		copy.save(asOf: AsOf(list: asOf, sessions: stopped.filter { id, _ in list.values.contains { $0.sessionId == id } }))
		await copy.flush()
	}
	/// The owner is back: what the lock kept closed can be read, and the connection may have died meanwhile.
	public func check() async {
		for session in followed { session.conversation.unlocked() }
		findWaiting()
		await connection.check()
	}

	/// Looks through the kept copies for what waits to be sent; one that the lock kept closed is read once it opens.
	private func findWaiting() {
		Task { [weak self, copy] in
			let found = await copy.waiting()
			guard let self else { return }
			waiting.formUnion(found)
			deliverWaiting()
		}
	}

	/// A session that is followed sends what it has by itself; any other with something kept is followed for it, and
	/// let go once it is out. One there is no room for goes once another is let go.
	private func deliverWaiting() {
		guard isCurrent, !waiting.isEmpty else { return }
		for listed in list.values {
			guard let id = listed.sessionId, waiting.contains(copy.name(of: id)) else { continue }
			// The one being warmed is kept if it has something to send; if not, it is looked at again next time.
			guard warmed[listed.pid] == nil else { continue }
			if open[listed.pid] == nil {
				guard followed.count(where: { !mayGo($0) }) < Self.mostAtOnce else { continue }
				begin(made(listed.pid, id))
			}
			waiting.remove(copy.name(of: id))
		}
	}

	/// The session, opened on first use.
	public func session(_ first: Int) -> Session {
		let pid = current(first)
		let session: Session
		if let opened = open[pid] {
			session = opened
		} else if let warmed = warmed[pid] {
			// It is being followed already, ahead of need until now.
			session = warmed
			open[pid] = session
		} else {
			session = made(pid, list[pid]?.sessionId)
		}
		(session.isOnScreen, session.shownAt) = (true, .now)
		if open[pid] === session { Task { await looked(at: session) } } else { begin(session) }
		claimDraft(session)
		return session
	}

	/// Opens a session and follows it, once there is room for it: the computer refuses one more than it lets a client
	/// have, and what the user looks at would wait for the next try.
	private func begin(_ session: Session) {
		open[session.pid] = session
		Task {
			await looked(at: session)
			follow(session)
		}
	}

	/// The session as the app has it, not opened by asking: what shows of it in the frame that opens it.
	public func known(_ first: Int) -> Session? {
		let pid = current(first)
		return open[pid] ?? list[pid]?.sessionId.flatMap { id in rested.last { $0.sessionId == id } }
	}

	/// Something came of it since the owner last looked: the list's sign says so.
	public func isNew(_ session: HubSession) -> Bool { row(of: session)?.sign == .new }

	/// The session's row in the list.
	public func row(of session: HubSession) -> Listed? { listed.first { $0.pid == Int64(session.pid) } }

	/// The session of a row of the list.
	public func session(of row: Listed) -> HubSession? { row.pid.flatMap { list[Int($0)] } }
	/// The window of a row of the list: the terminal it is, or the one a session runs in.
	public func terminal(of row: Listed) -> Terminal? { row.window.flatMap { terminalList[$0] } }

	/// The list made again from what changed. Swift encodes the hub's own records where they change (`sessions`,
	/// `terminalList`), which the core reads as it reads the hub: they always read.
	private func relist() {
		(listing.home, listing.seen) = (home, seen)
		listed = try! OmoiCore.list(computers: [listing])
	}

	/// The owner looks at it, and has read what it answered.
	public func look(at pid: Int) {
		guard let session = list[current(pid)], let id = session.sessionId else { return }
		seen[id] = Date.now.timeIntervalSince1970 * 1000
		copy.save(seen: seen)
		guard let reply = session.reply else { return }
		read[id] = reply.at
		show(sessions)
	}

	/// The sessions whose answer the owner was not told of yet, the newest first.
	public var news: [Listed] { listed.filter { row in row.section == .replied && row.since > began && session(of: row)?.sessionId.map { told[$0] != row.since } == true } }
	/// The owner is told of it: each answer is told once, whatever process its conversation runs in.
	public func tell(_ row: Listed) { if let id = session(of: row)?.sessionId { told[id] = row.since } }

	private func watchDelay() {
		guard !isCurrent else {
			delay?.cancel()
			delay = nil
			return isLate = false
		}
		// Each new try to connect comes here as well, and is not the beginning of the wait.
		guard delay == nil else { return }
		// What this line usually takes to come back is no news: on a slow one, twice that before anything shows.
		let usual = returns.suffix(5).sorted().dropFirst(returns.suffix(5).count / 2).first ?? 0
		delay = Task { [weak self] in
			try? await Task.sleep(for: .seconds(max(4, 2 * usual)))
			if !Task.isCancelled { self?.isLate = true }
		}
	}

	/// Every session the connection may follow: those open and those being warmed, each once, as one can be both.
	private var followed: [Session] {
		var seen = Set<ObjectIdentifier>()
		return (Array(open.values) + Array(warmed.values)).filter { seen.insert(ObjectIdentifier($0)).inserted }
	}

	/// Brings the sessions most likely to be opened up to date, all at once: each opens as it is now, with nothing to wait
	/// for. One after another, the last came six round trips and more after the first.
	private func warm() {
		let order: [HubSession.Status: Int] = [.asking: 0, .working: 1, .idle: 2]
		for listed in sessions.sorted(by: { (order[$0.status]!, -$0.since) < (order[$1.status]!, -$1.since) }).prefix(6) {
			guard followed.count < Self.mostAtOnce else { return }
			guard open[listed.pid] == nil, warmed[listed.pid] == nil else { continue }
			if let id = listed.sessionId, open.values.contains(where: { $0.sessionId == id }) { continue }
			let kept = made(listed.pid, listed.sessionId)
			warmed[listed.pid] = kept
			Task { await warm(kept, in: listed.pid) }
		}
	}

	private func warm(_ kept: Session, in pid: Int) async {
		// Ahead of need: on a slow line the PC sends what the user looks at first.
		await connection.follows(pid, ahead: true)
		// Until its follow ended, and what it brought is applied: the core asks for one only when it is needed and may go.
		kept.conversation.follow()
		await kept.conversation.caughtUp()
		if kept.platform.isFollowing {
			await withCheckedContinuation { done in
				let ended = kept.platform.followEnded
				kept.platform.followEnded = { answered in
					ended(answered)
					kept.platform.followEnded = ended
					done.resume()
				}
			}
			await kept.conversation.caughtUp()
		}
		// It gave way to another one meanwhile.
		guard warmed[pid] === kept else { return }
		warmed[pid] = nil
		// Unless it was opened for real meanwhile, and goes on as any open one.
		if let opened = open[pid] { return follow(opened) }
		if kept.conversation.isCurrent, !kept.conversation.state.isSettled || open.count < mostFollowed {
			// It has something to send first, or stays as it is now, ahead of need, while there is room.
			open[pid] = kept
		} else {
			await putAway(kept)
			// One that could not be followed can still have something to send.
			deliverWaiting()
		}
	}

	/// Names a session by hand, as it was when the name was asked for. A session that takes a name live puts it on its
	/// own title at once, while it shows that conversation still; then its tmux window takes it, an empty one goes back
	/// to tmux's own naming, and every list follows the window. One of an older omp takes the window's name when it
	/// starts again; outside tmux it cannot be named.
	public func name(_ session: HubSession, _ name: String) async throws {
		let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		// The session as it is now, while it shows the conversation it was asked about.
		let shown = { () throws -> HubSession in
			guard let now = self.list[session.pid], now.sessionId == session.sessionId else { throw Unnamed.moved }
			return now
		}
		guard try terminal(of: shown()) != nil || session.canName else { throw Unnamed.older }
		if session.canName { try await run(Wire.Command.NameSession(name: name, sessionId: session.sessionId), in: session.pid) }
		// Where it runs now: naming it may have taken a while.
		if let window = try terminal(of: shown())?.terminal { _ = try await ask(.rename(window.id, to: name)) }
	}

	/// Why a session was not named.
	public enum Unnamed: LocalizedError {
		/// It shows another conversation than the one it was asked about.
		case moved
		/// Of an older omp outside tmux: nothing carries a name for it while it runs.
		case older

		public var errorDescription: String? {
			switch self {
			case .moved: "It shows another conversation now. Rename it again if you want to."
			case .older: "It runs outside tmux, in an older omp: update omp and start it again to rename it."
			}
		}
	}

	/// Stops what a session does now, on screen or not.
	public func interrupt(_ pid: Int) async throws {
		try await run(Wire.Command.Abort(), in: pid)
	}

	/// Runs a command in a session, on screen or not: one that nothing follows is opened for it, and closed after unless
	/// it was opened or warmed meanwhile, whose new follow that would end.
	private func run<Command: WireCommand>(_ command: Command, in pid: Int) async throws {
		let isFollowed = { self.open[pid] != nil || self.warmed[pid] != nil }
		// Its own `open` goes ahead of it, always: one just opened on screen or being warmed may not be open on this
		// connection yet, before its follow went or after a reconnect, and the PC drops what comes for a session not
		// open. An open session takes it as nothing. It is closed after only if nothing followed it before or after.
		let wasFollowed = isFollowed()
		commanded.append(pid)
		await letGo()
		let result: Result<Void, any Error>
		do {
			_ = try await connection.call(command, in: pid, opens: true)
			result = .success(())
		} catch { result = .failure(error) }
		if let at = commanded.firstIndex(of: pid) { commanded.remove(at: at) }
		if !wasFollowed, !isFollowed() { await connection.close(pid) }
		await letGo()
		try result.get()
	}

	/// The session is not on screen any more. It is followed as long as it is among those shown last, and until what waits
	/// to be sent has gone out.
	public func close(_ first: Int) async {
		guard let session = open[current(first)] else { return }
		await close(session)
	}

	/// That very session is not on screen any more; another one in its process is not touched.
	public func close(_ session: Session) async {
		guard open[session.pid] === session else { return }
		(session.isOnScreen, session.shownAt) = (false, .now)
		await looked(at: session)
	}

	/// The user looks at it now, or does not any more: the computer sends what is on screen first.
	private func looked(at session: Session) async {
		await connection.follows(session.pid, ahead: !session.isOnScreen)
		await letGo()
	}

	/// How many sessions are open for a command alone.
	private var commandedAlone: Int { Set(commanded).subtracting(followed.map(\.pid)).count }

	/// Nobody looks at it, nothing of it is on its way out or waits to go, and no command waits for its answer.
	private func mayGo(_ session: Session) -> Bool { !session.isOnScreen && session.conversation.state.isSettled && !commanded.contains(session.pid) }

	/// Lets go of what is followed for nobody: a session that ended, and of more than stay followed the one shown longest
	/// ago. Of more than the computer lets a client have, one being brought up to date ahead of need gives way as well.
	private func letGo() async {
		func shownLongestAgo(_ sessions: [Session]) -> Session? { sessions.filter(mayGo).min { $0.shownAt < $1.shownAt } }
		while let gone = open.values.first(where: { $0.hasEnded && mayGo($0) })
			?? (open.count > mostFollowed ? shownLongestAgo(Array(open.values)) : nil)
			?? (followed.count + max(0, commandedAlone - 1) > Self.mostAtOnce ? shownLongestAgo(followed) : nil)
		{
			(open[gone.pid], warmed[gone.pid]) = (nil, nil)
			await putAway(gone)
		}
		deliverWaiting()
	}

	/// Puts away a session no longer open: it rests with all it holds at once, so that opened again it is this one, and is
	/// closed at the computer once the core heard it is not followed any more. Opened again meanwhile, it is not closed,
	/// which would end its new follow: it is followed now that the core heard that.
	private func putAway(_ session: Session) async {
		if let id = session.sessionId {
			rested.removeAll { $0.sessionId == id }
			rested = rested.suffix(11) + [session]
		}
		stops(session) { $0.lostConnection() }
		await session.conversation.caughtUp()
		guard open[session.pid] == nil, warmed[session.pid] == nil else {
			if let opened = open[session.pid] { follow(opened) }
			return
		}
		await connection.close(session.pid)
	}

	/// The session of a conversation: as it was let go, or anew from its kept copy.
	private func made(_ pid: Int, _ sessionId: String?) -> Session {
		if let sessionId, let at = rested.firstIndex(where: { $0.sessionId == sessionId }) {
			let session = rested.remove(at: at)
			session.goesOn(in: pid)
			session.folder = list[pid]?.project
			session.conversation.setTakesMessages(list[pid]?.controllable == true)
			// One whose kept copy could not be read reads it now, as the core does for a phone unlocked.
			session.conversation.unlocked()
			return session
		}
		let session = Session(pid: pid, sessionId: sessionId, connection: connection, copy: copy)
		session.asOf = sessionId.flatMap { stopped[$0] }
		session.folder = list[pid]?.project
		session.conversation.setTakesMessages(list[pid]?.controllable == true)
		session.platform.mayFollow = { [weak self, weak session] in
			guard let self, let session else { return false }
			return self.warmed[session.pid] === session || self.mayFollow(session)
		}
		session.platform.followEnded = { [weak self, weak session] answered in
			guard let self, let session else { return }
			if answered {
				LinkLog.note("link follow pid=\(session.pid) ms=\(LinkLog.ms(since: self.onlineAt))\(self.isCurrent ? "" : " before=list")")
			} else if self.isCurrent {
				// Broken while this connection still counts as live: the next follow waits.
				session.conversation.refused()
			}
		}
		letGoOnceSettled(session)
		return session
	}

	/// A session that is not on screen may be let go once nothing of it is on its way out or waits to go.
	private func letGoOnceSettled(_ session: Session) {
		withObservationTracking { _ = session.conversation.state.isSettled } onChange: { [weak self, weak session] in
			Task { @MainActor in
				guard let self, let session else { return }
				if session.conversation.state.isSettled { await self.letGo() }
				self.letGoOnceSettled(session)
			}
		}
	}

	/// What was written in this process and folder before a restart goes to its composer, once it is opened and its
	/// folder known.
	private func claimDraft(_ session: Session) {
		guard let folder = session.folder, let at = notes.firstIndex(where: { Int($0.pid) == session.pid && $0.folder == folder }) else { return }
		let note = notes.remove(at: at)
		if let bytes = noted.removeValue(forKey: note.pid) { session.conversation.restore(bytes) }
	}

	/// Drafts of before a restart whose session is not in the list any more: each can start a new session in its folder.
	public var draftsForNewSessions: [StartingNote] {
		guard isCurrent else { return [] }
		return notes.filter { note in !list.values.contains { $0.pid == Int(note.pid) && $0.project == note.folder } }
	}

	/// Starts the session `request` asks for, and writes it the first message once it can take it: as the list has it.
	public func start(_ request: HubRequest, saying message: String = "", images: [Data] = []) async throws -> HubSession {
		let pid = try await ask(request, for: Started.self).pid
		// It shows in the list once it can be opened.
		for _ in 0..<100 {
			if let started = sessions.first(where: { $0.pid == pid && $0.controllable }) {
				if !images.isEmpty || !message.allSatisfy(\.isWhitespace) { session(pid).send(message, images: images) }
				return started
			}
			try await Task.sleep(for: .milliseconds(200))
		}
		throw LinkError.refused("The session started, but it is not ready yet. Look for it in the list.")
	}

	/// A draft of before a restart that the user let go, or that started its new session.
	public func discard(_ note: StartingNote) {
		notes.removeAll { $0 == note }
		noted[note.pid] = nil
		copy.removeNote(of: Int(note.pid))
	}

	/// Hands a report of iOS about a crash or a hang to the PC. It stays on the phone until the PC has it.
	public func report(_ diagnostic: String) {
		copy.keep(report: diagnostic)
		deliverReports()
	}

	private func deliverReports() {
		guard reporting == nil else { return }
		reporting = Task {
			defer { reporting = nil }
			// Again until none is left: one more can come while another is on its way.
			var sent: Set<String> = []
			while true {
				await copy.flush()
				guard let (name, text) = copy.reports().first(where: { !sent.contains($0.name) }), (try? await connection.ask(.report(name, text), for: NoData.self)) != nil else { return }
				sent.insert(name)
				copy.removeReport(name)
			}
		}
	}

	/// A frame without an answer, such as what is typed into a screen.
	func send(_ frame: some Encodable & Sendable) async throws { try await connection.send(frame) }

	public func ask<Response: Decodable & Sendable>(_ request: HubRequest, for type: Response.Type = NoData.self) async throws -> Response {
		#if DEBUG
			if let answer = demoAnswer(request) { return try JSONDecoder().decode(Response.self, from: answer) }
		#endif
		return try await connection.ask(request, for: type)
	}

	/// The user's tmux keys as far as they are known here: of that server, else those read last of any.
	func knownKeys(of server: String?) -> Bindings? { tmuxKeys[server] ?? tmuxKeys[nil] }

	/// Reads the user's tmux keys of the server that terminal is on.
	func readKeys(of terminal: Terminal) async throws -> Bindings {
		let read = try await ask(.bindings(of: terminal.id), for: Bindings.self)
		if tmuxKeys[nil] != read { copy.save(tmuxKeys: read) }
		(tmuxKeys[terminal.server], tmuxKeys[nil]) = (read, read)
		return read
	}

	/// Messages written and kept here that have not reached the computer: in open sessions, in kept copies, and written
	/// while a session started.
	public func unsent() async -> Int {
		let inOpen = open.values.reduce(0) { $0 + $1.conversation.outbox.count + Int($1.conversation.state.heldMessages) }
		let openFiles = Set(open.values.compactMap { $0.conversation.sessionId.map(copy.name(of:)) })
		let kept = await copy.waiting().subtracting(openFiles).count
		return inOpen + kept + notes.reduce(0) { $0 + Int($1.messages) }
	}

	/// Removes everything this phone kept of the PC, its files too.
	public func forget() async {
		await connection.stop()
		(rested, pictures) = ([], [])
		copy.remove()
		await FileCache.remove(of: copyName)
	}

	/// Drops what the user pinned for the agents of the session of `pid`, by when it was pinned: a pin another device
	/// dropped already is dropped once. Where the computer has the feature `pins`.
	public func unpin(_ pin: FollowPin, of pid: Int) async throws {
		_ = try await ask(.unpin(pid, at: pin.at))
	}

	/// The sessions anew, and `list`, their index by process, with them: the rows of the list are looked up there.
	func show(_ sessions: [HubSession]) {
		let sessions = sessions.map { session in
			guard let id = session.sessionId, let reply = session.reply, reply.at <= read[id] ?? 0 else { return session }
			// Read here, and the computer has not heard so: once a connection, also what was read without one.
			if state == .online, heard[id] != reply.at {
				heard[id] = reply.at
				Task { try? await ask(.seen(id, reply.at)) }
			}
			var session = session
			session.reply = nil
			return session
		}
		list = Dictionary(sessions.map { ($0.pid, $0) }, uniquingKeysWith: { _, last in last })
		self.sessions = sessions
	}

	/// Keeps `usage` for the ring on the home screen; the usage screen asks for itself.
	/// What a screen just asked for is news for the others.
	public func show(_ usage: Usage) { self.usage = usage }

	public func refreshUsage() async {
		if let fresh = try? await ask(.usage, for: Usage.self) { usage = fresh }
	}

	/// The providers an account can be added of; a computer whose omp predates adding accounts has none to tell.
	public func refreshProviders() async throws {
		guard features.contains("accounts") else { return }
		providers = try await ask(.providers, for: [Provider].self)
	}

	/// Starts adding an account; its steps gather in `signIns` under the answer.
	public func add(_ request: HubRequest) async throws -> String { try await ask(request, for: Adding.self).signIn }

	/// Forgets the steps of a sign-in once nothing shows them.
	public func forget(signIn: String) { signIns[signIn] = nil }

	/// A path as the user knows it: under their home folder as `~/…`.
	public func short(_ path: String) -> String {
		guard let home, path == home || path.hasPrefix(home + "/") else { return path }
		return "~" + path.dropFirst(home.count)
	}

	/// A path as the PC knows it: `~/work` is the folder in the home folder.
	public func expanded(_ path: String) -> String {
		guard let home, path == "~" || path.hasPrefix("~/") else { return path }
		return home + path.dropFirst()
	}

	/// Folders a new terminal may start in: the home folder, then those the terminals and sessions are in, at most 8.
	public var recentFolders: [String] {
		var seen: Set<String> = []
		let all = [home].compactMap(\.self) + terminals.map(\.cwd) + sessions.map(\.project)
		return Array(all.filter { seen.insert($0).inserted }.prefix(8))
	}

	/// Starts a terminal in a folder, or in the home folder.
	public func startTerminal(in folder: String?) async throws -> Terminal {
		guard let folder = folder ?? home else { throw LinkError.refused("\(name) has not told its home folder yet.") }
		return try await ask(.startTerminal(in: folder), for: StartedTerminal.self).terminal
	}

	/// The whole list comes as the answer, and what differs after that by itself; the answer takes its place among them.
	private func askTerminals() {
		guard followsTerminals, features.contains("terminals"), state == .online else { return }
		Task {
			try? await connection.ask(.terminals, for: [Terminal].self) { [weak self] all in
				guard let self else { return }
				TerminalListChange(terminals: all).apply(to: &terminalList)
			}
		}
	}

	/// The terminal a session runs in: the window with a pane on its terminal, and that pane.
	public func terminal(of session: HubSession) -> (terminal: Terminal, pane: Terminal.Pane)? {
		guard let tty = session.tty else { return nil }
		for terminal in terminals { if let pane = terminal.panes.first(where: { $0.tty == tty }) { return (terminal, pane) } }
		return nil
	}

	/// The windows of the same tmux session on the same server, by their numbers: what tmux's next and previous move
	/// over.
	public func windows(beside terminal: Terminal) -> [Terminal] {
		terminals.filter { $0.server == terminal.server && $0.group == terminal.group }.sorted { $0.index < $1.index }
	}

	private func current(_ pid: Int) -> Int {
		var pid = pid
		while let next = successors[pid] { pid = next.pid }
		return pid
	}

	/// A conversation outlives its process: once the list has it in another one, it goes on there. It has stopped when
	/// the list was without it for a while; a PC that just started fills its list bit by bit.
	private func followOn(_ session: Session) {
		let pid = session.pid
		if list[pid] != nil {
			session.conversation.setEnded(false)
			follow(session)
		} else if let id = session.conversation.sessionId, let next = list.values.first(where: { $0.sessionId == id })?.pid, open[next] == nil {
			open[pid] = nil
			successors[pid] = (next, id)
			successors[next] = nil
			session.moved(to: next)
			session.conversation.setEnded(false)
			begin(session)
		} else {
			Task {
				try? await Task.sleep(for: .seconds(4))
				if isCurrent, list[session.pid] == nil { session.conversation.setEnded(true) }
			}
		}
	}

	/// The one rule of following: a session that is open, in the list of this connection and not current is followed,
	/// one follow at a time. Each change of the list applies it to every open session, so one that comes back in the
	/// list is followed again whenever that is.
	///
	/// A follow that did not take is tried again after a wait that doubles each time, up to half a minute: refused or
	/// closed by the computer (one that has as many sessions open for this app as it allows), broken while this
	/// connection still counts as live, or answered and closed before the session told anything. The wait is the shared
	/// core's: a follow counts as taken once the session tells something after its answer, and only then does it start
	/// over. One this rule does not let go now sets no wait, and goes once the list or the proof lets it.
	///
	/// The session on screen does not wait for the list of a new connection: it is followed as soon as the PC has the
	/// proof, under the number the list had before, one round trip earlier. One that ended meanwhile is refused, and the
	/// list then tells where it went or that it ended. What the answer means is the session's to conclude, once its own
	/// snapshot came (CONTRACT 3d), as for any follow.
	///
	/// Whether the session is current is the core's to know: it hears the follow after all the connection told before,
	/// such as a loss the app saw a moment ago, and asks only when it is not.
	private func follow(_ session: Session) {
		guard mayFollow(session) else { return }
		session.conversation.follow()
	}

	private func mayFollow(_ session: Session) -> Bool {
		open[session.pid] === session && list[session.pid] != nil && (isCurrent || state == .online && session.isOnScreen)
	}

	func receive(_ event: Connection.Event) {
		switch event {
		case .state, .problem, .silent(true): break
		default: heardAt = .now
		}
		switch event {
		case .silent(let isSilent): silentSince = isSilent ? heardAt : nil
		case .state(let next):
			state = next
			if next == .online {
				connections += 1
				heard = [:]
				problem = nil
				onlineAt = .now
				// The computer knows no view of the connection before.
				for screen in Array(screens.values) { screen.connected() }
				// The session on screen is followed at once; the others once the list of this connection has them.
				for session in Array(open.values) where session.isOnScreen { follow(session) }
			} else {
				if isCurrent { asOf = heardAt }
				(isCurrent, silentSince) = (false, nil)
				for session in followed { stops(session) { $0.lostConnection() } }
				for screen in screens.values { screen.disconnected() }
			}
		case .ready(let ready):
			if let name = ready.name { self.name = name }
			features = Set(ready.features ?? [])
			home = ready.home
			// Another machine may answer to the same name: what was kept of one is never shown as the other's.
			fileCache = FileCache(copy: copyName, machine: ready.machine)
			askTerminals()
			watchAgain()
		case .changed(let change): tell(change)
		case .problem(let reason): problem = reason
		case .terminals(let change):
			change.apply(to: &terminalList)
		case .screen(let step): screens[step.v]?.apply(step)
		// One connection keeps their order: step `n` is the `n`th. One that came before the answer to `add` waits there.
		case .signIn(let frame): signIns[frame.signIn, default: []].append(frame.step)
		case .sessions(let change):
			if let theme = change.theme { self.theme = theme }
			var next = list
			change.apply(to: &next)
			show(next.values.sorted { ($0.since, $0.pid) > ($1.since, $1.pid) })
			// A number used again by another conversation is that one's: the session asked for by it is its own.
			for (pid, next) in successors where list[pid].map({ $0.sessionId != next.conversation }) == true { successors[pid] = nil }
			let isFirst = !isCurrent
			if isFirst {
				isCurrent = true
				LinkLog.note("link list ms=\(LinkLog.ms(since: onlineAt))")
				if let startedAt {
					let took = startedAt.duration(to: .now) / .seconds(1)
					returns = returns.suffix(29) + [(took * 1000).rounded() / 1000]
					copy.save(returns: returns)
				}
				startedAt = nil
				deliverReports()
			}
			for session in open.values {
				// A session opened before the list came learns its folder now, and whether it takes messages.
				if let listed = list[session.pid] {
					session.folder = listed.project
					session.conversation.setTakesMessages(listed.controllable)
				}
				if session.isOnScreen { claimDraft(session) }
				followOn(session)
			}
			// Once the open ones are where their conversations run now: one resumed in another process is not begun again there.
			if isFirst { warm() }
			deliverWaiting()
			copy.save(sessions: listing.sessions)
		// What comes after a snapshot is for the session being brought up to date as well.
		case .message(let pid, let message): (open[pid] ?? warmed[pid])?.conversation.read(message)
		case .answered(let answered): answered()
		case .closed(let pid):
			// One being warmed hears it too: it is not current, and kept only if it is opened.
			guard let session = open[pid] ?? warmed[pid] else { return }
			stops(session) { $0.interrupted() }
			// The computer stopped following it: the next follow waits, longer each time unless the session told something
			// in between. A follow on its way hears it too.
			session.conversation.refused()
			follow(session)
		}
	}
}

extension RecentWork {
	/// The folders used most, the most used first, named as the sidebar names their sessions: at most nine, one for each
	/// of ⌘1 to ⌘9.
	public var starts: [QuickStart] { try! OmoiCore.quickStarts(recent: JSONEncoder().encode(self), most: 9) }
}
