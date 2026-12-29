import OmpKit
import OmpRpc
import SwiftUI

/// The PC, this app, and every setting of omp in the order of its own settings.
struct SettingsScreen: View {
	let remote: Remote
	@State private var settings = Fetched<[Setting]>()
	@State private var search = ""
	@State private var problem: String?

	/// What is changed most often.
	private static let often = ["tools.approvalMode", "defaultThinkingLevel", "steeringMode", "retry.modelFallback", "task.maxConcurrency", "completion.notify"]
	private static let signs: [String: (icon: String, tint: Tint)] = [
		"appearance": ("paintpalette.fill", .magenta), "context": ("circle.lefthalf.filled", .cyan), "files": ("folder.fill", .blue2), "fusion": ("atom", .magenta2), "interaction": ("hand.tap.fill", .yellow),
		"memory": ("brain.fill", .magenta), "model": ("cpu.fill", .accent), "providers": ("key.fill", .warning), "shell": ("terminal.fill", .green), "tasks": ("checklist", .blue), "tools": ("hammer.fill", .cyan2),
	]

	/// Those the terminal's settings show as well.
	private var shown: [Setting] { (settings.value ?? []).filter { $0.tab != nil } }
	private var tabs: [(id: String, settings: [Setting])] { shown.grouped(by: \.tab) }

	private var found: [Setting] {
		let words = search.split(separator: " ")
		let all = (settings.value ?? []).filter { setting in
			let text = [setting.id, setting.label, setting.description, setting.group].compactMap(\.self).joined(separator: " ")
			return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
		}
		// A name says more than a description.
		let isNamed = { (setting: Setting) in words.allSatisfy { (setting.label ?? setting.id).localizedCaseInsensitiveContains($0) } }
		return all.filter(isNamed) + all.filter { !isNamed($0) }
	}

	var body: some View {
		NavigationStack {
			List {
				if search.isEmpty { overview } else { results }
			}
			.settingsLook()
			.navigationTitle("Settings")
			.searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: shown.isEmpty ? "Search" : "Search \(shown.count) settings")
			.task(id: remote.isCurrent) { if remote.isCurrent, settings.value == nil { await load() } }
			.refreshable { await load() }
			.alert("Not changed", isPresented: .constant(problem != nil), presenting: problem) { _ in Button("OK") { problem = nil } } message: { Text($0) }
		}
	}

	@ViewBuilder private var overview: some View {
		Section {
			NavigationLink { PCPage(remote: remote) } label: {
				HStack(spacing: 13) {
					Image("Mark").resizable().frame(width: 34, height: 34)
					VStack(alignment: .leading, spacing: 2) {
						Text(remote.pc.name).font(.text(17, .bold))
						Text(remote.isLate ? "Reconnecting" : "Connected").font(.text(13.5)).foregroundStyle(remote.isLate ? Color.attention : .good)
					}
				}
				.padding(.vertical, 3)
			}
			.listRowBackground(Color.card)
		}
		Section("This app") {
			NavigationLink { LookPage() } label: { SettingsLine(icon: "circle.lefthalf.striped.horizontal", tint: .magenta, title: "Look", note: "Theme, dark or light, text size") }.listRowBackground(Color.card)
			NavigationLink { ConversationPage() } label: { SettingsLine(icon: "bubble.left.and.text.bubble.right.fill", tint: .accent, title: "Conversations", note: "How much of the work they show") }.listRowBackground(Color.card)
		}
		if settings.value == nil {
			Section { Waiting(fetched: settings).listRowBackground(Color.clear) }
		} else {
			Section("Changed most often") { ForEach(Self.often.compactMap { id in shown.first { $0.id == id } }) { SettingRow(setting: $0, isBrief: true, save: save) } }
			Section("omp on \(remote.pc.name)") {
				let changed = shown.filter { $0.changed == true }
				if !changed.isEmpty {
					NavigationLink { SettingsPage(title: "Changed by you", settings: changed, isMixed: true, save: save) } label: { SettingsLine(icon: "pencil", tint: .warning, title: "Changed by you", note: "Not what omp comes with", count: changed.count) }.listRowBackground(Color.card)
				}
				ForEach(tabs, id: \.id) { tab in
					let sign = Self.signs[tab.id] ?? ("slider.horizontal.3", .quiet)
					NavigationLink { SettingsPage(title: tab.id.capitalized, settings: tab.settings, isMixed: false, save: save) } label: {
						SettingsLine(icon: sign.icon, tint: sign.tint, title: tab.id.capitalized, note: tab.settings.grouped(by: \.group).map(\.id).filter { !$0.isEmpty }.joined(separator: ", "))
					}
					.listRowBackground(Color.card)
				}
			}
		}
	}

	@ViewBuilder private var results: some View {
		let found = found
		if found.isEmpty, settings.value != nil { ContentUnavailableView.search(text: search).listRowBackground(Color.clear) }
		ForEach(found.prefix(80).map { $0 }.grouped(by: \.tab), id: \.id) { tab in
			Section(tab.id.isEmpty ? "Not in the terminal's settings" : tab.id.capitalized) { ForEach(tab.settings) { SettingRow(setting: $0, save: save) } }
		}
	}

	private func load() async { await settings.load(.settings, from: remote) }

	private func save(_ setting: Setting, _ value: JSONValue) async {
		do { _ = try await remote.ask(.set(setting.id, to: value)) } catch { problem = error.localizedDescription }
		await load()
	}
}

