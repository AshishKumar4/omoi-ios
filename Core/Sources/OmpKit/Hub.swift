import Foundation
import OmpRpc

/// A session of the PC, as its list shows it.
public struct HubSession: Codable, Hashable, Sendable, Identifiable {
	public enum Status: String, Codable, Sendable {
		case asking, working, idle
	}

	public struct Agent: Codable, Hashable, Sendable {
		public var id: String
		public var name: String
	}

	/// A final answer: when it came, in epoch milliseconds, and how it begins.
	public struct Reply: Codable, Hashable, Sendable {
		public var at: Double
		public var text: String
	}

	public var pid: Int
	/// The agent it runs, such as `codex`; nil for Omoi Agent.
	public var agent: String?
	public var sessionId: String?
	/// What the owner calls it: the name of its tmux window.
	public let name: String?
	/// The terminal it runs on, such as `/dev/pts/7`; in tmux, that of one of its window's panes.
	public var tty: String?
	public let title: String?
	public let project: String
	public var cwd: String?
	public var status: Status
	/// The question the session waits on.
	public let dialog: Wire.ExtensionUiRequest?
	/// What it asks, as the shared core reads its dialog: read once, as the session comes.
	public let question: Question?
	/// The last thing it said, or what it does now.
	public var line: String?
	/// The tool behind `line`, or `thinking` or `writing`; absent at rest.
	public var doing: String?
	/// The end of what its command puts out.
	public var output: String?
	public var model: String?
	public var contextPercent: Int?
	public var cost: Double?
	/// Todos done, and all of them.
	public var todos: [Int]?
	public var todo: String?
	/// Running agents.
	public var agents: [Agent]?
	/// Epoch milliseconds of the last change of `status`.
	public var since: Double
	public var runningAgents: Int
	/// Background commands it started and waits on; zero from an older hub, which does not tell.
	public var runningJobs: Int
	/// It takes a name live; one of an older omp takes its window's name when it starts again.
	public var canName: Bool
	/// Why its last turn failed.
	public var problem: String?
	/// The question it asks in its terminal only.
	public var asks: String?
	/// False for a session of an older omp, which can be read but not written to.
	public var controllable: Bool
	/// The conversation that supervises it.
	public var supervisedBy: String?
	/// Its final answer to the owner's last message, until they read it on any device or write again.
	public internal(set) var reply: Reply?

	/// What the lists, tiles and titles call it, as the shared core reads its title: read once, as the session comes, not
	/// at each reading of a view that names it.
	public let label: Title

	public var id: Int { pid }
	/// The folder it works in.
	public var folder: String { Self.folder(of: project) }

	private static func folder(of project: String) -> String { project.split(separator: "/").last.map(String.init) ?? project }

	private enum CodingKeys: String, CodingKey {
		case pid, agent, sessionId, name, tty, title, project, cwd, status, dialog, line, doing, output, model, contextPercent, cost, todos, todo, agents, since,
			runningAgents, runningJobs, canName, problem, asks, controllable, supervisedBy, reply
	}

	public init(from decoder: any Decoder) throws {
		let field = try decoder.container(keyedBy: CodingKeys.self)
		pid = try field.decode(Int.self, forKey: .pid)
		agent = try field.decodeIfPresent(String.self, forKey: .agent)
		sessionId = try field.decodeIfPresent(String.self, forKey: .sessionId)
		name = try field.decodeIfPresent(String.self, forKey: .name)
		tty = try field.decodeIfPresent(String.self, forKey: .tty)
		title = try field.decodeIfPresent(String.self, forKey: .title)
		project = try field.decode(String.self, forKey: .project)
		cwd = try field.decodeIfPresent(String.self, forKey: .cwd)
		status = try field.decode(Status.self, forKey: .status)
		dialog = try field.decodeIfPresent(Wire.ExtensionUiRequest.self, forKey: .dialog)
		question = Question(try field.decodeIfPresent(JSONValue.self, forKey: .dialog))
		line = try field.decodeIfPresent(String.self, forKey: .line)
		doing = try field.decodeIfPresent(String.self, forKey: .doing)
		output = try field.decodeIfPresent(String.self, forKey: .output)
		model = try field.decodeIfPresent(String.self, forKey: .model)
		contextPercent = try field.decodeIfPresent(Int.self, forKey: .contextPercent)
		cost = try field.decodeIfPresent(Double.self, forKey: .cost)
		todos = try field.decodeIfPresent([Int].self, forKey: .todos)
		todo = try field.decodeIfPresent(String.self, forKey: .todo)
		agents = try field.decodeIfPresent([Agent].self, forKey: .agents)
		since = try field.decode(Double.self, forKey: .since)
		runningAgents = try field.decode(Int.self, forKey: .runningAgents)
		runningJobs = try field.decodeIfPresent(Int.self, forKey: .runningJobs) ?? 0
		canName = try field.decodeIfPresent(Bool.self, forKey: .canName) ?? false
		problem = try field.decodeIfPresent(String.self, forKey: .problem)
		asks = try field.decodeIfPresent(String.self, forKey: .asks)
		controllable = try field.decode(Bool.self, forKey: .controllable)
		supervisedBy = try field.decodeIfPresent(String.self, forKey: .supervisedBy)
		reply = try field.decodeIfPresent(Reply.self, forKey: .reply)
		label = Title(title, name: name, folder: Self.folder(of: project))
	}
}

