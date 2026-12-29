import OmpKit
import OmpRpc
import SwiftUI

/// Every session of the PC, a line or two for each: first what waits for you, then what works, then what is ready.
struct HomeStage: View {
	let remote: Remote
	@Binding var path: [Int]
	let showUsage: () -> Void
	@State private var question: Asked?
	@State private var ending: HubSession?
	@State private var problem: String?

	private struct Asked: Identifiable { let id: Int }

	/// What stands in the list. All of it is one list, so the row of a session that ends its work moves and stays the
	/// same row; a new one would drop the touch that is on it.
	private enum Line: Identifiable {
		case title(String, Int, Color)
		case attention(Attention)
		case usage
		case session(HubSession)

		var id: AnyHashable {
			switch self {
			case .title(let text, _, _): text
			case .attention(let it): it.id
			case .usage: "usage"
			case .session(let session): session.pid
			}
		}
	}

	private var lines: [Line] {
		func section(_ title: String, _ color: Color, _ lines: [Line]) -> [Line] { lines.isEmpty ? [] : [.title(title, lines.count, color)] + lines }
		let ready = sessions(.idle).sorted { (remote.isNew($0) ? 0 : 1, -$0.since) < (remote.isNew($1) ? 0 : 1, -$1.since) }
		return section("Needs you", .attention, Attention.all(of: remote).map(Line.attention)) + [.usage]
			+ section("Working", .accent, sessions(.working).map(Line.session)) + section("Ready", .quiet, ready.map(Line.session))
	}

	private func sessions(_ status: HubSession.Status) -> [HubSession] { remote.sessions.filter { $0.status == status && $0.problem == nil } }

