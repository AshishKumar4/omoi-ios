import OmpKit
import SwiftUI

/// The app: its three places at the thumb, and above them, on the first, the way to start something.
struct MainTabs: View {
	let remote: Remote
	@State var place = Place.sessions
	@State private var path: [Stop] = []
	@State private var showing: Sheet?

	enum Place { case sessions, usage, settings }

	private enum Sheet: Identifiable {
		case start, agents
		var id: Self { self }
	}

	var body: some View {
		TabView(selection: $place) {
			Tab("Sessions", systemImage: "square.stack.fill", value: Place.sessions) {
				HomeStage(remote: remote, path: $path) { place = .usage }
			}
			.badge(Attention.all(of: remote).count + remote.listed.count { $0.section == .replied })
			Tab("Usage", systemImage: "gauge.with.needle.fill", value: Place.usage) { UsageScreen(remote: remote) }
			Tab("Settings", systemImage: "gearshape.fill", value: Place.settings) { SettingsScreen(remote: remote) }
		}
		.tabBarMinimizeBehavior(.onScrollDown)
		.tabViewBottomAccessory(isEnabled: path.isEmpty && place == .sessions) { startBar }
		.overlay(alignment: .top) { if path.isEmpty { IslandWings(remote: remote) { showing = .agents } } }
		// Over a conversation, it has its place below that one's own; the list of sessions shows it itself.
		.overlay(alignment: .top) {
			if path.last?.pid == nil || place != .sessions {
				ReplyBanner(remotes: [remote]) { _, _ in place == .sessions && path.isEmpty } open: { open($1.pid) }.padding(.horizontal, 12)
			}
		}
		.statusBarHidden()
		.sheet(item: $showing) { sheet in
			switch sheet {
			case .start: NewSessionSheet(remote: remote) { open($0) }
			case .agents: AgentsScreen(remote: remote, session: nil, first: nil) { open($0, agents: true) }
			}
		}
		.sensoryFeedback(.selection, trigger: place)
		// The PC tells its terminals once it can; one without them shows none.
		.onAppear { remote.followsTerminals = true }
	}

	private func open(_ pid: Int, agents: Bool = false) {
		showing = nil
		place = .sessions
		remote.opensAgents = agents ? pid : nil
		path = [.session(pid)]
	}

	private var startBar: some View {
		Button { showing = .start } label: {
			HStack(spacing: 11) {
				Image(systemName: "plus").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.inverse).frame(width: 28, height: 28).background(Color.accent, in: .circle)
				Text("Start something new").font(.text(15.5, .medium)).foregroundStyle(Color.ink).lineLimit(1)
				Spacer(minLength: 0)
			}
			.padding(.horizontal, 12)
			.frame(maxHeight: .infinity)
			.contentShape(.rect)
		}
		.buttonStyle(.plain)
		.disabled(!remote.isCurrent)
	}
}