/// The title of a session in its parts: `🏎️ media: Speed up image pipeline`.
public struct Title: Hashable, Sendable {
	/// An emoji or a sign of the terminal's font.
	public var icon: String?
	public var name: String
	/// What it is about.
	public var topic: String?

	/// The parts of `title`, as the shared core reads them: `name`, the window's name, wins over the title's own, and
	/// `folder` names one without either.
	public init(_ title: String?, name: String? = nil, folder: String) {
		let parts = titleParts(title: title, name: name, folder: folder)
		(icon, self.name, topic) = (parts.icon, parts.name, parts.topic)
	}
}

/// The whole list, or what differs from the last one.
public struct SessionListChange: Decodable, Hashable, Sendable {
	/// Names of the themes omp uses on the PC.
	public struct Theme: Codable, Hashable, Sendable {
		public var dark: String?
		public var light: String?

		public init(dark: String? = nil, light: String? = nil) {
			self.dark = dark
			self.light = light
		}
	}

	public var theme: Theme?
	public var sessions: [HubSession]?
	public var changed: [HubSession]?
	public var gone: [Int]?

	public func apply(to list: inout [Int: HubSession]) {
		if let sessions { list = Dictionary(sessions.map { ($0.pid, $0) }, uniquingKeysWith: { _, last in last }) }
		for pid in gone ?? [] { list[pid] = nil }
		for session in changed ?? [] { list[session.pid] = session }
	}
}

/// An agent a computer can start beside Omoi Agent, or why it cannot now.
public struct AgentOffer: Decodable, Hashable, Sendable, Identifiable {
	public var id: String
	public var name: String
	/// Why it cannot start now, and what to do about it.
	public var problem: String?
}

/// A request to the PC itself rather than to one session.
public struct HubRequest: Encodable, Sendable {
	public var op: String
	public var pid: Int?
	public var response: JSONValue?
	public var cwd: String?
	/// A folder of the computer, as typed: `~` is its home.
	public var path: String?
	public var sessionId: String?
	/// The agent to start; nil for Omoi Agent.
	public var agent: String?
	/// The conversation of another agent to start a copy of.
	public var fork: String?
	public var name: String?
	public var setting: String?
	/// `.null` puts a setting back to its default.
	public var value: JSONValue?
	public var provider: String?
	public var credentialId: Int?
	public var held: Bool?
	public var until: Double?
	public var family: String?
	public var range: String?
	public var accepted: Bool?
	public var signIn: String?
	/// How an account is added: `signIn` or `key`.
	public var how: String?
	/// agy only: sign agy itself in again, rather than add one more Google account.
	public var own: Bool?
	/// A key to add. It goes to the computer once and never comes back.
	public var key: String?
	/// The step of a sign-in that an answer is for, and the answer.
	public var n: Int?
	public var text: String?
	/// What to do with a terminal: `start`, `rename`, `close`, `command`, `bindings`.
	public var `do`: String?
	public var terminal: String?
	public var panes: [Terminal.Pane.Named]?
	public var pane: Terminal.Pane.Named?
	public var command: String?
	/// The view whose history lines are asked for, `[from, to)`.
	public var v: String?
	public var from: Int?
	public var to: Int?
	/// Who gets a supervisor, whom, and the one the user saw it under: conversations, nil for none.
	public var conversation: String?
	public var supervisor: String?
	public var prior: String?
	/// The time of an answer, in epoch milliseconds.
	public var at: Double?
	/// Of `open`: the session is followed ahead of need, not looked at; on a slow line it gets what is left.
	public var later: Bool?
	/// Of `read`: the size and time of the copy the app keeps; while they hold, no bytes come again.
	public var have: FileFacts?
	/// Of `read`: what the app has of one that broke off; while the file is still that one, the bytes go on from there.
	public var part: FileStart?
	/// Of a `read` of a picture: the entry it is of, its place there, and the most pixels of its longer side.
	public var entry: String?
	public var index: Int?
	public var most: Int?
	/// Of `stat`: the paths asked about.
	public var paths: [String]?
	/// Of `stop`: the request whose list or read is given up.
	public var read: String?