	var body: some View {
		NavigationStack(path: $path) {
			List(lines) { line in
				switch line {
				case .title(let text, let count, let color): title(text, count, color)
				case .attention(let it): attention(it).bare()
				case .usage: UsageStrip(remote: remote, show: showUsage).bare()
				case .session(let session): row(session)
				}
			}
			.listStyle(.plain)
			.listSectionSpacing(0)
			.environment(\.defaultMinListRowHeight, 1)
			.scrollContentBackground(.hidden)
			.scrollIndicators(.hidden)
			.contentMargins(.top, Stage.top, for: .scrollContent)
			.ignoresSafeArea(.container, edges: .top)
			.animation(.reveal, value: remote.sessions.map(\.pid))
			.fadesUnderEars()
			.background { backdrop }
			.overlay(alignment: .top) { band }
			.overlay { if remote.sessions.isEmpty { empty } }
			.ownHead()
			.navigationDestination(for: Int.self) { pid in
				ChatStage(remote: remote, session: remote.session(pid), startsWithAgents: remote.opensAgents == pid, go: go)
			}
			.onChange(of: path) { before, now in
				for pid in Set(before + now) { remote.look(at: pid) }
				for pid in before where !now.contains(pid) { Task { await remote.close(pid) } }
			}
			.sheet(item: $question) { QuestionSheet(remote: remote, pid: $0.id) }
			.confirmationDialog("End \(ending?.label.name ?? "this session")?", isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }), titleVisibility: .visible, presenting: ending) { session in
				Button("End session", role: .destructive) { act { _ = try await remote.ask(.end(session.pid, showing: session.sessionId)) } }
			} message: { _ in Text("It saves first. You can go on with it later from Start something new.") }
			.alert("That did not work", isPresented: .constant(problem != nil), presenting: problem) { _ in Button("OK") { problem = nil } } message: { Text($0) }
			.sensoryFeedback(.selection, trigger: path)
			.task(id: remote.isCurrent) {
				guard remote.isCurrent else { return }
				await remote.refreshUsage()
				await CrashReports.shared.deliver(to: remote)
			}
		}
	}

	private func go(_ pid: Int, agents: Bool) {
		remote.opensAgents = agents ? pid : nil
		path = [pid]
	}

	private func act(_ work: @escaping () async throws -> Void) {
		Task { do { try await work() } catch { problem = error.localizedDescription } }
	}

	private func title(_ text: String, _ count: Int, _ color: Color) -> some View {
		HStack(spacing: 7) {
			Text(text).font(.text(15, .bold)).foregroundStyle(Color.ink)
			Text("\(count)").font(.mono(13, .bold)).foregroundStyle(color).contentTransition(.numericText(value: Double(count)))
		}
		.padding(.top, 14)
		.padding(.bottom, 3)
		.padding(.horizontal, 4)
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(.isHeader)
		.bare()
	}

	/// The colors of what works now, side by side at the top.
	private var backdrop: some View {
		ZStack(alignment: .top) {
			Color.page
			let alive = sessions(.working).prefix(4).map { Color.own($0.label.name).opacity(0.3) }
			LinearGradient(colors: alive.isEmpty ? [Color.accent.opacity(0.12)] : alive.count == 1 ? [alive[0], alive[0].opacity(0.4)] : Array(alive), startPoint: .leading, endPoint: .trailing)
				.mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) }
				.frame(height: 260)
				.animation(.easeInOut(duration: 1), value: sessions(.working).map(\.pid))
		}
		.ignoresSafeArea()
	}

	private var band: some View {
		Ears(isWide: remote.runningAgents > 0) {
			ear(remote.pc.name, remote.isLate ? "reconnecting" : "live", remote.isLate ? .attention : .quiet, .leading)
		} right: {
			let count = remote.sessions.count
			ear("\(count)", count == 1 ? "session" : "sessions", .quiet, .trailing)
		}
		.ignoresSafeArea(edges: .top)
		.allowsHitTesting(false)
	}

	private func ear(_ title: String, _ note: String, _ color: Color, _ side: HorizontalAlignment) -> some View {
		VStack(alignment: side, spacing: 1) {
			Text(title).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.8)
			Text(note).font(.system(size: 11.5)).foregroundStyle(color)
		}
		.padding(side == .leading ? .leading : .trailing, 8)
		.accessibilityElement(children: .combine)
	}

	@ViewBuilder private func attention(_ item: Attention) -> some View {
		switch item {
		case .question(let session): AskCard(session: session, remote: remote, open: { go(session.pid, agents: false) }, more: { question = Asked(id: session.pid) })
		case .asks(let session, let question):
			Button { go(session.pid, agents: false) } label: { AttentionLine(icon: "questionmark", color: .attention, title: "\(session.label.name) asks on your PC", detail: question, since: session.since) }.buttonStyle(PressDown())
		case .failed(let session, let problem):
			Button { go(session.pid, agents: false) } label: { AttentionLine(icon: "exclamationmark.triangle.fill", color: .bad, title: "\(session.label.name) stopped", detail: problem, since: session.since) }.buttonStyle(PressDown())
		case .signIn(let accounts):
			Button(action: showUsage) {
				AttentionLine(icon: "person.crop.circle.badge.exclamationmark", color: .attention, title: accounts.count == 1 ? "An account needs a new sign-in" : "\(accounts.count) accounts need a new sign-in", detail: accounts.map(\.label).joined(separator: ", "))
			}
			.buttonStyle(PressDown())
		}
	}

	/// A tap opens it; what else can be done is behind a swipe to each side, or a long touch.
	private func row(_ session: HubSession) -> some View {
		Button { go(session.pid, agents: false) } label: { SessionRow(session: session, isNew: remote.isNew(session)) }
			.buttonStyle(PressDown())
			.bare()
			.swipeActions(edge: .trailing, allowsFullSwipe: false) { leave(session) }
			.swipeActions(edge: .leading) {
				if session.runningAgents > 0 { Button("Agents", systemImage: Step.Kind.agent.icon) { go(session.pid, agents: true) }.tint(.of(.magenta)) }
				if remote.isNew(session) { Button("Seen", systemImage: "checkmark") { remote.look(at: session.pid) }.tint(.accent) }
			}
			.contextMenu {
				Button("Open", systemImage: "bubble.left.and.text.bubble.right") { go(session.pid, agents: false) }
				if session.runningAgents > 0 { Button("\(session.runningAgents) agents", systemImage: Step.Kind.agent.icon) { go(session.pid, agents: true) } }
				leave(session)
			}
	}

	@ViewBuilder private func leave(_ session: HubSession) -> some View {
		if session.controllable {
			Button("End", systemImage: "power", role: .destructive) { ending = session }.tint(.bad)
			if session.status == .working { Button("Stop", systemImage: "stop.fill") { act { try await remote.interrupt(session.pid) } }.tint(.attention) }
		}
	}

	@ViewBuilder private var empty: some View {
		if remote.isCurrent {
			ContentUnavailableView("Nothing runs", systemImage: "moon.zzz", description: Text("Start something below, or run omp on your PC."))
		} else if case .refused(let message) = remote.state {
			ContentUnavailableView("Not connected", systemImage: "lock.slash", description: Text(message))
		} else if remote.state == .offline {
			ContentUnavailableView("Can’t reach your PC", systemImage: "wifi.slash", description: Text("It may be asleep or offline. The app keeps trying."))
		} else {
			ProgressView()
		}
	}
}

extension View {
	/// A row of a list with nothing of the list around it.
	fileprivate func bare() -> some View {
		listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 4, leading: Stage.side - 4, bottom: 4, trailing: Stage.side - 4))
	}
}

