import AppKit
import OmpKit
import SwiftUI
import UniformTypeIdentifiers

/// A file of a computer in a part: a slim bar with what can be done with it, and the file as it is best read. It is read
/// when the part shows it, kept, and watched while it shows: a change shows by itself, where the reader was.
struct FilePane: View {
	let computer: Computer
	let path: String
	let lines: ClosedRange<Int>?
	let part: UUID
	let workspace: Workspace
	@State private var read: FileRead?
	@State private var showsSource = false

	var body: some View {
		VStack(spacing: 0) {
			if let read {
				FileBar(read: read, computer: computer, lines: lines, showsSource: $showsSource, workspace: workspace)
				FileView(read: read, lines: lines, showsSource: showsSource)
			} else {
				ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
			}
		}
		.onAppear(perform: open)
		.onChange(of: path) { _, _ in open() }
		.onDisappear {
			read?.close()
			if workspace.reads[part] === read { workspace.reads[part] = nil }
		}
		// A folder, as a link may name one: it shows as the folder, in its place.
		.onChange(of: read?.state) { _, state in
			if case .folder(let folder)? = state { workspace.becomes(.file(computer: computer.id, path: path, lines: lines), .folder(computer: computer.id, path: folder)) }
		}
	}

	private func open() {
		read?.close()
		let opened = computer.remote.file(path)
		read = opened
		workspace.reads[part] = opened
		// The lines of a page are read in its source, where they are numbered.
		showsSource = lines != nil
	}
}

/// What can be done with a file: its source, a copy, its path, the system's ways to share it and to open it elsewhere.
private struct FileBar: View {
	let read: FileRead
	let computer: Computer
	let lines: ClosedRange<Int>?
	@Binding var showsSource: Bool
	let workspace: Workspace

	var body: some View {
		let kind = read.head == nil ? FileKind.unknown : FileView.kind(of: read)
		HStack(spacing: 8) {
			Image(systemName: FileIcons.symbol(of: kind)).foregroundStyle(Color.faint)
			let folder = Text(computer.remote.short(fileParent(path: read.path) ?? "") + "/").foregroundStyle(Color.faint)
			let name = Text(fileNameOf(path: read.path)).foregroundStyle(Color.ink).fontWeight(.semibold)
			let at = Text(lines.map { $0.count > 1 ? "  \($0.lowerBound)–\($0.upperBound)" : "  \($0.lowerBound)" } ?? "").foregroundStyle(Color.quiet)
			Text("\(folder)\(name)\(at)")
				.font(.system(size: 12.5))
				.lineLimit(1)
				.truncationMode(.head)
				.help("\(computer.remote.short(read.path)) on \(computer.name)")
			Spacer(minLength: 8)
			if case .reading(let have, let size?) = read.state, read.isAgain || read.url != nil {
				ProgressView(value: Double(have), total: Double(max(size, 1))).frame(width: 80).controlSize(.small)
			}
			if kind == .markdown || kind == .html {
				Toggle(isOn: $showsSource) { Label("Source", systemImage: "chevron.left.forwardslash.chevron.right") }
					.toggleStyle(.button).labelStyle(.iconOnly).help(showsSource ? "Show it as it reads" : "Show its source")
			}
			if let copy = FileCopy(read) {
				ShareLink(item: copy, preview: SharePreview(copy.name)) { Label("Share", systemImage: "square.and.arrow.up") }.labelStyle(.iconOnly).help("Share a copy")
			}
			Menu {
				FileMenu(read: read, computer: computer, workspace: workspace)
			} label: {
				Label("File", systemImage: "ellipsis.circle")
			}
			.menuStyle(.button)
			.menuIndicator(.hidden)
			.fixedSize()
			.help("Save a copy, copy the path, open it with another app")
		}
		.buttonStyle(.borderless)
		.padding(.horizontal, 12)
		.frame(height: 32)
		.background(Color.card.opacity(0.35))
		.overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 0.5) }
	}
}