	public static let usage = HubRequest(op: "usage")
	/// The computer's folders for what is typed: those that begin so, or, after a `/`, that folder and those in it.
	public static func folders(_ path: String) -> Self { .init(op: "folders", path: path) }
	public static let recent = HubRequest(op: "recent")
	public static let settings = HubRequest(op: "settings")
	public static let terminals = HubRequest(op: "terminals")
	/// The user's prefix and key table, of the tmux server of that terminal.
	public static func bindings(of terminal: String) -> Self { .init(op: "terminal", do: "bindings", terminal: terminal) }

	/// A new tmux window in that folder; answers `{terminal}`.
	public static func startTerminal(in cwd: String) -> Self { .init(op: "terminal", cwd: cwd, do: "start") }
	public static func rename(_ terminal: String, to name: String) -> Self { .init(op: "terminal", name: name, do: "rename", terminal: terminal) }
	/// Closes it only while it has exactly these panes, each with its process: what was asked about is what ends.
	/// Only with exactly these panes, each with its process: the computer compares them in the same tmux command.
	public static func close(_ terminal: String, panes: [Terminal.Pane.Named]) -> Self { .init(op: "terminal", do: "close", terminal: terminal, panes: panes) }
	/// One tmux command on that pane, while it runs that process; the PC puts in the target.
	public static func command(_ command: String, on pane: Terminal.Pane) -> Self { .init(op: "terminal", do: "command", pane: pane.named, command: command) }
	public static func lines(of view: String, from: Int, to: Int) -> Self { .init(op: "lines", v: view, from: from, to: to) }
	/// A folder's entries, in pieces (`Connection.pieces`).
	public static func list(_ path: String) -> Self { .init(op: "list", path: path) }
	/// A file's bytes, in pieces; none while `have` still holds, and those after `part` while that does.
	public static func read(_ path: String, have: FileFacts?, part: FileStart? = nil) -> Self { .init(op: "read", path: path, have: have, part: part) }
	/// Gives up the list or read of that request.
	public static func stop(reading id: String) -> Self { .init(op: "stop", read: id) }
	/// The `index`th picture of an entry of a session that is open, its longer side at most `most` pixels, in pieces.
	public static func picture(_ index: Int, of entry: String, in pid: Int, most: Int) -> Self { .init(op: "read", pid: pid, entry: entry, index: index, most: most) }
	/// The picture in a file.
	public static func picture(_ path: String, most: Int) -> Self { .init(op: "read", path: path, most: most) }
	/// What is at these paths.
	public static func stat(_ paths: [String]) -> Self { .init(op: "stat", paths: paths) }
	/// Tells of the file or folder as it changes, until unwatched by the path asked or answered; answers its facts now.
	public static func watch(_ path: String) -> Self { .init(op: "watch", path: path) }
	public static func unwatch(_ path: String) -> Self { .init(op: "unwatch", path: path) }
	/// Drops what the user pinned for the agents of a session, by when it was pinned: a pin dropped already is dropped
	/// once, whoever asked first. Where the features have `pins`.
	public static func unpin(_ pid: Int, at: Double) -> Self { .init(op: "unpin", pid: pid, at: at) }