extension [Setting] {
	/// In the order they come; what has no such part comes under an empty name.
	fileprivate func grouped(by part: (Setting) -> String?) -> [(id: String, settings: [Setting])] {
		var order: [String] = []
		var groups: [String: [Setting]] = [:]
		for setting in self {
			let name = part(setting) ?? ""
			if groups[name] == nil { order.append(name) }
			groups[name, default: []].append(setting)
		}
		return order.map { ($0, groups[$0]!) }
	}
}

extension View {
	fileprivate func settingsLook() -> some View {
		listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Color.page).foregroundStyle(Color.ink).environment(\.defaultMinListRowHeight, 48)
	}
}

private struct SettingsLine: View {
	let icon: String
	let tint: Tint
	let title: String
	let note: String
	var count: Int?

	var body: some View {
		HStack(spacing: 13) {
			IconTile(icon: icon, color: .of(tint), size: 32)
			VStack(alignment: .leading, spacing: 1) {
				Text(title).font(.text(16, .medium))
				Text(note).font(.text(12.5)).foregroundStyle(Color.faint).lineLimit(1)
			}
			Spacer(minLength: 0)
			if let count { Text("\(count)").font(.mono(13.5, .semibold)).foregroundStyle(Color.quiet) }
		}
	}
}

/// The settings of one kind, in groups; a tap above leads to one of them.
private struct SettingsPage: View {
	let title: String
	let settings: [Setting]
	/// Of several kinds: a group is named after its kind.
	let isMixed: Bool
	let save: (Setting, JSONValue) async -> Void

	var body: some View {
		let groups = settings.grouped { isMixed ? $0.tab?.capitalized : $0.group }
		ScrollViewReader { list in
			List {
				ForEach(groups, id: \.id) { group in
					Section(group.id) { ForEach(group.settings) { SettingRow(setting: $0, save: save) } }.id(group.id)
				}
			}
			.settingsLook()
			.safeAreaInset(edge: .top, spacing: 0) {
				if groups.count > 3 {
					ScrollView(.horizontal) {
						HStack(spacing: 7) {
							ForEach(groups.map(\.id).filter { !$0.isEmpty }, id: \.self) { name in
								Button(name) { withAnimation(.smooth) { list.scrollTo(name, anchor: .top) } }
									.font(.text(13.5, .semibold)).foregroundStyle(Color.ink).padding(.horizontal, 13).frame(height: 34).glassEffect(.regular.interactive(), in: .capsule).buttonStyle(.plain)
							}
						}
						.padding(.horizontal, 18)
						.padding(.vertical, 5)
					}
					.scrollIndicators(.hidden)
				}
			}
		}
		.background { Color.page.ignoresSafeArea() }
		.navigationTitle(title)
		.navigationBarTitleDisplayMode(.inline)
	}
}

