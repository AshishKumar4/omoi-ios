import Foundation
import OmpRpc
import Synchronization
import Testing

@testable import OmpKit

/// The tries a test's computer is asked for, and what each gives: a link at once, one after a while, or none.
private final class Tries: Sendable {
	enum Way: Sendable {
		case link(HandLink, after: Duration = .zero)
		case never
		case fails
	}

	private let state = Mutex<(ways: [Way], misses: [Int])>(([], []))

	init(_ ways: [Way]) { state.withLock { $0.ways = ways } }

	/// The misses each try was made with, in their order.
	var misses: [Int] { state.withLock { $0.misses } }

	func next(_ misses: Int) async throws -> any Link {
		let way = state.withLock { state in
			state.misses.append(misses)
			return state.ways.isEmpty ? Way.never : state.ways.removeFirst()
		}
		switch way {
		case .link(let link, let after):
			// A try that ends now gives its link all the same, as a socket greeted just then does.
			try? await Task.sleep(for: after)
			return link
		case .never:
			try await Task.sleep(for: .seconds(600))
			throw LinkError.unreachable("no greeting")
		case .fails: throw LinkError.unreachable("no route")
		}
	}
}

private let list = #"{"t":"sessions","sessions":[{"pid":7,"sessionId":"a","project":"/a","status":"idle","since":1,"runningAgents":0,"controllable":true}]}"#

@MainActor private func computer(_ tries: Tries, racing: [Duration] = [.milliseconds(150), .milliseconds(400)], watching: Connection.Watch = []) -> Remote {
	Remote(name: "test", copy: "reach-\(UUID().uuidString)", connection: Connection(watching: watching, racing: racing) { misses, _ in try await tries.next(misses) })
}

/// A try with no greeting gets a second beside it, over a way mended first (misses 1); the first greeted is proved and
/// the one still trying ends without proving anything, since the PC lets a newer connection replace the older one.
@Test @MainActor func aSlowTryGetsASecondBesideIt() async throws {
	let fast = HandLink(first: [ready, list])
	let tries = Tries([.never, .link(fast)])
	let remote = computer(tries)
	await remote.start()
	try await until("online over the second try") { remote.isCurrent }
	#expect(tries.misses == [0, 1] && fast.wasOpened)
	// No third try: one was greeted before its time.
	try await Task.sleep(for: .milliseconds(500))
	#expect(tries.misses == [0, 1])
	await remote.forget()
}

/// Two greeted: the first is proved, the later one is closed unproved.
@Test @MainActor func ofTwoGreetedTheLaterIsClosedUnproved() async throws {
	let (first, second) = (HandLink(first: [ready, list]), HandLink(first: [ready, list]))
	let tries = Tries([.link(first, after: .milliseconds(250)), .link(second, after: .milliseconds(200))])
	let remote = computer(tries)
	await remote.start()
	try await until("online") { remote.isCurrent }
	try await until("the later one closed") { second.isClosed }
	#expect(first.wasOpened && !second.wasOpened)
	await remote.forget()
}

/// Tries that get no greeting count as misses until one is greeted, across connections.
@Test @MainActor func missesCountUntilAGreeting() async throws {
	let link = HandLink(first: [ready, list])
	let tries = Tries([.fails, .fails, .link(link)])
	let remote = computer(tries, racing: [.seconds(5)])
	await remote.start()
	try await until("online") { remote.isCurrent }
	#expect(tries.misses == [0, 1, 2])
	await remote.forget()
}