	public static func answer(_ pid: Int, _ response: JSONValue) -> Self { .init(op: "answer", pid: pid, response: response) }
	public static func start(in cwd: String, resuming sessionId: String? = nil, as agent: AgentOffer? = nil) -> Self {
		.init(op: "start", cwd: cwd, sessionId: sessionId, agent: agent?.id)
	}
	/// A session of its own that goes on with a copy of that conversation, of another agent than Omoi Agent.
	public static func start(in cwd: String, forking sessionId: String) -> Self { .init(op: "start", cwd: cwd, fork: sessionId) }
	/// The agents the computer knows (`AgentOffer`s).
	public static let agents = HubRequest(op: "agents")
	public static func stats(over range: StatsRange) -> Self { .init(op: "stats", range: range.rawValue) }
	/// What iOS tells of a crash, as it is. The same name twice is the same report.
	public static func report(_ name: String, _ text: String) -> Self { .init(op: "report", name: name, value: .string(text)) }
	/// Ends it only while it still shows that conversation.
	public static func end(_ pid: Int, showing sessionId: String?) -> Self { .init(op: "end", pid: pid, sessionId: sessionId) }
	/// Another conversation supervises this one from now on, or none does.
	public static func supervise(_ conversation: String, by supervisor: String?, prior: String?) -> Self {
		.init(op: "supervise", conversation: conversation, supervisor: supervisor, prior: prior)
	}
	/// The answer of that time was read.
	public static func seen(_ conversation: String, _ at: Double) -> Self { .init(op: "seen", sessionId: conversation, at: at) }
	public static func set(_ setting: String, to value: JSONValue) -> Self { .init(op: "set", setting: setting, value: value) }
	/// Sets an account aside, for good or until then; for all models or one family.
	public static func hold(_ provider: String, _ credentialId: Int, until: Date? = nil, family: String? = nil) -> Self {
		.init(op: "hold", provider: provider, credentialId: credentialId, held: true, until: until.map { ($0.timeIntervalSince1970 * 1000).rounded() }, family: family)
	}
	public static func release(_ provider: String, _ credentialId: Int, family: String? = nil) -> Self {
		.init(op: "hold", provider: provider, credentialId: credentialId, held: false, family: family)
	}
	/// Sessions use this account; the others of its provider are set aside.
	public static func use(_ provider: String, _ credentialId: Int) -> Self { .init(op: "use", provider: provider, credentialId: credentialId) }
	public static func signOut(_ provider: String, _ credentialId: Int) -> Self { .init(op: "signOut", provider: provider, credentialId: credentialId) }
	/// The providers an account can be added of, as /login offers them.
	public static let providers = HubRequest(op: "providers")
	/// Adds an account by its provider's sign-in, or a key; answers `Adding`, and the steps come as frames.
	public static func add(_ provider: String, signingIn: Bool, accepted: Bool = false, own: Bool = false, key: String? = nil) -> Self {
		.init(op: "add", provider: provider, accepted: accepted, how: signingIn ? "signIn" : "key", own: own ? true : nil, key: key)
	}
	/// What the user typed or pasted for step `n` of a sign-in.
	public static func reply(_ signIn: String, step n: Int, _ text: String) -> Self { .init(op: "signInReply", signIn: signIn, n: n, text: text) }
	public static func cancel(_ signIn: String) -> Self { .init(op: "signInCancel", signIn: signIn) }
	/// Forgets the rate limits OMP waits out; holds stay.
	public static func unblock(_ provider: String, _ credentialId: Int) -> Self { .init(op: "unblock", provider: provider, credentialId: credentialId) }
}

// MARK: Answers

/// A provider an account can be added of.
public struct Provider: Codable, Hashable, Sendable, Identifiable {
	public var id: String
	public var name: String
	public var signIn: Bool
	/// It takes a plain API key too.
	public var key: Bool
	/// What signing in puts at risk; shown, and accepted, first.
	public var warning: String?
}

/// An account being added: its steps come as `SignInStep` frames.
public struct Adding: Decodable, Sendable { public var signIn: String }

/// One step of adding an account, as the computer's sign-in comes to it.
public struct SignInStep: Codable, Hashable, Sendable {
	public enum Kind: String, Codable, Sendable {
		/// A page to open.
		case open
		/// Words while it waits, such as a code to type on another page.
		case progress
		/// The code, or the address the browser ended on, to paste back.
		case paste
		/// A question; `choices` when it is one of them.
		case ask
		case done
		case failed
	}

	public struct Added: Codable, Hashable, Sendable {
		public var provider: String
		public var credentialId: Int?
		public var label: String
	}

