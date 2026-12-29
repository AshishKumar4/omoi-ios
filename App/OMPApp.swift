import OmpKit
import SafariServices
import SwiftUI

@main
struct OMPApp: App {
	@State private var model = AppModel()
	@Environment(\.scenePhase) private var phase

	@ViewBuilder private var main: some View { if let remote = model.remote { MainTabs(remote: remote) } else { PairScreen() } }

	var body: some Scene {
		WindowGroup {
			Group {
				#if DEBUG
					if let demo = ProcessInfo.processInfo.environment["OMP_DEMO"] { DemoScreen(demo) } else { main }
				#else
					main
				#endif
			}
			.environment(model)
			.task { await CrashReports.collect { model.remote } }
			.sheet(isPresented: Binding(get: { model.joinPage != nil }, set: { if !$0 { model.joinPage = nil } })) {
				if let page = model.joinPage { WebPage(url: page).ignoresSafeArea() }
			}
			.tint(.accent)
			.preferredColorScheme(Look.shared.mode.scheme)
			.onChange(of: model.remote?.theme) { _, theme in if let theme { Look.shared.pc = theme } }
			.onChange(of: phase, initial: true) { _, phase in Task { await model.phase(phase) } }
			#if DEBUG
				.task { if model.remote == nil, let link = ProcessInfo.processInfo.environment["OMP_LINK"] { await model.connect(with: link) } }
			#endif
		}
	}
}

/// The system's own browser view, so signing in works as in Safari.
struct WebPage: UIViewControllerRepresentable {
	let url: URL
	func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
	func updateUIViewController(_: SFSafariViewController, context: Context) {}
}
