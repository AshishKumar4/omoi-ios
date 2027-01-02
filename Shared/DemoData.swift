#if DEBUG
	import CoreGraphics
	import CoreText
	import Foundation
	import ImageIO
	import OmpKit

	/// Sessions without a PC, to look at the design.
	@MainActor enum Demo {
		/// Made-up sessions of one state of the design: home, chat, text, think, done, long, write; or a real session exported
		/// on the PC, by its path.
		/// The owner comments on a table and on a sentence of the answer, and sends both as one message.
		static func comments(in remote: Remote) {
			let notes = [
				Note(quote: "Before\tAfter\nmedia\t9 min\t2 min\nupload\t4 min\t50 s\nleaks\t40 s\t40 s\nbilling\t35 s\t35 s", text: "Two minutes for media is still long. What takes the rest?", source: "your reply"),
				Note(quote: "Nothing outside the tests has to change", text: "Good. Keep the old behaviour for the **leak test**, and write down why.", source: "your reply"),
			]
			let message: [String: Any] = ["type": "message", "id": "comments", "timestamp": Date.now.ISO8601Format(), "message": ["role": "user", "content": [["type": "text", "text": notes.message(with: "The rest is fine. Go on with the upload tests once the leak test is green.")!]]]]
			remote.demo(2, written: "[\(String(decoding: try! JSONSerialization.data(withJSONObject: message), as: UTF8.self))]")
		}

		/// Another agent's program is too old to start, and a message from another device waits for it.
		static func stopped(in remote: Remote) {
			let status = #"{"sessionId":"demo-3","can":["compact","fork","mode"],"mode":{"approval":"yolo","plan":false},"waiting":[{"text":"Go on with the upload tests.","kind":"followUp"}],"problem":"Codex 0.136.0 is too old for Omoi, which needs 0.177.1 or newer: run `npm install -g @openai/codex@latest`."}"#
			remote.demo(3, entries: "[]", status: status, reply: nil, tools: [:])
		}

		/// Hours of work in one reply, as agy writes it: words to the user, with hundreds of steps between them.
		static let hours: [(BlockKind, String)] = (1...60).flatMap { round -> [(BlockKind, String)] in
			[(.text, "**Region \(round)** is done: the pass pays off from the third long ride on.")]
				+ (1...4).flatMap { step -> [(BlockKind, String)] in [(.thinking, "Fare \(step) of region \(round) next."), (.call, "fares --region \(round) --leg \(step)")] }
		}

		/// An agent that writes one reply for hours.
		static func hours(in remote: Remote) {
			let asked = #"[{"type":"message","id":"h1","timestamp":"2026-12-30T10:00:00Z","message":{"role":"user","content":[{"type":"text","text":"Compare every regional pass, and tell me what you find as you go."}]}}]"#
			remote.demo(4, entries: asked, status: #"{"sessionId":"demo-4","title":"TOKYO: Compare the rail passes","model":{"provider":"google","id":"n","name":"Gemini 4 Neon"},"working":true}"#, reply: hours, tools: [:])
		}

		/// An agent that read pictures: a step with one, a phase with six, a message with a photo, and a chart in the reply.
		static func pictures(in remote: Remote) {
			func read(_ number: Int, _ path: String, images: Int = 1) -> String {
				let picture = #"{"type":"image","mimeType":"image/webp"}"#
				return #"{"type":"message","id":"c\#(number)","timestamp":"2026-12-30T10:0\#(number):00Z","message":{"role":"assistant","stopReason":"toolUse","content":[{"type":"toolCall","id":"k\#(number)","name":"read","arguments":{"path":"\#(path)"}}]}},{"type":"message","id":"r\#(number)","timestamp":"2026-12-30T10:0\#(number):02Z","message":{"role":"toolResult","toolCallId":"k\#(number)","toolName":"read","content":[{"type":"text","text":"Read a picture"},\#(Array(repeating: picture, count: images).joined(separator: ","))]}}"#
			}
			func said(_ id: String, _ text: String) -> String { #"{"type":"message","id":"\#(id)","timestamp":"2026-12-30T10:09:00Z","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"\#(text)"}]}}"# }
			let asked = #"{"type":"message","id":"p0","timestamp":"2026-12-30T10:00:00Z","message":{"role":"user","content":[{"type":"text","text":"Why does the loss jump here?"},{"type":"image","mimeType":"image/webp"}]}}"#
			let entries = [
				asked, read(1, "plots/loss.png"), said("s1", "The jump is at step 400, where the rate drops. I compare it with the other runs."),
				read(2, "plots/a.png"), read(3, "plots/b.png", images: 4), read(4, "plots/c.png"),
				said("s2", "All of them jump there. With a floor of 0.02 it is gone:\\n\\n![The loss with a floor, by step](/home/a/media/plots/floor.png)\\n\\nThe chart is in [floor.png](plots/floor.png), the schedule in [the paper](https://example.com/schedule)."),
			]
			remote.demo(features: remote.features.union(["pictures"]).sorted(), home: "/home/a")
			remote.demoPictures = { name in
				let many = ["r3": 4][name] ?? 1
				return (0..<many).map { chart(seed: name.utf8.reduce($0) { ($0 * 31 + Int($1)) % 97 }, size: name == "p0" ? CGSize(width: 300, height: 560) : CGSize(width: 960, height: 600)) }
			}
			remote.demo(2, entries: "[\(entries.joined(separator: ","))]", status: #"{"sessionId":"demo-2","title":"media: The jump in the loss","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"}}"#, reply: nil, tools: [:])
		}

		/// A line that falls, on a grid, as a plot an agent reads.
		static func chart(seed: Int, size: CGSize) -> Data {
			guard let space = CGColorSpace(name: CGColorSpace.sRGB),
				let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
			else { return Data() }
			context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
			context.fill(CGRect(origin: .zero, size: size))
			context.setStrokeColor(CGColor(srgbRed: 0.86, green: 0.88, blue: 0.91, alpha: 1))
			for line in 1..<8 {
				let (x, y) = (size.width * CGFloat(line) / 8, size.height * CGFloat(line) / 8)
				context.strokeLineSegments(between: [CGPoint(x: x, y: 0), CGPoint(x: x, y: size.height), CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y)])
			}
			context.setStrokeColor(CGColor(srgbRed: 0.1, green: 0.42, blue: 0.85, alpha: 1))
			context.setLineWidth(5)
			context.move(to: CGPoint(x: 0, y: size.height * 0.9))
			for step in 1...60 {
				let along = Double(step) / 60
				let jump = along > 0.4 && along < 0.55 ? 0.16 : 0
				let wave = 0.02 * sin(along * Double(20 + seed % 17) + Double(seed))
				context.addLine(to: CGPoint(x: size.width * along, y: size.height * (0.12 + 0.78 * exp(-3.2 * along) + jump + wave)))
			}
			context.strokePath()
			let data = NSMutableData()
			guard let picture = context.makeImage(), let into = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return Data() }
			CGImageDestinationAddImage(into, picture, nil)
			CGImageDestinationFinalize(into)
			return data as Data
		}

		/// The files of the made-up computer, by their whole paths.
		static let files: [String: Data] = {
			let pool = """
				import { createPool, type Pool } from "sharp-pool";

				/** One pool for every test file: starting one took seven of the nine minutes. */
				let shared: Pool | undefined;

				export async function sharedPool(): Promise<Pool> {
					shared ??= await createPool({ size: 8 });
					return shared;
				}

				/** Between tests: what a test left in the pool goes, the workers stay. */
				export async function resetPool(): Promise<void> {
					await shared?.drain();
				}

				export async function closePool(): Promise<void> {
					await shared?.close();
					shared = undefined;
				}

				/** The leak test counts live workers: it keeps a pool of its own. */
				export async function ownPool(size = 2): Promise<Pool> {
					return createPool({ size });
				}
				"""
			let report = """
				# Faster media tests

				The media tests took **9 minutes**. Every test file started its own `sharp` worker pool, and starting the pools took seven of them. One shared pool does the same work.

				| Suite | Before | After |
				|---|---:|---:|
				| media | 9 min 2 s | 1 min 51 s |
				| upload | 4 min | 50 s |
				| leak | 40 s | 40 s |

				## What changed

				- `pool.ts` keeps one pool for every file, and resets it between tests
				- The leak test keeps a pool of its own: it counts live workers

				```ts
				export async function sharedPool(): Promise<Pool> {
				  shared ??= await createPool({ size: 8 });
				  return shared;
				}
				```

				> The timings are in [timings.csv](timings.csv), and as a PDF in [timings.pdf](timings.pdf).
				"""
			let timings = "suite,before (s),after (s),files\nmedia,542,111,38\nupload,240,50,12\nleak,40,40,1\nbilling,35,35,9\n"
			return [
				"/home/a/media/REPORT.md": Data(report.utf8),
				"/home/a/media/pool.ts": Data(pool.utf8),
				"/home/a/media/packages/media/test/pool.ts": Data(pool.utf8),
				"/home/a/media/timings.csv": Data(timings.utf8),
				"/home/a/media/timings.pdf": pdf([
					["Faster media tests", "The media tests took nine minutes.", "Every test file started its own worker pool.", "One shared pool does the same work in 1 min 51 s.", "", "Suite        Before       After", "media        9 min 2 s    1 min 51 s", "upload       4 min        50 s", "leak         40 s         40 s"],
					["What is left", "The upload suite still starts a browser for each file.", "A shared browser would save about half a minute more.", "Nothing else is slower than before."],
				]),
			]
		}()

		/// The folders of the made-up computer, by their whole paths.
		static let folders: [String: [FileEntry]] = {
			let day = Date.now.timeIntervalSince1970 * 1000 - 3_600_000
			let file = { (name: String, size: UInt64, hoursAgo: Double) in FileEntry(name: name, kind: .file, size: size, mtime: day - hoursAgo * 3_600_000, link: false) }
			let folder = { (name: String, hoursAgo: Double) in FileEntry(name: name, kind: .folder, size: 4096, mtime: day - hoursAgo * 3_600_000, link: false) }
			return [
				"/home/a/media": [
					folder("packages", 2), folder("docs", 40), folder(".git", 0.2), file(".env", 212, 300), file("REPORT.md", 1204, 0.1), file("pool.ts", 702, 0.3),
					file("timings.pdf", 18_330, 0.1), file("timings.csv", 96, 0.1), file("package.json", 1_812, 50), file("bun.lock", 284_112, 50), file("README.md", 3_905, 700),
				],
				"/home/a/media/packages": [folder("media", 2), folder("upload", 30)],
				"/home/a/media/packages/media": [folder("src", 5), folder("test", 2), file("package.json", 640, 90)],
				"/home/a/media/packages/media/test": [file("pool.ts", 702, 0.3), file("resize.test.ts", 4_210, 2), file("leak.test.ts", 1_980, 2)],
			]
		}()

		/// A PDF of these pages, each a title and its lines, as the system writes one.
		static func pdf(_ pages: [[String]]) -> Data {
			let data = NSMutableData()
			var box = CGRect(x: 0, y: 0, width: 612, height: 792)
			guard let consumer = CGDataConsumer(data: data as CFMutableData), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
			for lines in pages {
				context.beginPDFPage(nil)
				var y = 720.0
				for (index, line) in lines.enumerated() {
					let font = CTFontCreateWithName("Helvetica" as CFString, index == 0 ? 24 : 14, nil)
					let text = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
					context.textPosition = CGPoint(x: 72, y: y)
					CTLineDraw(text, context)
					y -= index == 0 ? 44 : 24
				}
				context.endPDFPage()
			}
			context.closePDF()
			return data as Data
		}

		static func remote(_ name: String) -> Remote {
			let now = Date.now.timeIntervalSince1970 * 1000
			let ago = { (minutes: Double) in now - minutes * 60_000 }
			let list = """
				[{"pid":1,"name":"checkout","title":"💳 checkout: Fix the retry bug","project":"/home/a/storefront","status":"asking","since":\(ago(2)),"runningAgents":0,"controllable":true,"dialog":{"type":"extension_ui_request","method":"form_fields","id":"q","form":{"cards":[],"sections":[{"title":[{"text":"Retry failed payments automatically, or let the customer confirm first?"}],"fieldset":true,"blocks":[{"kind":"field","field":{"kind":"choice","name":"q","multi":false,"select":false,"other":true,"label":[],"required":false,"options":[{"value":"Customer confirms first","label":[{"text":"Customer confirms first: sends an email with a payment link"}],"checked":false,"disabled":false},{"value":"Retry automatically","label":[{"text":"Retry automatically: up to 3 times in 24 hours"}],"checked":false,"disabled":false}]}}]}]}}},
				{"pid":2,"sessionId":"demo-2","name":"media","title":"🏎️ media: Speed up image pipeline","doing":"bash","output":"✓ resize keeps the aspect ratio\\n212 of 340 passed","model":"Opus 5.6","contextPercent":41,"cost":3.42,"todos":[2,5],"todo":"Move the suite to one shared pool","agents":[{"id":"PoolFinder","name":"scout"},{"id":"CiTimings","name":"scout"},{"id":"FixtureShrinker","name":"task"}],"project":"/home/a/media","status":"working","since":\(ago(4.2)),"runningAgents":3,"controllable":true,"line":"Run the media tests with the shared pool"},
				{"pid":3,"agent":"codex","sessionId":"demo-3","name":"mist","title":"🌫️ mist: Noise schedule sweep","doing":"thinking","model":"GPT 6.2 Astra","contextPercent":78,"cost":21.07,"project":"/home/a/mist","status":"working","since":\(ago(68)),"runningAgents":0,"controllable":true,"line":"Epoch 14 of 40, validation loss 0.0412"},
				{"pid":4,"agent":"agy","title":"🚄 TOKYO: Compare the rail passes","doing":"web_search","model":"Gemini 4 Neon","contextPercent":12,"project":"/home/a/trips","status":"working","since":\(ago(0.7)),"runningAgents":1,"controllable":true,"line":"Looking up JR East regional passes"},
				{"pid":5,"sessionId":"demo-5","supervisedBy":"demo-2","name":"storefront","title":"🧾 storefront: Rename the billing module","model":"Opus 5.6","contextPercent":63,"cost":5.8,"project":"/home/a/storefront","status":"idle","since":\(ago(18)),"runningAgents":0,"controllable":true,"line":"Done. 14 files changed and every test passes.","reply":{"at":\(ago(18)),"text":"Done. The billing module is now called **payments**: 14 files changed and every test passes."}},
				{"pid":6,"title":"💶 BUDGET: Move the trip sheet to euros","model":"Sonnet 5.6","contextPercent":22,"project":"/home/a/trips","status":"idle","since":\(ago(130)),"runningAgents":0,"controllable":true,"line":"Totals now use euros."},
				{"pid":7,"name":"linux","title":"🐧 linux: Clean up the dotfiles","model":"Opus 5.6","contextPercent":9,"project":"/home/a/dotfiles","status":"idle","problem":"Antigravity CLI is not signed in. Run `agy` in a desktop terminal and sign in with Google.","since":\(ago(300)),"runningAgents":0,"controllable":true,"line":"Removed three unused aliases."},
				{"pid":8,"name":"headset","title":"🥽 headset: Find the lens distortion","project":"/home/a/headset","status":"idle","since":\(ago(1500)),"runningAgents":0,"controllable":false}]
				"""
			let ahead = { (hours: Double) in now + hours * 3_600_000 }
			let usage = """
				{"at":0,"accounts":[
				{"provider":"anthropic","label":"ana@example.com","credentialId":1,"limits":[{"label":"5 hours","left":84,"resetsAt":\(ahead(3.2))},{"label":"Week","left":71,"resetsAt":\(ahead(90))},{"label":"7 Day (Fable)","family":"fable","left":12,"resetsAt":\(ahead(90))}],"familyHolds":[{"family":"fable"}]},
				{"provider":"anthropic","label":"studio@example.com","credentialId":2,"hold":{"until":\(ahead(13))},"limits":[{"label":"5 hours","left":100},{"label":"Week","left":38,"resetsAt":\(ahead(31))}]},
				{"provider":"anthropic","label":"old@example.com","credentialId":3,"hold":{},"problem":"The sign-in expired.","limits":[]},
				{"provider":"anthropic","label":"key ending in 4f2a","credentialId":4,"isKey":true,"hold":{},"limits":[]},
				{"provider":"openai-codex","label":"ana@example.com","credentialId":5,"blocks":[{"scope":"","until":\(ahead(1.4))}],"limits":[{"label":"5 hours","left":0,"resetsAt":\(ahead(1.4))},{"label":"Week","left":46,"resetsAt":\(ahead(60))}]},
				{"provider":"antigravity-cli","label":"ana@example.com","credentialId":6,"limits":[{"label":"Gemini 5 hours","left":93,"resetsAt":\(ahead(4))},{"label":"Gemini week","left":88,"resetsAt":\(ahead(120))},{"label":"Claude and GPT 5 hours","left":100,"family":"Claude and GPT"},{"label":"Claude and GPT week","left":99,"family":"Claude and GPT","resetsAt":\(ahead(140))}]},
				{"provider":"antigravity-cli","label":"studio@example.com","credentialId":7,"problem":"Signed out of Google","limits":[]}]}
				"""
			let turns = ProcessInfo.processInfo.environment["OMP_TURNS"].flatMap(Double.init)
			let remote = Remote(
				demo: try! JSONDecoder().decode([HubSession].self, from: Data(list.utf8)).filter { !name.hasPrefix("/") && turns == nil || $0.pid == 2 }, usage: try! JSONDecoder().decode(Usage.self, from: Data(usage.utf8)))
			remote.demo(features: ["folders", "supervise", "agents", "files"], home: "/home/a")
			// The files of the media project, as its conversation names them.
			remote.demoFile = { path in (path: path, data: files[path], isFolder: folders[path] != nil) }
			remote.demoFolder = { folders[$0] }
			// What the computer has under its home, for the panel of what is new.
			let folders = ["/home/a/media", "/home/a/mist", "/home/a/storefront", "/home/a/trips", "/home/a/headset", "/home/a/dotfiles", "/home/a/src", "/home/a/src/omoi", "/home/a/src/omoi-ios", "/home/a/src/omp-sync", "/home/a/src/office"]
			let recent = #"{"projects":[{"cwd":"/home/a/media","at":\#(ago(4)),"uses":18.4,"sessionId":"demo-2","title":"🏎️ media: Speed up image pipeline"},{"cwd":"/home/a/storefront","at":\#(ago(18)),"uses":11.2,"sessionId":"demo-5","title":"🧾 storefront: Rename the billing module"},{"cwd":"/home/a/src/omoi","at":\#(ago(40)),"uses":6.3,"sessionId":"s3","title":"🧭 lists: One order for every client"},{"cwd":"/home/a/mist","at":\#(ago(68)),"uses":9.5,"sessionId":"demo-3","title":"🌫️ mist: Noise schedule sweep"},{"cwd":"/home/a/trips","at":\#(ago(130)),"uses":4.1,"sessionId":"s2","title":"💶 BUDGET: Move the trip sheet to euros"}],"sessions":[{"sessionId":"s1","title":"Rename the billing module","cwd":"/home/a/storefront","at":\#(ago(18))},{"sessionId":"s2","title":"Move the trip sheet to euros","cwd":"/home/a/trips","at":\#(ago(130))}]}"#
			remote.demoAnswer = { [unowned remote] request in
				switch request.op {
				case "recent": Data(recent.utf8)
				case "agents": Data(#"[{"id":"codex","name":"Codex"},{"id":"claude","name":"Claude Code"},{"id":"agy","name":"agy"},{"id":"pi","name":"pi"},{"id":"omp","name":"Oh My Pi","problem":"Oh My Pi is not installed."}]"#.utf8)
				case "folders":
					// Those that begin as typed; after a / that folder first, then those in it.
					request.path.map { typed in
						let path = typed.hasPrefix("~") ? "/home/a" + typed.dropFirst() : typed
						let found = folders.filter { $0.hasPrefix(path.hasSuffix("/") ? String(path.dropLast()) : path) }
						return Data((#"{"folders":["# + found.map { "\"\($0)\"" }.joined(separator: ",") + "]}").utf8)
					}
				case "usage": Data(usage.utf8)
				case "settings": ProcessInfo.processInfo.environment["OMP_SETTINGS"].flatMap { try? Data(contentsOf: URL(filePath: $0)) }
				case "providers": Data(Scripted.providers.utf8)
				case "add": Scripted.started(on: remote)
				case "signInReply": Scripted.answered(on: remote)
				case "use", "hold", "unblock", "signOut", "signInCancel", "watch", "unwatch": Data("{}".utf8)
				case "stat":
					request.paths.map { paths in
						let found = paths.map { path in files[path] != nil || Self.folders[path] != nil ? #"{"path":"\#(path)","kind":"\#(Self.folders[path] != nil ? "folder" : "file")","size":1,"mtime":0}"# : "null" }
						return Data((#"{"files":["# + found.joined(separator: ",") + "]}").utf8)
					}
				default: nil
				}
			}
			remote.demo(providers: try! JSONDecoder().decode([Provider].self, from: Data(Scripted.providers.utf8)))
			if let turns { remote.demoTurns(2, every: turns) }
			let time = { (seconds: Double) in Date.now.addingTimeInterval(seconds).ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true)) }
			let past = """
				{"type":"message","id":"p1","timestamp":"\(time(-900))","message":{"role":"user","content":[{"type":"text","text":"The media tests take 9 minutes. Find out why and fix it."}]}},
				{"type":"message","id":"p2","timestamp":"\(time(-890))","message":{"role":"assistant","content":[{"type":"thinking","thinking":"**Finding the slow part**\\nNine minutes for 340 tests is far too long. I will time each file first.","elided":900},{"type":"toolCall","id":"a","name":"bash","arguments":{"command":"bun test packages/media --timings"}},{"type":"toolCall","id":"b","name":"read","arguments":{"path":"packages/media/test/pool.ts"}},{"type":"toolCall","id":"c","name":"read","arguments":{"path":"packages/media/src/sharp.ts"}}]}},
				{"type":"message","id":"p3","timestamp":"\(time(-700))","message":{"role":"toolResult","toolCallId":"a","toolName":"bash","content":[{"type":"text","text":"340 pass\\n9m 02s"}]}},
				{"type":"message","id":"p4","timestamp":"\(time(-699))","message":{"role":"toolResult","toolCallId":"b","toolName":"read","content":[{"type":"text","text":"export const createPool"}]}},
				{"type":"message","id":"p5","timestamp":"\(time(-698))","message":{"role":"toolResult","toolCallId":"c","toolName":"read","content":[{"type":"text","text":"sharp"}]}},
				{"type":"message","id":"p6","timestamp":"\(time(-648))","message":{"role":"assistant","content":[{"type":"text","text":"Every test starts its own `sharp` worker pool, and starting the pools takes **7 of the 9 minutes**. One shared pool brings the suite to about two.\\n\\n- `pool.ts` can create the pool once and reset it between tests\\n- Nothing outside the tests has to change\\n\\nShall I make that change?"}]}}
				"""
			let running = """
				,{"type":"message","id":"r1","timestamp":"\(time(-252))","message":{"role":"user","content":[{"type":"text","text":"Yes, do it. Keep the old behaviour for the leak test."}]}},
				{"type":"message","id":"r2","timestamp":"\(time(-240))","message":{"role":"assistant","content":[{"type":"thinking","thinking":"**Keeping the leak test apart**\\nThe leak test counts live workers, so it needs a pool of its own. Everything else can share.","elided":400},{"type":"text","text":"The leak test counts live workers, so it keeps a pool of its own. Everything else moves to the shared one."},{"type":"toolCall","id":"d","name":"read","arguments":{"path":"test/leak.test.ts"}},{"type":"toolCall","id":"e","name":"grep","arguments":{"pattern":"createPool("}},{"type":"toolCall","id":"f","name":"edit","arguments":{"path":"packages/media/test/pool.ts"}}]}},
				{"type":"message","id":"r3","timestamp":"\(time(-200))","message":{"role":"toolResult","toolCallId":"d","content":[{"type":"text","text":"ok"}]}},
				{"type":"message","id":"r4","timestamp":"\(time(-199))","message":{"role":"toolResult","toolCallId":"e","content":[{"type":"text","text":"23 matches"}]}},
				{"type":"message","id":"r5","timestamp":"\(time(-180))","message":{"role":"toolResult","toolCallId":"f","toolName":"edit","content":[],"details":{"diff":" beforeAll(async () => {\\n-  pool = await createPool(8);\\n+  pool = await sharedPool();\\n });\\n+afterEach(() => pool.reset());","added":18,"removed":6}}},
				{"type":"message","id":"r6","timestamp":"\(time(-60))","message":{"role":"assistant","content":[{"type":"toolCall","id":"g","name":"bash","arguments":{"command":"bun test packages/media"}}]}}
				"""
			// What the user pinned for the agents of the media session (`/keep`).
			let pinned = Date.now.timeIntervalSince1970 * 1000
			let pins = #","pins":[{"text":"Never push to main: open a pull request and wait for the checks.","at":\#(pinned - 26 * 3_600_000)},{"text":"The leak test keeps a pool of its own. It counts live workers,\nso a shared pool would make it fail.","at":\#(pinned - 40 * 60_000)}]"#
			let status = { (working: Bool) in
				#"{"title":"Speed up image pipeline","model":{"provider":"anthropic","id":"o","name":"Opus 5.6"},"thinkingLevel":"high","thinkingLevels":["low","medium","high","xhigh"],"contextWindow":1000000,"fastMode":true,"working":\#(working),"contextPercent":41,"todos":[{"name":"Work","tasks":[{"content":"Time each test file","status":"completed"},{"content":"Find what starts the pools","status":"completed"},{"content":"Move the suite to one shared pool","status":"in_progress"},{"content":"Run the whole suite twice","status":"pending"},{"content":"Compare the timings","status":"pending"}]}],"cost":3.42,"agents":[{"id":"PoolFinder","name":"scout","status":"running","task":"Find tests that start a pool","doing":"Search for createPool in every test","tool":"grep","tools":14,"startedAt":\#(now - 95_000),"model":"anthropic/haiku-5.5","contextPercent":12},{"id":"CiTimings","name":"scout","status":"running","task":"Read the CI timings","doing":"Reading the last 20 runs","tool":"web_search","tools":6,"startedAt":\#(now - 61_000),"model":"google/gemini-4-neon","contextPercent":31},{"id":"FixtureShrinker","name":"task","status":"completed","task":"Shrink the fixtures","seconds":212,"tools":41,"cost":0.38,"model":"anthropic/sonnet-5.6"}]\#(pins)}"#
			}
			if name.hasPrefix("/") {
				// A real session, exported on the PC.
				var list = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(filePath: name))) as! [Any]
				if let take = ProcessInfo.processInfo.environment["OMP_TAKE"].flatMap(Int.init) { list = Array(list.prefix(take)) }
				let entries = String(decoding: try! JSONSerialization.data(withJSONObject: list), as: UTF8.self)
				remote.demo(2, entries: entries, status: status(ProcessInfo.processInfo.environment["OMP_WORKING"] != nil), reply: nil, tools: [:])
				return remote
			}
			switch name {
			case "long":
				let earlier = ["x", "y", "z"].map { past.replacing(#""id":""#, with: #""id":"\#($0)"#).replacing(#""toolCallId":""#, with: #""toolCallId":"\#($0)"#) }.joined(separator: ",")
				remote.demo(2, entries: "[\(earlier),\(past)\(running)]", status: status(true), reply: nil, tools: [:])
				if let wait = ProcessInfo.processInfo.environment["OMP_WRITES"].flatMap(Double.init) { remote.demoWrites(2, after: wait) }
			case "text":
				// Every kind of text there is.
				let text = """
					## What I found

					The pool starts **once for each file**. See `pool.ts` and [the docs](https://example.com/pools), which say:

					> A pool holds its workers until it is closed.

					1. Create the pool in one place
					   - reset it between tests
					   - close it at the end
					2. Give the *leak test* its own

					```ts
					export const pool = createPool({ size: 4 });
					afterAll(() => pool.close()); // the only place that closes it
					```

					| File | Before | After |
					|---|---:|---:|
					| resize.test.ts | 41 s | 6 s |
					| leak.test.ts | 12 s | 12 s |

					Shall I go on?
					"""
				let entry: [String: Any] = ["type": "message", "id": "t", "timestamp": time(-14), "message": ["role": "assistant", "content": [["type": "text", "text": text]]]]
				let json = String(decoding: try! JSONSerialization.data(withJSONObject: entry), as: UTF8.self)
				remote.demo(2, entries: "[\(past),\(json)]", status: status(false), reply: nil, tools: [:])
			case "formulas":
				// Formulas in TeX: in a paragraph, a list, a quote and a table, on lines of their own, one wider than any
				// room, one that cannot be laid out, and money and a shell's variable that only look like them.
				let text = #"""
					## The gate

					For each $k \ge 2$ the update proposes a candidate, and the step is $\Delta = z_{\text{cand}} - z_{\text{in}}$. The gate
					$$\gamma_k = \sigma\!\left(\frac{\mathrm{RMSNorm}(z_{\text{in}})^\top w_{\text{in}}(\tau_k) + \dots}{\sqrt{d}} + b(\tau_k)\right), \qquad z_{\text{new}} = z_{\text{in}} + \gamma_k\,\Delta$$
					decides how much of it is kept.

					- With $\gamma_k \to 0$ the input stays as it is
					- With $\gamma_k \to 1$ it is replaced: $z_{\text{new}} = z_{\text{cand}}$

					> The gate is $\sigma(x) = \frac{1}{1 + e^{-x}}$, so it never reaches $0$ or $1$.

					| Step | Gate | Cost |
					|---|---|---:|
					| $k = 2$ | $\gamma_2 \approx 0.31$ | $O(d^2)$ |
					| $k = 3$ | $\gamma_3 \approx 0.74$ | $O(d^2)$ |

					The loss over all steps:

					$$
					\mathcal{L} = \sum_{k=2}^{K} \left( \lVert z_{\text{new}}^{(k)} - z^{\star} \rVert_2^2 + \lambda \, \gamma_k \log \gamma_k + (1 - \gamma_k) \log (1 - \gamma_k) \right) + \beta \sum_{i=1}^{d} \left| w_{\text{in},i} \right| + \frac{\eta}{2} \sum_{k=2}^{K} \lVert b(\tau_k) \rVert^2 + \mu \sum_{k=2}^{K} \left( \gamma_k - \bar{\gamma} \right)^2
					$$

					One I could not write: $\unknownmacro{z}$. A run costs $5 and $10, with `$HOME` unset.
					"""#
				let entry: [String: Any] = ["type": "message", "id": "f", "timestamp": time(-14), "message": ["role": "assistant", "content": [["type": "text", "text": text]]]]
				let json = String(decoding: try! JSONSerialization.data(withJSONObject: entry), as: UTF8.self)
				remote.demo(2, entries: "[\(past),\(json)]", status: status(false), reply: nil, tools: [:])
			case "done": remote.demo(2, entries: "[\(past)]", status: status(false), reply: nil, tools: [:])
			case "think":
				remote.demo(
					2, entries: "[\(past),{\"type\":\"message\",\"id\":\"t\",\"timestamp\":\"\(time(-14))\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Why did it get slow in the first place?\"}]}}]",
					status: status(true), reply: [(.thinking, "**Looking at the history**\nThe pool moved into beforeAll in March, when the leak test was added. Before that, one global pool served every file")], tools: [:])
			case "write":
				remote.demo(
					2, entries: "[\(past),{\"type\":\"message\",\"id\":\"t\",\"timestamp\":\"\(time(-31))\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Why did it get slow in the first place?\"}]}}]",
					status: status(true), reply: [(.thinking, "The history has the answer. I will look at when the pool moved."), (.text, "It was the leak test. Until March, one global pool served every file. The leak test needed a clean count of workers, so pool creation moved into `beforeAll`, and from then on **every file paid for its own**.\n\nNobody noticed, because the suite had only 40 files then and each pool took a")], tools: [:])
			default:
				remote.demo(2, entries: "[\(past)\(running)]", status: status(true), reply: nil, tools: ["g": "✓ resize keeps the aspect ratio\n✓ strips metadata\n212 of 340 passed"])
			}
			// An omp that pins texts for the agents.
			remote.demo(2, commands: ["compact", "goal", "keep", "kept", "plan", "reground"])
			return remote
		}
	}
#endif