/// The sign of a session: its icon on the color its name has everywhere.
struct SessionSign: View {
	let label: OmpKit.Title
	var size: CGFloat = 42

	var body: some View {
		let color = Color.own(label.name)
		Group {
			if let icon = label.icon { Text(icon).font(.system(size: size * 0.5)) } else { Text(label.name.prefix(1).uppercased()).font(.system(size: size * 0.46, weight: .heavy, design: .rounded)).foregroundStyle(color) }
		}
		.frame(width: size, height: size)
		.background(LinearGradient(colors: [color.opacity(0.36), color.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: size * 0.31, style: .continuous))
		.overlay { RoundedRectangle(cornerRadius: size * 0.31, style: .continuous).strokeBorder(color.opacity(0.35), lineWidth: 0.8) }
		.accessibilityHidden(true)
	}
}

/// What is left for the sessions, a provider beside the other: of each the account with the most.
private struct UsageStrip: View {
	let remote: Remote
	let show: () -> Void

	private var left: [(id: String, left: Double)] {
		Dictionary(grouping: (remote.usage?.accounts ?? []).filter { !$0.held }, by: \.provider)
			.compactMap { provider, accounts in accounts.compactMap(\.left).max().map { (id: provider, left: $0) } }
			.sorted { UsageScreen.place($0.id) < UsageScreen.place($1.id) }
			.prefix(4).map { $0 }
	}

	var body: some View {
		if !left.isEmpty {
			Button(action: show) {
				HStack(spacing: 14) {
					ForEach(left, id: \.id) { item in
						VStack(alignment: .leading, spacing: 6) {
							HStack(alignment: .firstTextBaseline, spacing: 0) {
								Text(UsageScreen.name(item.id)).font(.text(12.5, .medium)).foregroundStyle(Color.quiet)
								Spacer(minLength: 2)
								Text("\(Int(item.left))%").font(.mono(12.5, .bold)).foregroundStyle(Bar.color(item.left))
							}
							.lineLimit(1).minimumScaleFactor(0.75)
							Bar(left: item.left).frame(height: 4)
						}
						.accessibilityElement(children: .combine)
					}
				}
				.padding(.horizontal, 14)
				.padding(.vertical, 11)
				.background(Color.card.opacity(0.6), in: .rect(cornerRadius: 16, style: .continuous))
				.contentShape(.rect)
			}
			.buttonStyle(PressDown())
			.accessibilityIdentifier("left")
		}
	}
}

struct Bar: View {
	let left: Double

	@MainActor static func color(_ left: Double) -> Color { left < 10 ? .bad : left < 25 ? .attention : .good }

	var body: some View {
		GeometryReader { space in
			Capsule().fill(Color.hair).overlay(alignment: .leading) { Capsule().fill(Self.color(left)).frame(width: max(space.size.height, space.size.width * left / 100)) }
		}
	}
}

extension HubSession {
	var kind: Step.Kind { Step.Kind(tool: doing ?? "") }
	var signIcon: String { doing == "thinking" ? "sparkles" : doing == "writing" ? "text.alignleft" : kind.icon }
	@MainActor var signColor: Color { doing == "thinking" ? .of(.magenta2) : doing == "writing" ? .accent : kind.color }
}

/// A session on two lines, three while it works: who, what now, and how far.
private struct SessionRow: View {
	let session: HubSession
	/// It finished since the owner last looked.
	let isNew: Bool

	var body: some View {
		let label = session.label
		let color = Color.own(label.name)
		let isWorking = session.status == .working
		HStack(alignment: .top, spacing: 12) {
			SessionSign(label: label, size: 42)
			VStack(alignment: .leading, spacing: 3) {
				HStack(alignment: .firstTextBaseline, spacing: 7) {
					Text(label.name).font(.text(16.5, .bold)).foregroundStyle(Color.ink)
					if isNew { Circle().fill(Color.accent).frame(width: 8, height: 8).accessibilityLabel("New") }
					Text(label.topic ?? "").font(.text(13.5)).foregroundStyle(Color.faint)
					Spacer(minLength: 0)
					Elapsed(since: session.since).font(.mono(12.5, .semibold)).foregroundStyle(isWorking ? color : .faint).layoutPriority(1)
				}
				if isWorking {
					HStack(alignment: .firstTextBaseline, spacing: 7) {
						Image(systemName: session.signIcon).font(.system(size: 11, weight: .bold)).foregroundStyle(session.signColor).frame(width: 15)
						Shimmer { Text(session.line ?? "Working").font(.text(14, .medium)).foregroundStyle(Color.ink) }
					}
				} else if let line = session.line { Text(line).font(.text(14)).foregroundStyle(isNew ? Color.ink : .quiet) }
				// Its agents can go on after its own turn.
				if isWorking || session.runningAgents > 0 { facts.padding(.top, 3) }
			}
			.lineLimit(1)
		}
		.multilineTextAlignment(.leading)
		.padding(.horizontal, 12)
		.padding(.vertical, 10)
		.background { if isWorking { Color.clear.surface(color, radius: 20) } else { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.card.opacity(0.5)) } }
		.contentShape(.rect(cornerRadius: 20))
		.accessibilityElement(children: .combine)
		.accessibilityIdentifier("session")
	}