private struct SettingRow: View {
	let setting: Setting
	/// Its name and its value, without what it is about.
	var isBrief = false
	let save: (Setting, JSONValue) async -> Void
	@State private var editing = false
	@State private var text = ""
	@State private var isOpen = false

	private var name: String { setting.label ?? setting.id }
	private var isChanged: Bool { setting.changed == true }

	var body: some View {
		VStack(alignment: .leading, spacing: 5) {
			control.font(.text(15.5, .medium))
			if let warning = setting.warning { Label(warning, systemImage: "exclamationmark.triangle.fill").font(.text(13)).foregroundStyle(Color.attention) }
			if !isBrief, let description = setting.description {
				Text(description).font(.text(13)).foregroundStyle(Color.faint).lineLimit(isOpen ? nil : 2)
					.contentShape(.rect)
					.onTapGesture { withAnimation(.reveal) { isOpen.toggle() } }
			}
		}
		.padding(.vertical, 3)
		.listRowBackground(Color.card)
		.swipeActions(edge: .trailing) { if isChanged { reset } }
		.contextMenu {
			if isChanged { reset }
			Button("Copy its name", systemImage: "doc.on.doc") { UIPasteboard.general.string = setting.id }
		}
		.alert(name, isPresented: $editing) {
			TextField("Value", text: $text)
			Button("Save") { Task { await save(setting, setting.type == "number" ? Double(text).map(JSONValue.number) ?? .string(text) : .string(text)) } }
			Button("Cancel", role: .cancel) {}
		}
	}

	private var reset: some View { Button("Default", systemImage: "arrow.uturn.backward") { Task { await save(setting, .null) } }.tint(.attention) }

	/// A dot says that it is not what omp comes with.
	private var title: some View {
		HStack(spacing: 7) {
			Text(name).foregroundStyle(Color.ink)
			if isChanged { Circle().fill(Color.attention).frame(width: 6, height: 6).accessibilityLabel("changed") }
		}
	}

	@ViewBuilder private var control: some View {
		if let credential = setting.credential {
			LabeledContent { Text(credential.set ? "Set" : "Not set") } label: { title }
		} else if setting.type == "boolean" {
			Toggle(isOn: Binding(get: { setting.value?.bool ?? false }, set: { on in Task { await save(setting, .bool(on)) } })) { title }.tint(.good)
		} else if let choices = setting.choices, !choices.isEmpty, setting.type != "array", setting.type != "record" {
			NavigationLink { ChoicePage(setting: setting, choices: choices, chosen: shown, save: save) } label: {
				LabeledContent { Text(choices.first { $0.value == shown }?.label ?? (shown.isEmpty ? "Default" : shown)).foregroundStyle(Color.quiet).lineLimit(1) } label: { title }
			}
		} else if setting.type == "string" || setting.type == "number" {
			Button {
				text = shown
				editing = true
			} label: {
				LabeledContent { Text(shown.isEmpty ? "Not set" : shown).foregroundStyle(Color.quiet).lineLimit(1) } label: { title }.contentShape(.rect)
			}
			.buttonStyle(.plain)
		} else {
			LabeledContent { Text("Change on the PC").foregroundStyle(Color.faint) } label: { title }
		}
	}

	private var shown: String {
		switch setting.value {
		case .string(let text): text
		case .number(let number): number.formatted(.number.grouping(.never))
		case .bool(let on): on ? "true" : "false"
		default: ""
		}
	}
}

/// The values a setting can have, and what each does.
private struct ChoicePage: View {
	let setting: Setting
	let choices: [Setting.Choice]
	@State var chosen: String
	let save: (Setting, JSONValue) async -> Void