	public var kind: Kind
	public var url: String?
	public var instructions: String?
	public var message: String?
	public var placeholder: String?
	/// Typed hidden, as a key is.
	public var secret: Bool?
	public var allowEmpty: Bool?
	public var choices: [String]?
	public var account: Added?
	public var reason: String?
	/// It waits for what the user types.
	public var asks: Bool { kind == .paste || kind == .ask }
}

/// A step of the sign-in `signIn`, numbered from 1.
public struct SignInFrame: Decodable, Sendable {
	public var signIn: String
	public var n: Int
	public var step: SignInStep
}

public struct Usage: Codable, Hashable, Sendable {
	public struct Limit: Codable, Hashable, Sendable {
		public var label: String
		/// Percent left, 0 to 100.
		public var left: Double?
		public var resetsAt: Double?
		/// The models it is for, when it is not for all of them.
		public var family: String?
	}

	public struct Hold: Codable, Hashable, Sendable {
		/// Epoch milliseconds; nil lasts until it is released.
		public var until: Double?
	}

	public struct FamilyHold: Codable, Hashable, Sendable {
		public var family: String
		public var until: Double?
	}

	public struct Block: Codable, Hashable, Sendable {
		/// A kind of model, or empty for all of them.
		public var scope: String
		public var until: Double
	}

	public struct Account: Codable, Hashable, Sendable, Identifiable {
		public var provider: String
		public var label: String
		public var credentialId: Int?
		/// An API key rather than a sign-in.
		public var isKey: Bool?
		/// Set aside by hand: no session uses it, until then or until it is released.
		public var hold: Hold?
		/// Set aside for one family of models.
		public var familyHolds: [FamilyHold]?
		/// Rate limits that OMP waits out.
		public var blocks: [Block]?
		public var problem: String?
		public var limits: [Limit]
		public var held: Bool { hold != nil }

		public var id: String { "\(provider)/\(credentialId.map(String.init) ?? label)" }
	}

	/// Epoch milliseconds of the check.
	public var at: Double
	public var accounts: [Account]
}

public enum StatsRange: String, CaseIterable, Sendable {
	case today = "24h", week = "7d", month = "30d", all
}

public struct Stats: Codable, Hashable, Sendable {
	public struct Share: Codable, Hashable, Sendable {
		public var name: String
		public var cost: Double
		public var tokens: Double
	}

	public struct Point: Codable, Hashable, Sendable {
		public var at: Double
		public var cost: Double
	}

	public var cost: Double
	public var requests: Int
	public var tokens: Double
	/// 0 to 1.
	public var cacheRate: Double
	public var models: [Share]
	public var projects: [Share]
	public var series: [Point]
}

public struct RecentWork: Codable, Hashable, Sendable {
	public struct Project: Codable, Hashable, Sendable {
		public var cwd: String
		public var at: Double
		/// Its sessions, each counting half as much per week since; none from an older computer.
		public var uses: Double?
		/// Its last conversation.
		public var sessionId: String?
		public var title: String?
	}

	public struct Saved: Codable, Hashable, Sendable {
		public var sessionId: String
		/// The agent whose conversation it is; nil for Omoi Agent.
		public var agent: String?
		public var title: String
		public var cwd: String
		public var at: Double
	}

	public var projects: [Project]
	public var sessions: [Saved]
}

public struct Started: Decodable, Sendable { public var pid: Int }

/// Folders of the computer, whole paths, at most 200.
public struct Folders: Decodable, Sendable { public var folders: [String] }

public struct StartedTerminal: Decodable, Sendable { public var terminal: Terminal }

/// Where tmux has the keys after a command: its window, and its pane with the process there.
public struct Commanded: Decodable, Sendable {
	public var terminal: String
	public var pane: Terminal.Pane.Named
}

public struct Setting: Codable, Hashable, Sendable, Identifiable {
	public struct Credential: Codable, Hashable, Sendable { public var set: Bool }

	public struct Choice: Codable, Hashable, Sendable, Identifiable {
		public var value: String
		public var label: String
		public var description: String?
		public var id: String { value }
	}

	public var id: String
	public var type: String
	public var label: String?
	public var description: String?
	public var tab: String?
	public var group: String?
	public var choices: [Choice]?
	/// It has another value than omp comes with.
	public var changed: Bool?
	/// What it puts at risk.
	public var warning: String?
	public var value: JSONValue?
	/// Only whether it is set; the value never leaves the PC.
	public var credential: Credential?
}