	private var facts: some View {
		HStack(spacing: 8) {
			if let todos = session.todos, todos.count == 2, todos[0] < todos[1] {
				TodoBar(done: todos[0], all: todos[1]).frame(width: 54)
				Text("\(todos[0])/\(todos[1])").font(.mono(11.5, .semibold)).foregroundStyle(Color.quiet)
			}
			Text([session.model, session.contextPercent.map { "\($0)% full" }, session.cost.flatMap { $0 >= 0.01 ? $0.formatted(.currency(code: "USD")) : nil }].compactMap(\.self).joined(separator: " · ")).font(.text(12)).foregroundStyle(Color.faint)
			Spacer(minLength: 0)
			let agents = session.agents ?? []
			if !agents.isEmpty { HStack(spacing: -7) { ForEach(agents.prefix(3), id: \.id) { Face(name: $0.id, size: 18).background(Color.card, in: .rect(cornerRadius: 6)) } } }
			if session.runningAgents > 0 { Text("\(session.runningAgents)").font(.mono(11.5, .bold)).foregroundStyle(Color.of(.magenta)) }
		}
	}
}

/// A question, answered right here when it is one choice.
private struct AskCard: View {
	let session: HubSession
	let remote: Remote
	let open: () -> Void
	let more: () -> Void
	@State private var sent: String?
	@State private var problem: String?

	private var options: [Question.Option]? {
		guard let question = session.question, question.parts.count == 1, case .choice(let options, false, _) = question.parts[0].control, options.count <= 4 else { return nil }
		return options
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Button(action: open) {
				HStack(spacing: 8) {
					SessionSign(label: session.label, size: 34)
					VStack(alignment: .leading, spacing: 1) {
						Text(session.label.name).font(.text(15.5, .bold)).foregroundStyle(Color.ink)
						Text("asks you").font(.text(12.5, .semibold)).foregroundStyle(Color.attention)
					}
					.lineLimit(1)
					Spacer(minLength: 4)
					Elapsed(since: session.since).font(.mono(12.5, .semibold)).foregroundStyle(Color.attention)
				}
				.foregroundStyle(Color.quiet)
				.contentShape(.rect)
			}
			.buttonStyle(.plain)
			Text(session.question?.title ?? "").font(.system(size: 20, weight: .semibold)).lineSpacing(1.5).lineLimit(5)
			if let options, let question = session.question {
				VStack(spacing: 8) {
					ForEach(options) { option in
						Button { Task { await answer(question, option) } } label: {
							HStack(spacing: 10) {
								VStack(alignment: .leading, spacing: 2) {
									Text(option.label).font(.system(size: 16, weight: .semibold))
									if let detail = option.detail { Text(detail).font(.system(size: 13.5)).foregroundStyle(Color.quiet).lineLimit(2) }
								}
								Spacer(minLength: 0)
								if sent == option.id { ProgressView() }
							}
							.multilineTextAlignment(.leading)
							.padding(.horizontal, 15)
							.padding(.vertical, 12)
							.background(Color.attention.opacity(0.13), in: .rect(cornerRadius: 17, style: .continuous))
						}
						.buttonStyle(PressDown())
						.disabled(sent != nil)
					}
				}
				Button("Write my own answer", action: more).font(.meta).foregroundStyle(Color.quiet).buttonStyle(.plain)
			} else {
				Button("Answer", action: more).buttonStyle(ProminentButton())
			}
			if let problem { Text(problem).font(.meta).foregroundStyle(Color.bad) }
		}
		.padding(16)
		.surface(.attention, radius: 26)
		.sensoryFeedback(.success, trigger: sent) { _, now in now != nil }
	}

	private func answer(_ question: Question, _ option: Question.Option) async {
		guard let response = question.response(choices: [question.parts[0].id: [option.id]], texts: [:]) else { return }
		sent = option.id
		do { _ = try await remote.ask(.answer(session.pid, response)) } catch {
			problem = error.localizedDescription
			sent = nil
		}
	}
}
