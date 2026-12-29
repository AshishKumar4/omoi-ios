import OmpKit
import OmpRpc
import SwiftUI

/// Every setting of omp on a computer, in the order of its own settings, found by any of their words.
struct OmpSettings: View {
	let desk: Desk
	@State private var chosen: String?
	@State private var settings = Fetched<[Setting]>()
	@State private var search = ""
	@State private var problem: String?

	private var computer: Computer? { desk.computer(chosen ?? "") ?? desk.computers.first { $0.remote.isCurrent } ?? desk.computers.first }

	private var shown: [Setting] {
		let words = search.split(separator: " ")
		return (settings.value ?? []).filter { setting in
			// Without a search, those the terminal's settings show; with one, all of them.
			guard !words.isEmpty else { return setting.tab != nil }
			let text = [setting.id, setting.label, setting.description, setting.group].compactMap(\.self).joined(separator: " ")
			return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
		}
	}

	var body: some View {
		VStack(spacing: 0) {
			HStack {
				if desk.computers.count > 1 {
					Picker("Computer", selection: Binding(get: { computer?.id ?? "" }, set: { chosen = $0 })) {
						ForEach(desk.computers) { Text($0.name).tag($0.id) }
					}
					.labelsHidden()
					.frame(maxWidth: 200)
				}
				TextField("Search the settings", text: $search).textFieldStyle(.roundedBorder)
			}
			.padding(14)
			Form {
				if let problem { Text(problem).foregroundStyle(.red) }
				if settings.value == nil {
					FetchState(fetched: settings)
				} else {
					let tabs = Dictionary(grouping: shown) { $0.tab ?? "" }
					ForEach(order(of: shown), id: \.self) { tab in
						Section(tab.isEmpty ? "Not in the terminal's settings" : tab.capitalized) {
							ForEach(tabs[tab] ?? []) { SettingLine(setting: $0, save: save) }
						}
					}
				}
			}
			.formStyle(.grouped)
		}
		.task(id: "\(computer?.id ?? "")\(computer?.remote.isCurrent == true)") {
			settings.clear()
			if let computer, computer.remote.isCurrent { await settings.load(.settings, from: computer.remote) }
		}
	}

	/// The tabs in the order their first setting comes.
	private func order(of settings: [Setting]) -> [String] {
		settings.reduce(into: []) { order, setting in if !order.contains(setting.tab ?? "") { order.append(setting.tab ?? "") } }
	}

	private func save(_ setting: Setting, _ value: JSONValue) async {
		guard let computer else { return }
		do {
			_ = try await computer.remote.ask(.set(setting.id, to: value))
			problem = nil
		} catch { problem = error.localizedDescription }
		await settings.load(.settings, from: computer.remote)
	}
}

/// One setting with the control its kind has: a switch, a choice, or a field.
private struct SettingLine: View {
	let setting: Setting
	let save: (Setting, JSONValue) async -> Void
	@State private var text = ""

	private var name: String { setting.label ?? setting.id }

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			control
			if let warning = setting.warning { Label(warning, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Color.attention) }
			if let description = setting.description { Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
		}
		.contextMenu {
			if setting.changed == true { Button("Back to the Default") { Task { await save(setting, .null) } } }
			Button("Copy Its Name") { Platform.copy(setting.id) }
		}
		.onAppear { text = setting.shownValue }
		.onChange(of: setting.shownValue) { text = setting.shownValue }
	}

	private var title: some View {
		HStack(spacing: 6) {
			Text(name)
			if setting.changed == true { Circle().fill(Color.attention).frame(width: 6, height: 6).accessibilityLabel("changed") }
		}
	}

	@ViewBuilder private var control: some View {
		if let credential = setting.credential {
			LabeledContent { Text(credential.set ? "Set" : "Not set") } label: { title }
		} else if setting.type == "boolean" {
			Toggle(isOn: Binding(get: { setting.value?.bool ?? false }, set: { on in Task { await save(setting, .bool(on)) } })) { title }
		} else if setting.takesOneChoice, let choices = setting.choices {
			Picker(selection: Binding(get: { setting.shownValue }, set: { chosen in Task { await save(setting, setting.value(of: chosen)) } })) {
				if !choices.contains(where: { $0.value == setting.shownValue }) { Text(setting.shownValue.isEmpty ? "Default" : setting.shownValue).tag(setting.shownValue) }
				ForEach(choices) { Text($0.label).tag($0.value) }
			} label: { title }
		} else if setting.type == "string" || setting.type == "number" {
			LabeledContent {
				TextField("Not set", text: $text).multilineTextAlignment(.trailing).plainInput().onSubmit { Task { await save(setting, setting.value(of: text)) } }
			} label: { title }
		} else {
			LabeledContent { Text("Change it on the computer").foregroundStyle(.secondary) } label: { title }
		}
	}
}