/// What can be done with a file, in its bar's menu and the File menu alike.
struct FileMenu: View {
	let read: FileRead
	let computer: Computer
	let workspace: Workspace

	var body: some View {
		Button("Save a Copy…") { FileActions.save(read) }.disabled(read.url == nil)
		Button("Copy Path") { FileActions.copy(read.path) }
		if let url = read.url {
			Menu("Open With") {
				ForEach(FileActions.apps(for: url), id: \.self) { app in
					Button(FileManager.default.displayName(atPath: app.path)) { FileActions.open(read, with: app) }
				}
				Divider()
				Button("Default App") { FileActions.open(read, with: nil) }
			}
		}
		Divider()
		Button("Show Enclosing Folder") {
			if let folder = fileParent(path: read.path) { workspace.openAside(.folder(computer: computer.id, path: folder)) }
		}
		Button("Reload") { read.reload() }
	}
}

/// The system's ways with a file the app keeps a copy of. What leaves the app is a copy of its own, made off the main
/// actor: what another program changes is never shown as the computer's.
@MainActor enum FileActions {
	static func save(_ read: FileRead) {
		guard let url = read.url else { return }
		let panel = NSSavePanel()
		panel.nameFieldStringValue = fileNameOf(path: read.path)
		panel.canCreateDirectories = true
		panel.begin { answer in
			guard answer == .OK, let place = panel.url else { return }
			Task {
				do { try await copy(url, to: place) } catch { NSAlert(error: error).runModal() }
			}
		}
	}

	/// The copy goes where the user chose, in place of what was there: the panel asked.
	@concurrent nonisolated private static func copy(_ url: URL, to place: URL) async throws {
		try? FileManager.default.removeItem(at: place)
		try FileManager.default.copyItem(at: url, to: place)
	}

	static func copy(_ text: String) {
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(text, forType: .string)
	}

	/// The apps of this Mac that open such a file, the one it opens with first.
	static func apps(for url: URL) -> [URL] {
		let all = NSWorkspace.shared.urlsForApplications(toOpen: url)
		let first = NSWorkspace.shared.urlForApplication(toOpen: url)
		return (first.map { [$0] } ?? []) + all.filter { $0 != first }.prefix(12)
	}

	/// A copy of its own opens in `app`, or in the one the system opens such files with.
	static func open(_ read: FileRead, with app: URL?) {
		Task {
			do {
				let copy = try await read.export()
				if let app {
					_ = try await NSWorkspace.shared.open([copy], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
				} else {
					NSWorkspace.shared.open(copy)
				}
			} catch {
				NSAlert(error: error).runModal()
			}
		}
	}
}

/// The sign of a kind of file, in a list and a bar.
enum FileIcons {
	static func symbol(of kind: FileKind) -> String {
		switch kind {
		case .pdf: "doc.richtext"
		case .image: "photo"
		case .markdown, .text: "doc.text"
		case .html: "globe"
		case .table: "tablecells"
		case .code: "chevron.left.forwardslash.chevron.right"
		case .media: "play.rectangle"
		case .document: "doc"
		case .unknown: "doc.questionmark"
		}
	}

	static func symbol(of entry: FileEntry) -> String {
		switch entry.kind {
		case .folder: "folder"
		case .other: "link"
		case .file: symbol(of: fileKind(name: entry.name, head: nil))
		}
	}
}

// MARK: Folders

/// A folder of a computer in a part, as a file manager shows it: its files and folders with size and time, in the order
/// chosen, hidden ones on demand, found by typing. Read only. Return or two clicks open an entry; ⌘↑ goes up.
struct FolderPane: View {
	let computer: Computer
	let path: String
	let part: UUID
	let workspace: Workspace
	@State private var list: FolderList?
	@State private var typed = ""
	@State private var hidden = false
	@State private var order = FileOrder.name
	@State private var descending = false
	@State private var selection: FileEntry.ID?
	@FocusState private var isFiltering: Bool