/// A check reaches another connection while it asks the live one: one that does not answer is replaced by it at once,
/// with no try of its own; one that answers keeps going, and the other is closed unproved.
@Test @MainActor func aCheckReachesAnotherConnectionBesideIt() async throws {
	let (dead, spare) = (HandLink(first: [ready, list], alive: false), HandLink(first: [ready, list]))
	let tries = Tries([.link(dead), .link(spare)])
	let remote = computer(tries, watching: [.silence])
	await remote.start()
	try await until("online") { remote.isCurrent }
	await remote.check()
	try await until("online over the spare") { spare.wasOpened && remote.state == .online }
	#expect(dead.isClosed && tries.misses == [0, 0])
	await remote.forget()

	let (alive, unneeded) = (HandLink(first: [ready, list]), HandLink(first: [ready, list]))
	let second = Tries([.link(alive), .link(unneeded)])
	let other = computer(second, watching: [.silence])
	await other.start()
	try await until("online") { other.isCurrent }
	await other.check()
	try await until("the spare closed") { unneeded.isClosed }
	#expect(!unneeded.wasOpened && !alive.isClosed && other.state == .online)
	await other.forget()
}

/// The session on screen is followed right after the proof, before the list of the new connection.
@Test @MainActor func theSessionOnScreenIsFollowedBeforeTheList() async throws {
	let first = HandLink(first: [ready, list])
	let again = HandLink(first: [ready])
	let tries = Tries([.link(first), .link(again)])
	let remote = computer(tries)
	await remote.start()
	try await until("online") { remote.isCurrent }
	_ = remote.session(7)
	try await until("followed") { first.requests("follow").count == 1 }
	first.close()
	try await until("followed again, with no list yet") { again.requests("follow").count == 1 }
	#expect(!remote.isCurrent)
	await remote.forget()
}

/// A computer reached over `tries`, with its connection at hand.
@MainActor private func reached(_ tries: Tries, racing: [Duration] = [.milliseconds(150), .milliseconds(400)]) -> (Remote, Connection) {
	let connection = Connection(watching: [], racing: racing) { misses, _ in try await tries.next(misses) }
	return (Remote(name: "test", copy: "reach-\(UUID().uuidString)", connection: connection), connection)
}

/// A late answer closes nothing: on a slow line, or one silent for a few seconds, the connection keeps all it carries.
@Test @MainActor func aLateAnswerClosesNothing() async throws {
	let slow = HandLink(first: [ready, list], alive: false)
	let (remote, connection) = reached(Tries([.link(slow)]))
	await remote.start()
	try await until("online") { remote.isCurrent }
	await connection.check(within: 0.1, beside: false)
	#expect(!slow.isClosed && remote.state == .online)
	await remote.forget()
}

/// A silent link stays while the connection beside it is not greeted either: nothing better is there.
@Test @MainActor func aSilentLinkStaysWhenNoneBesideItIsGreeted() async throws {
	let silent = HandLink(first: [ready, list], alive: false)
	let tries = Tries([.link(silent), .fails])
	let (remote, connection) = reached(tries)
	await remote.start()
	try await until("online") { remote.isCurrent }
	await connection.check(within: 0.1, beside: true)
	#expect(!silent.isClosed && remote.state == .online && tries.misses == [0, 0])
	await remote.forget()
}

/// A line that greets slowly gets that time before a try beside the next one: a second try there only costs.
@Test @MainActor func aSlowLineGetsItsTimeBeforeASecondTry() async throws {
	let (first, again) = (HandLink(first: [ready, list]), HandLink(first: [ready, list]))
	// The first connection: greeted after 300 ms, with a second try begun beside it at 150 ms.
	let tries = Tries([.link(first, after: .milliseconds(300)), .never, .link(again, after: .milliseconds(400))])
	let (remote, _) = reached(tries)
	await remote.start()
	try await until("online") { remote.isCurrent }
	first.close()
	try await until("online again") { again.wasOpened && remote.isCurrent }
	try await Task.sleep(for: .milliseconds(300))
	// The next one waited 1.5 times 300 ms before a second try: the one greeted at 400 ms had none beside it.
	#expect(tries.misses == [0, 1, 0])
	await remote.forget()
}

