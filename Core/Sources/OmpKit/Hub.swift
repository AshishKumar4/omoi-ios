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

	public var pid: Int
	public var sessionId: String?
	/// What the owner calls it: the name of its tmux window.
	public var name: String?
	/// The terminal it runs on, such as `/dev/pts/7`; in tmux, that of one of its window's panes.
	public var tty: String?
	public var title: String?
	public var project: String
	public var cwd: String?
	public var status: Status
	/// The question the session waits on.
	public var dialog: Wire.ExtensionUiRequest?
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
	/// Why its last turn failed.
	public var problem: String?
	/// Its last turn stopped on a usage limit of this provider: another of its accounts can go on.
	public var limit: Limit?
	/// The question it asks in its terminal only.
	public var asks: String?
	/// False for a session of an older omp, which can be read but not written to.
	public var controllable: Bool

	public var id: Int { pid }

	public struct Limit: Codable, Hashable, Sendable { public var provider: String }
	public var label: Title { Title(title, name: name, folder: folder) }
	/// The folder it works in.
	public var folder: String { project.split(separator: "/").last.map(String.init) ?? project }
}

/// The title of a session in its parts: `🏎️ media: Speed up image pipeline`.
public struct Title: Hashable, Sendable {
	/// An emoji or a sign of the terminal's font.
	public var icon: String?
	public var name: String
	/// What it is about.
	public var topic: String?

	public init(_ title: String?, name: String? = nil, folder: String) {
		// Only an icon tells a name from a plain title with a colon in it.
		let card = title?.wholeMatch(of: /(\S{1,8}) ([^:]{1,40}): (\S.*)/).flatMap { $0.1.contains(where: \.isASCII) ? nil : $0 }
		// The app cannot draw the private signs of a terminal font.
		icon = card.flatMap { $0.1.unicodeScalars.contains { $0.properties.generalCategory == .privateUse } ? nil : String($0.1) }
		self.name = name ?? card.map { String($0.2) } ?? title ?? folder
		topic = card.map { String($0.3) } ?? (name == nil ? nil : title)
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

/// A request to the PC itself rather than to one session.
public struct HubRequest: Encodable, Sendable {
	public var op: String
	public var pid: Int?
	public var response: JSONValue?
	public var cwd: String?
	public var sessionId: String?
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

	public static let usage = HubRequest(op: "usage")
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

	public static func answer(_ pid: Int, _ response: JSONValue) -> Self { .init(op: "answer", pid: pid, response: response) }
	public static func start(in cwd: String, resuming sessionId: String? = nil) -> Self {
		.init(op: "start", cwd: cwd, sessionId: sessionId)
	}
	public static func stats(over range: StatsRange) -> Self { .init(op: "stats", range: range.rawValue) }
	/// What iOS tells of a crash, as it is. The same name twice is the same report.
	public static func report(_ name: String, _ text: String) -> Self { .init(op: "report", name: name, value: .string(text)) }
	/// Ends it only while it still shows that conversation.
	public static func end(_ pid: Int, showing sessionId: String?) -> Self { .init(op: "end", pid: pid, sessionId: sessionId) }
	public static func set(_ setting: String, to value: JSONValue) -> Self { .init(op: "set", setting: setting, value: value) }
	/// Sets an account aside, for good or until then; for all models or one family.
	public static func hold(_ provider: String, _ credentialId: Int, until: Date? = nil, family: String? = nil) -> Self {
		.init(op: "hold", provider: provider, credentialId: credentialId, held: true, until: until.map { ($0.timeIntervalSince1970 * 1000).rounded() }, family: family)
	}
	public static func release(_ provider: String, _ credentialId: Int, family: String? = nil) -> Self {
		.init(op: "hold", provider: provider, credentialId: credentialId, held: false, family: family)
	}
	/// The accounts of the computer, every provider one signs in to, and which account each takes first.
	public static let accounts = HubRequest(op: "accounts")
	/// Sessions take this account first; the others of its provider stay, for when it runs out or is held.
	public static func use(_ provider: String, _ credentialId: Int) -> Self { .init(op: "use", provider: provider, credentialId: credentialId) }
	/// Sessions use only this account; the others of its provider are held.
	public static func useOnly(_ provider: String, _ credentialId: Int) -> Self { .init(op: "useOnly", provider: provider, credentialId: credentialId) }
	/// Adds an account by its provider's sign-in, or a key; answers `Adding`, and the steps come as frames.
	public static func add(_ provider: String, signingIn: Bool, accepted: Bool = false, own: Bool = false, key: String? = nil) -> Self {
		.init(op: "add", provider: provider, accepted: accepted, how: signingIn ? "signIn" : "key", own: own ? true : nil, key: key)
	}
	/// What the user typed or pasted for step `n` of a sign-in.
	public static func reply(_ signIn: String, step n: Int, _ text: String) -> Self { .init(op: "signInReply", signIn: signIn, n: n, text: text) }
	public static func cancel(_ signIn: String) -> Self { .init(op: "signInCancel", signIn: signIn) }
	public static func signOut(_ provider: String, _ credentialId: Int) -> Self { .init(op: "signOut", provider: provider, credentialId: credentialId) }
	/// Forgets the rate limits OMP waits out; holds stay.
	public static func unblock(_ provider: String, _ credentialId: Int) -> Self { .init(op: "unblock", provider: provider, credentialId: credentialId) }
}

// MARK: Answers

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

/// The accounts of a computer and the providers one can add an account of.
public struct Accounts: Codable, Hashable, Sendable {
	public struct Provider: Codable, Hashable, Sendable, Identifiable {
		public var id: String
		public var name: String
		public var signIn: Bool
		/// It takes a plain API key too.
		public var key: Bool
		/// What signing in puts at risk; shown, and accepted, first.
		public var warning: String?
	}

	/// Epoch milliseconds of the reading.
	public var at: Double
	public var providers: [Provider]
	public var accounts: [Usage.Account]
	public var usage: Usage { Usage(at: at, accounts: accounts) }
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
		/// An API key rather than a sign-in (`kind` from the computers that tell it).
		public var isKey: Bool?
		/// `signIn` or `key`.
		public var kind: String?
		/// Its place in the order sessions take accounts in: higher goes first.
		public var priority: Double?
		/// A new session of its provider takes this account first.
		public var inUse: Bool?
		/// Set aside by hand: no session uses it, until then or until it is released.
		public var hold: Hold?
		/// Set aside for one family of models.
		public var familyHolds: [FamilyHold]?
		/// Rate limits that OMP waits out.
		public var blocks: [Block]?
		public var problem: String?
		public var limits: [Limit]
		public var held: Bool { hold != nil }
		public var isKeyRow: Bool { kind.map { $0 == "key" } ?? (isKey == true) }
		/// Rate limits OMP waits out now.
		public var liveBlocks: [Block] { (blocks ?? []).filter { $0.until > Date.now.timeIntervalSince1970 * 1000 } }
		/// Percent left of the limit that ends first; one for some of the models counts only where there is no other.
		public var left: Double? {
			let general = limits.filter { $0.family == nil }
			return (general.isEmpty ? limits : general).compactMap(\.left).min()
		}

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
	}

	public struct Saved: Codable, Hashable, Sendable {
		public var sessionId: String
		public var title: String
		public var cwd: String
		public var at: Double
	}

	public var projects: [Project]
	public var sessions: [Saved]
}

public struct Started: Decodable, Sendable { public var pid: Int }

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