	var body: some View {
		VStack(spacing: 0) {
			bar
			if let list {
				switch list.state {
				case .failed(let why) where list.entries.isEmpty: FileProblem(name: fileNameOf(path: path), why: why) { list.reload() }
				case .reading(let count) where list.entries.isEmpty:
					VStack(spacing: 8) {
						ProgressView().controlSize(.small)
						if count > 0 { Text("\(count) entries so far").font(.system(size: 12)).foregroundStyle(Color.quiet) }
					}
					.frame(maxWidth: .infinity, maxHeight: .infinity)
				default: table(of: list)
				}
			}
		}
		.onAppear(perform: open)
		.onChange(of: path) { _, _ in open() }
		.onDisappear { list?.close() }
	}

	private func open() {
		list?.close()
		list = computer.remote.folder(path)
		typed = ""
	}

	private var bar: some View {
		HStack(spacing: 8) {
			Button { goUp() } label: { Label("Enclosing Folder", systemImage: "arrow.up") }
				.labelStyle(.iconOnly).disabled(fileParent(path: path) == nil).help("The enclosing folder (⌘↑)")
				.keyboardShortcut(.upArrow, modifiers: .command)
			Crumbs(path: list?.path ?? path, home: computer.remote.home) { folder in workspace.openAside(.folder(computer: computer.id, path: folder)) }
			Spacer(minLength: 8)
			TextField("Filter", text: $typed).textFieldStyle(.roundedBorder).frame(width: 150).focused($isFiltering)
				// What the filter found first opens.
				.onSubmit {
					guard let list, let first = fileEntriesArranged(entries: list.entries, order: order, descending: descending, hidden: hidden, typed: typed).first else { return }
					open(first.name, in: list)
				}
				.onKeyPress(.escape) {
					guard !typed.isEmpty else { return .ignored }
					typed = ""
					return .handled
				}
			Toggle(isOn: $hidden) { Label("Hidden Files", systemImage: hidden ? "eye" : "eye.slash") }
				.toggleStyle(.button).labelStyle(.iconOnly).help(hidden ? "Hide the hidden files (⇧⌘.)" : "Show the hidden files (⇧⌘.)")
				.keyboardShortcut(".", modifiers: [.command, .shift])
		}
		.buttonStyle(.borderless)
		.padding(.horizontal, 12)
		.frame(height: 34)
		.background(Color.card.opacity(0.35))
		.overlay(alignment: .bottom) { Rectangle().fill(Color.hair).frame(height: 0.5) }
	}

	private func table(of list: FolderList) -> some View {
		let shown = fileEntriesArranged(entries: list.entries, order: order, descending: descending, hidden: hidden, typed: typed)
		return Table(shown, selection: $selection, sortOrder: Binding(get: { [sorted] }, set: { choose($0.first) })) {
			TableColumn("Name", sortUsing: SortBy(by: .name)) { entry in
				Label { Text(entry.name).lineLimit(1).truncationMode(.middle).opacity(entry.name.hasPrefix(".") ? 0.6 : 1) } icon: {
					Image(systemName: FileIcons.symbol(of: entry)).foregroundStyle(entry.kind == .folder ? Color.accent : Color.faint).frame(width: 18)
				}
			}
			TableColumn("Size", sortUsing: SortBy(by: .size)) { entry in
				Text(entry.kind == .folder ? "" : fileSizeText(bytes: entry.size)).monospacedDigit().foregroundStyle(Color.quiet).frame(maxWidth: .infinity, alignment: .trailing)
			}
			.width(min: 70, ideal: 90, max: 120)
			TableColumn("Modified", sortUsing: SortBy(by: .time)) { entry in
				Text(Date(timeIntervalSince1970: entry.mtime / 1000), format: .dateTime.day().month().year().hour().minute()).monospacedDigit().foregroundStyle(Color.quiet)
			}
			.width(min: 110, ideal: 150, max: 200)
		}
		.contextMenu(forSelectionType: FileEntry.ID.self) { chosen in
			if let name = chosen.first {
				Button("Open") { open(name, in: list) }
				Button("Copy Path") { FileActions.copy(joined(name, in: list)) }
			}
		} primaryAction: { chosen in
			if let name = chosen.first { open(name, in: list) }
		}
		// Return opens what is chosen; letters typed in the list find by name.
		.onKeyPress(.return) {
			guard let selection else { return .ignored }
			open(selection, in: list)
			return .handled
		}
		.onKeyPress(characters: .alphanumerics.union(.punctuationCharacters), phases: .down) { press in
			guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
			typed += press.characters
			isFiltering = true
			return .handled
		}
		.overlay {
			if shown.isEmpty {
				Text(list.entries.isEmpty ? "The folder is empty." : "Nothing here has that name.").font(.system(size: 13)).foregroundStyle(Color.quiet)
			}
		}
	}