/// A link beside a silent one that answers only once opened, as a process over ssh, is opened before the silent one
/// goes, and once only: what the silent one held is let go only for one that works.
@Test @MainActor func aSpareThatAnswersOnlyOnceOpenedIsOpenedFirst() async throws {
	let (silent, spare) = (HandLink(first: [ready, list], alive: false, greets: false), HandLink(first: [ready, list], greets: false))
	let tries = Tries([.link(silent), .link(spare)])
	let (remote, connection) = reached(tries)
	await remote.start()
	try await until("online") { remote.isCurrent }
	await connection.check(within: 0.1, beside: true)
	try await until("online over the spare") { silent.isClosed && remote.isCurrent }
	#expect(spare.opens == 1 && silent.opens == 1)
	await remote.forget()
}

/// (Session 8 is not in the list, so the app itself neither warms nor closes it.)
/// A command the user waits for (a name, a stop) that opens its session goes after the opening; and its session, let
/// go meanwhile (as a warm that ended does), is closed only once it is answered, not failed as if nobody waited.
@Test @MainActor func aCommandOpensItsSessionAndKeepsItUntilAnswered() async throws {
	let link = HandLink(first: [ready, list])
	let (remote, connection) = reached(Tries([.link(link)]))
	await remote.start()
	try await until("online") { remote.isCurrent }
	let asked = Task { try await connection.call(Wire.Command.Abort(), in: 8, opens: true) }
	try await until("sent") { !link.requests("abort").isEmpty }
	#expect(link.sent(for: 8) == ["open", "abort"])
	await connection.close(8)
	#expect(link.sent(for: 8) == ["open", "abort"])
	link.give([#"{"s":8,"f":{"type":"response","id":"\#(link.requests("abort")[0])","command":"abort","success":true}}"#])
	_ = try await asked.value
	try await until("closed once answered") { link.sent(for: 8) == ["open", "abort", "close"] }
	await remote.forget()
}

/// After a reconnect, a session opened on the link before is closed on the new one until followed again; the app's
/// command opens it itself (Remote.run, also while it is being warmed). A close put off for an answered command does
/// not close a session opened again meanwhile.
@Test @MainActor func aCommandAfterAReconnectOpensItsSession() async throws {
	let (first, again) = (HandLink(first: [ready, list]), HandLink(first: [ready, list]))
	let (remote, connection) = reached(Tries([.link(first), .link(again)]))
	await remote.start()
	try await until("online") { remote.isCurrent }
	let opened = Task { try await connection.call(Wire.Command.Abort(), in: 8, opens: true) }
	try await until("asked") { !first.requests("abort").isEmpty }
	first.close()
	_ = try? await opened.value
	try await until("online again") { again.wasOpened && remote.isCurrent }
	let asked = Task { try await connection.call(Wire.Command.Abort(), in: 8, opens: true) }
	try await until("sent again") { !again.requests("abort").isEmpty }
	#expect(again.sent(for: 8) == ["open", "abort"])
	await connection.close(8)
	// Opened again while the close waits for the answer: it stays open.
	let reopened = Task { try await connection.call(Wire.Command.Abort(), in: 8, opens: true) }
	try await until("asked once more") { again.requests("abort").count == 2 }
	again.give([#"{"s":8,"f":{"type":"response","id":"\#(again.requests("abort")[0])","command":"abort","success":true}}"#])
	_ = try await asked.value
	try await Task.sleep(for: .milliseconds(100))
	#expect(!again.sent(for: 8).contains("close"))
	reopened.cancel()
	await remote.forget()
}

/// What shows is live only while the computer answers for it. A link that falls silent is told of and kept, and is live
/// again with its next word. After a break the conversation is as of then until the session itself was read anew, also
/// once the list of the new connection is there.
@Test @MainActor func whatShowsIsLiveOnlyWhileTheComputerAnswersForIt() async throws {
	let answer: @Sendable (Data) -> [String] = { data in
		guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let command = frame["f"] as? [String: Any],
			command["type"] as? String == "follow", let id = command["id"] as? String
		else { return [] }
		return [#"{"s":7,"f":{"type":"response","id":"\#(id)","command":"follow","success":true,"data":{"entries":[],"reset":true,"hasMore":false,"status":{"sessionId":"a"}}}}"#]
	}
	let (first, again) = (HandLink(first: [ready, list], alive: false, respond: answer), HandLink(first: [ready, list]))
	let (remote, connection) = reached(Tries([.link(first), .link(again)]), racing: [])
	#expect(remote.freshness == .catchingUp(asOf: nil))
	await remote.start()
	try await until("the list") { remote.freshness.isLive }
	let session = remote.session(7)
	try await until("the conversation") { remote.freshness(of: session).isLive }

	await connection.check(within: 1, beside: false)
	try await until("told of the silence") { if case .silent = remote.freshness(of: session) { true } else { false } }
	#expect(!first.isClosed && remote.isCurrent)
	first.give([list])
	try await until("its next word") { remote.freshness(of: session).isLive }

	first.close()
	try await until("the new list, and the session not read yet") { again.requests("follow").count == 1 && remote.freshness.isLive }
	let asOf = if case .catchingUp(let time) = remote.freshness(of: session) { time } else { Date?.none }
	// From when it was heard of last.
	#expect(try #require(asOf).timeIntervalSinceNow > -60)
	let follow = try #require(again.sessionFrames.last { $0["type"] as? String == "follow" })
	again.give(answer(try JSONSerialization.data(withJSONObject: ["s": 7, "f": follow] as [String: Any])))
	try await until("read anew") { remote.freshness(of: session).isLive }
	await remote.forget()
}

/// On another way out of the phone, what was begun over the one before is let go: a try that hangs there held up the
/// next connection for as long as it may take on a slow line.
@Test @MainActor func aNewRouteLetsGoOfWhatWasBegunBefore() async throws {
	let (dead, good) = (HandLink(first: [ready, list], alive: false), HandLink(first: [ready, list]))
	let tries = Tries([.link(dead), .never, .link(good)])
	let (remote, connection) = reached(tries, racing: [])
	await remote.start()
	try await until("online") { remote.isCurrent }
	let hanging = Task { await connection.check(within: 1) }
	try await until("another try beside it, which hangs") { tries.misses.count == 2 }
	await connection.check(within: 1, isNewRoute: true)
	try await until("online over the new way", seconds: 5) { good.wasOpened && remote.isCurrent }
	#expect(dead.isClosed)
	await hanging.value
	await remote.forget()
}

/// The phone takes another way just as a try over the old one was greeted, while a second beside it still ends: nothing
/// is proved over the old way.
@Test @MainActor func oneGreetedOverTheWayBeforeIsNotTaken() async throws {
	let (old, new) = (HandLink(first: [ready, list]), HandLink(first: [ready, list]))
	let state = Mutex<(begun: Int, isGreeted: Bool, isLeft: Bool)>((0, false, false))
	let connection = Connection(watching: [], racing: [.milliseconds(50)]) { _, _ in
		let number = state.withLock { state in
			state.begun += 1
			return state.begun
		}
		switch number {
		case 1:
			while state.withLock({ $0.begun }) < 2 { try await Task.sleep(for: .milliseconds(5)) }
			state.withLock { $0.isGreeted = true }
			return old
		case 2:
			// Ends a while after it was given up, as a socket does.
			await Task.detached { while !state.withLock({ $0.isLeft }) { try? await Task.sleep(for: .milliseconds(5)) } }.value
			throw LinkError.late
		case 3: return new
		default:
			try await Task.sleep(for: .seconds(600))
			throw LinkError.late
		}
	}
	let remote = Remote(name: "test", copy: "reach-\(UUID().uuidString)", connection: connection)
	await remote.start()
	try await until("the first greeted") { state.withLock { $0.isGreeted } }
	await connection.check(within: 1, isNewRoute: true)
	state.withLock { $0.isLeft = true }
	try await until("online over the new way") { new.wasOpened && remote.isCurrent }
	#expect(old.isClosed && !old.wasOpened)
	await remote.forget()
}

/// The phone takes another way while the one over the old way proves itself: it is not taken either.
@Test @MainActor func oneProvedOverTheWayBeforeIsNotTaken() async throws {
	let isLeft = Mutex(false)
	let old = HandLink(first: [ready, list], opening: { while !isLeft.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) } })
	let new = HandLink(first: [ready, list])
	let (remote, connection) = reached(Tries([.link(old), .link(new)]), racing: [])
	await remote.start()
	try await until("the first proves itself") { old.wasOpened }
	await connection.check(within: 1, isNewRoute: true)
	isLeft.withLock { $0 = true }
	try await until("online over the new way") { new.wasOpened && remote.isCurrent }
	#expect(old.isClosed)
	await remote.forget()
}

/// Once a silent line is back, the next try is never far, whenever that is: five seconds, or the time the line takes to
/// greet, to the end of a round too, where the next one begins. And a slow line gets its time before another beside it.
@Test(arguments: [0, 1.39, 4, 9]) func theNextTryIsNeverFar(paced: Double) {
	let line = Duration.seconds(paced)
	let round = .seconds(30) + line * 2
	let times = [.zero] + Connection.tries(each: Connection.racing, paced: line, within: round) + [round]
	let waits = zip(times, times.dropFirst()).map { $1 - $0 }
	#expect(waits.allSatisfy { $0 <= max(.seconds(5), line * 1.5) } && waits.dropLast().allSatisfy { $0 >= line }, "\(waits)")
}

/// A line that falls silent for a while, as an airplane's: no try begun meanwhile is ever greeted, and the computer is
/// reached once it is back, in the same round or a later one, over a good line or a slow one. So too where the tries wait
/// for the app's network first, which starts anew meanwhile. Through a long silence the user hears that it is out of reach.
@Test(arguments: [0.5, 2.7, 5.6], [(0.14, 0.0), (0.14, 2.0), (0.9, 0.0)]) @MainActor func aLineThatComesBackIsFound(after silence: Double, over line: (greeting: Double, setup: Double)) async throws {
	let first = HandLink(first: [ready, list])
	/// When the line fell silent.
	let silent = Mutex<ContinuousClock.Instant?>(nil)
	/// The links greeted since: each try has its own, as several can come through at once.
	let links = Mutex<[HandLink]>([])
	let connection = Connection(watching: [], racing: Connection.racing.map { $0 / 10 }, patience: .seconds(3)) { _, end in
		let (since, now) = (silent.withLock { $0 }, ContinuousClock.now)
		var greeted = now + .seconds(line.greeting)
		if let since {
			// The app's network is there from then on, for every try; one begun in the silence stays without an answer.
			greeted = max(now, since + .seconds(line.setup)) + .seconds(line.greeting)
			if now < since + .seconds(silence) { greeted = end }
		}
		try await Task.sleep(until: min(greeted, end))
		guard greeted < end else { throw LinkError.late }
		if since == nil { return first }
		let link = HandLink(first: [ready, list])
		links.withLock { $0.append(link) }
		return link
	}
	let remote = Remote(name: "test", copy: "reach-\(UUID().uuidString)", connection: connection)
	await remote.start()
	try await until("online") { remote.isCurrent }
	silent.withLock { $0 = .now }
	first.close()
	if silence > 5 {
		try await until("told") { remote.problem != nil }
		#expect(links.withLock { $0.isEmpty })
	}
	try await until("online after the silence") { links.withLock { $0.contains(where: \.wasOpened) } && remote.isCurrent }
	// One is proved; the others that came through are closed before they prove anything.
	#expect(links.withLock { $0.filter(\.wasOpened).count } == 1)
	await remote.forget()
}
