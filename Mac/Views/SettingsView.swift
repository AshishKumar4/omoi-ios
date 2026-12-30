import OmpKit
import SwiftUI

/// How the app looks, and which computers it reaches.
struct SettingsView: View {
	let desk: Desk

	var body: some View {
		TabView {
			Tab("Look", systemImage: "paintpalette") { LookTab() }
			Tab("Computers", systemImage: "desktopcomputer") { ComputersTab(desk: desk) }
			Tab("omp", systemImage: "slider.horizontal.3") { OmpSettings(desk: desk) }
		}
		.frame(width: 620, height: 520)
	}
}

private struct LookTab: View {
	@Bindable private var look = Look.shared
	@AppStorage("terminal.optionIsMeta") private var optionIsMeta = false

	var body: some View {
		Form {
			Picker("Appearance", selection: $look.mode) {
				Text("As the system").tag(Look.Mode.system)
				Text("Dark").tag(Look.Mode.dark)
				Text("Light").tag(Look.Mode.light)
			}
			Picker("Dark theme", selection: Binding(get: { look.dark ?? "" }, set: { look.dark = $0.isEmpty ? nil : $0 })) {
				Text("That of the computer (\(Theme.named(look.pc.dark ?? "")?.title ?? "none"))").tag("")
				ForEach(Theme.all.filter(\.isDark)) { Text($0.title).tag($0.name) }
			}
			Picker("Light theme", selection: Binding(get: { look.light ?? "" }, set: { look.light = $0.isEmpty ? nil : $0 })) {
				Text("That of the computer (\(Theme.named(look.pc.light ?? "")?.title ?? "none"))").tag("")
				ForEach(Theme.all.filter { !$0.isDark }) { Text($0.title).tag($0.name) }
			}
			Slider(value: $look.size, in: 0.75...1.4, step: 0.05) { Text("Text size") }
			Picker("Conversations show", selection: $look.detail) {
				Text("Answers, with the work between them on one line").tag(Look.Detail.steps)
				Text("Every step and thought").tag(Look.Detail.everything)
			}
			Toggle(isOn: $optionIsMeta) {
				Text("Option is Meta in terminals")
				Text("Option then sends Meta to the program, as Alt does on Linux, and writes no special characters.")
			}
		}
		.formStyle(.grouped)
	}
}

private struct ComputersTab: View {
	let desk: Desk
	@State private var hosts: [String] = []
	@State private var typed = ""
	@State private var isPairing = false
	/// A computer about to be removed, and how many messages kept for it would go with it.
	@State private var removing: (computer: Computer, unsent: Int)?

	var body: some View {
		Form {
			Section {
				ForEach(desk.computers) { computer in
					HStack {
						ConditionDot(condition: computer.condition)
						VStack(alignment: .leading, spacing: 2) {
							Text(computer.name)
							Text(address(of: computer.place)).font(.caption).foregroundStyle(.secondary)
						}
						Spacer()
						if case .away = computer.condition { Button("Try again") { Task { await computer.retry() } } }
						Button("Remove", role: .destructive) {
							Task {
								let unsent = await computer.remote.unsent()
								if unsent == 0 { await desk.remove(computer) } else { removing = (computer, unsent) }
							}
						}
					}
				}
			} header: {
				Text("Computers")
			} footer: {
				Text("Each one runs `omp remote stdio`: this Mac directly, the others through your own ssh and its settings.")
			}
			Section("Add one you reach with ssh") {
				let known = Set(desk.computers.map(\.place))
				ForEach(hosts.filter { !known.contains(.ssh($0)) }, id: \.self) { host in
					HStack {
						Text(host)
						Spacer()
						Button("Add") { Task { await desk.add(.ssh(host)) } }
					}
				}
				HStack {
					TextField("Host, or user@host", text: $typed).plainInput()
					Button("Add") {
						let host = typed.trimmingCharacters(in: .whitespaces)
						typed = ""
						Task { await desk.add(.ssh(host)) }
					}
					.disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
				}
				if !known.contains(.here) { Button("Add this Mac") { Task { await desk.add(.here) } } }
			}
			Section {
				Button("Pair a PC…") { isPairing = true }
			} footer: {
				Text("As the iPhone pairs: run `omp remote pair` on the PC, then paste its link or drop a picture of its code here.")
			}
		}
		.formStyle(.grouped)
		.confirmationDialog("Remove \(removing?.computer.name ?? "it")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
			Button("Remove and Discard", role: .destructive) { if let computer = removing?.computer { Task { await desk.remove(computer) } } }
		} message: {
			let count = removing?.unsent ?? 0
			Text(count == 1 ? "One message written for it has not reached it, and is discarded with it." : "\(count) messages written for it have not reached it, and are discarded with it.")
		}
		.task { hosts = SSHConfig.hosts() }
		.sheet(isPresented: $isPairing) { PairSheet(desk: desk) }
	}

	private func address(of place: Place) -> String {
		switch place {
		case .here: "This Mac"
		case .ssh(let host): "ssh \(host)"
		case .paired(let pc, _): "Paired, at \(pc.endpoint.host)"
		}
	}
}

/// The hosts the user named in their ssh configuration, without patterns.
enum SSHConfig {
	static func hosts(in file: URL = URL.homeDirectory.appending(path: ".ssh/config"), seen: Set<URL> = []) -> [String] {
		guard !seen.contains(file), let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
		var hosts: [String] = []
		for line in text.split(whereSeparator: \.isNewline) {
			let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
			guard let key = words.first?.lowercased() else { continue }
			if key == "host" {
				hosts += words.dropFirst().filter { !$0.contains(where: { "*?!".contains($0) }) }
			} else if key == "include" {
				for pattern in words.dropFirst() {
					for included in files(matching: pattern) { hosts += self.hosts(in: included, seen: seen.union([file])) }
				}
			}
		}
		return hosts.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
	}

	/// What an `Include` names: relative to `~/.ssh`, with `~` and `*` as ssh reads them.
	private static func files(matching pattern: String) -> [URL] {
		let ssh = URL.homeDirectory.appending(path: ".ssh")
		let path = pattern.hasPrefix("~/") ? URL.homeDirectory.appending(path: String(pattern.dropFirst(2))) : pattern.hasPrefix("/") ? URL(filePath: pattern) : ssh.appending(path: pattern)
		guard path.lastPathComponent.contains("*") else { return [path] }
		let folder = path.deletingLastPathComponent()
		let name = path.lastPathComponent
		let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
		return names.filter { fnmatch(name, $0, 0) == 0 }.sorted().map { folder.appending(path: $0) }
	}
}