	/// The order as the table's head shows it.
	private var sorted: SortBy { SortBy(by: order, descending: descending) }

	/// A head clicked: the same one turns the order round, another starts its own way.
	private func choose(_ next: SortBy?) {
		guard let next else { return }
		if next.by == order { descending.toggle() } else { (order, descending) = (next.by, fileOrderStartsDescending(order: next.by)) }
	}

	private func joined(_ name: String, in list: FolderList) -> String { (list.path.hasSuffix("/") ? list.path : list.path + "/") + name }

	private func open(_ name: String, in list: FolderList) {
		guard let entry = list.entries.first(where: { $0.name == name }) else { return }
		let whole = joined(name, in: list)
		switch entry.kind {
		case .folder: workspace.openAside(.folder(computer: computer.id, path: whole))
		case .file: workspace.openAside(.file(computer: computer.id, path: whole, lines: nil))
		case .other: break
		}
	}

	private func goUp() {
		guard let parent = fileParent(path: list?.path ?? path) else { return }
		workspace.openAside(.folder(computer: computer.id, path: parent))
	}

	/// The order of a column of the table; the core orders the entries, the table only shows which.
	struct SortBy: SortComparator {
		var by: FileOrder
		var descending = false
		var order: SortOrder {
			get { descending ? .reverse : .forward }
			set { descending = newValue == .reverse }
		}

		func compare(_: FileEntry, _: FileEntry) -> ComparisonResult { .orderedSame }
	}
}

extension FileEntry: @retroactive Identifiable {
	public var id: String { name }
}

/// The folders a path goes through, each a way back to it.
private struct Crumbs: View {
	let path: String
	let home: String?
	let open: (String) -> Void

	var body: some View {
		let crumbs = fileCrumbs(path: path, home: home)
		// As many of the last folders as there is room for: the one that shows always reads whole, or is cut in its middle.
		ViewThatFits(in: .horizontal) {
			ForEach(crumbs.indices, id: \.self) { first in line(crumbs, from: first).fixedSize() }
			Text(crumbs.last?.name ?? path).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.ink).truncationMode(.middle)
		}
		.lineLimit(1)
		.help(path)
	}

	private func line(_ crumbs: [FileCrumb], from first: Int) -> some View {
		HStack(spacing: 2) {
			if first > 0 { Text("…").font(.system(size: 12.5)).foregroundStyle(Color.faint) }
			ForEach(first..<crumbs.count, id: \.self) { index in
				if index > 0 { Image(systemName: "chevron.compact.right").font(.system(size: 10)).foregroundStyle(Color.faint) }
				Button(crumbs[index].name) { open(crumbs[index].path) }
					.font(.system(size: 12.5, weight: index == crumbs.count - 1 ? .semibold : .regular))
					.foregroundStyle(index == crumbs.count - 1 ? Color.ink : Color.quiet)
					.disabled(index == crumbs.count - 1)
			}
		}
	}
}