	var body: some View {
		List {
			Section {
				ForEach(choices) { choice in
					Button {
						chosen = choice.value
						Task { await save(setting, setting.type == "number" ? Double(choice.value).map(JSONValue.number) ?? .string(choice.value) : .string(choice.value)) }
					} label: {
						HStack(alignment: .top, spacing: 12) {
							VStack(alignment: .leading, spacing: 3) {
								Text(choice.label).font(.text(16, choice.value == chosen ? .bold : .medium)).foregroundStyle(Color.ink)
								if let about = choice.description { Text(about).font(.text(13.5)).foregroundStyle(Color.faint) }
							}
							Spacer(minLength: 0)
							if choice.value == chosen { Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.accent) }
						}
						.padding(.vertical, 3)
						.contentShape(.rect)
					}
					.buttonStyle(.plain)
					.accessibilityAddTraits(choice.value == chosen ? .isSelected : [])
				}
				.listRowBackground(Color.card)
			} footer: { if let about = setting.description { Text(about).font(.text(13)) } }
		}
		.settingsLook()
		.sensoryFeedback(.selection, trigger: chosen)
		.navigationTitle(setting.label ?? setting.id)
		.navigationBarTitleDisplayMode(.inline)
	}
}

/// How the app is connected, and the way to end that.
private struct PCPage: View {
	let remote: Remote
	@State private var asks = false
	@Environment(AppModel.self) private var model

	var body: some View {
		List {
			Section {
				LabeledContent("Now", value: remote.isLate ? "Reconnecting" : "Connected")
				LabeledContent("Address", value: remote.pc.endpoint.host)
				if let last = remote.returns.last {
					let usual = remote.returns.sorted()[remote.returns.count / 2]
					LabeledContent("Back after opening", value: "\(last.formatted(.number.precision(.fractionLength(1)))) s, mostly \(usual.formatted(.number.precision(.fractionLength(1)))) s")
				}
			}
			.listRowBackground(Color.card)
			Section {
				Button("Disconnect this PC", role: .destructive) { asks = true }
			} footer: { Text("Removes the pairing and everything this phone kept. To connect again, run omp remote pair on the PC.").font(.text(13)) }
				.listRowBackground(Color.card)
		}
		.font(.text(15.5))
		.settingsLook()
		.navigationTitle(remote.pc.name)
		.navigationBarTitleDisplayMode(.inline)
		.confirmationDialog("Disconnect \(remote.pc.name)?", isPresented: $asks, titleVisibility: .visible) {
			Button("Disconnect", role: .destructive) { Task { await model.forget() } }
		}
	}
}

/// What a conversation shows of the work.
private struct ConversationPage: View {
	private static let kinds: [(Look.Detail, String, String)] = [
		(.everything, "Everything", "Whole thoughts, and the work of earlier turns too."),
		(.steps, "Steps", "The last turn with its thoughts and steps. Earlier ones fold to their answer."),
		(.answers, "Answers", "Only the answers. The work shows while it runs, and is one tap away after that."),
	]

	var body: some View {
		@Bindable var look = Look.shared
		List {
			Section("Show in a conversation") {
				ForEach(Self.kinds, id: \.1) { kind, name, about in
					Button { look.detail = kind } label: {
						HStack(alignment: .top, spacing: 12) {
							VStack(alignment: .leading, spacing: 3) {
								Text(name).font(.text(16, look.detail == kind ? .bold : .medium)).foregroundStyle(Color.ink)
								Text(about).font(.text(13.5)).foregroundStyle(Color.faint)
							}
							Spacer(minLength: 0)
							if look.detail == kind { Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.accent) }
						}
						.padding(.vertical, 3)
						.contentShape(.rect)
					}
					.buttonStyle(.plain)
				}
			}
			.listRowBackground(Color.card)
		}
		.settingsLook()
		.sensoryFeedback(.selection, trigger: look.detail)
		.navigationTitle("Conversations")
		.navigationBarTitleDisplayMode(.inline)
	}
}
