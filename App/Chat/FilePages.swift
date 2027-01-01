import OmpKit
import SwiftUI

/// A file or a folder of the computer, as the iPhone opens it: a page of its own, pushed over the conversation.
enum FilePlace: Hashable, Identifiable {
	case file(path: String, lines: ClosedRange<Int>?)
	case folder(path: String)

	var id: Self { self }
}

/// The page of a file or a folder.
struct FilePlacePage: View {
	let remote: Remote
	let place: FilePlace

	var body: some View {
		switch place {
		case .file(let path, let lines): FilePage(remote: remote, path: path, lines: lines)
		case .folder(let path): FolderPage(remote: remote, path: path)
		}
	}
}

/// A file of the computer as a page with the system's look: the file as it is best read, and in its bar the source of a
/// page, sharing (Save to Files among it), its path and its folder. It is read when the page opens, kept, and watched
/// while it shows: a change shows by itself.
struct FilePage: View {
	let remote: Remote
	let path: String
	let lines: ClosedRange<Int>?
	@State private var read: FileRead?
	@State private var showsSource = false
	@State private var next: FilePlace?

	var body: some View {
		Group {
			if let read, case .folder(let folder) = read.state {
				FolderPage(remote: remote, path: folder)
			} else if let read {
				FileView(read: read, lines: lines, showsSource: showsSource)
					.navigationTitle(fileNameOf(path: read.path))
					.toolbar { toolbar(read) }
			} else {
				ProgressView()
			}
		}
		.navigationBarTitleDisplayMode(.inline)
		.toolbarVisibility(.visible, for: .navigationBar)
		.navigationDestination(item: $next) { FilePlacePage(remote: remote, place: $0) }
		// Read and watched while it shows; back from a page over it, asked again with what is kept, which costs a
		// frame when it did not change.
		.onAppear {
			guard let read else {
				read = remote.file(path)
				// The lines of a page are read in its source, where they are numbered.
				showsSource = lines != nil
				return
			}
			read.reload()
		}
		.onDisappear { read?.close() }
	}

	@ToolbarContentBuilder private func toolbar(_ read: FileRead) -> some ToolbarContent {
		let kind = read.head == nil ? FileKind.unknown : FileView.kind(of: read)
		if kind == .markdown || kind == .html {
			ToolbarItem(placement: .topBarTrailing) {
				Button(showsSource ? "Page" : "Source", systemImage: showsSource ? "doc.richtext" : "chevron.left.forwardslash.chevron.right") { showsSource.toggle() }
			}
		}
		if let copy = FileCopy(read) {
			ToolbarItem(placement: .topBarTrailing) { ShareLink(item: copy, preview: SharePreview(copy.name)) }
		}
		ToolbarItem(placement: .topBarTrailing) {
			Menu {
				Button("Copy Path", systemImage: "doc.on.doc") { Platform.copy(read.path) }
				if let folder = fileParent(path: read.path) {
					Button("Show Enclosing Folder", systemImage: "folder") { next = .folder(path: folder) }
				}
				Button("Reload", systemImage: "arrow.clockwise") { read.reload() }
			} label: {
				Label("More", systemImage: "ellipsis.circle")
			}
		}
	}
}

/// A folder of the computer as a page: its files and folders with size and time, in the order chosen, hidden ones on
/// demand, found by typing. Read only. A folder opens as the next page, a file as its page.
struct FolderPage: View {
	let remote: Remote
	let path: String
	@State private var list: FolderList?
	@State private var typed = ""
	@AppStorage("files.hidden") private var hidden = false
	@AppStorage("files.order") private var order = "name"
	@State private var descending = false
	@State private var next: FilePlace?

	private var fileOrder: FileOrder { order == "size" ? .size : order == "time" ? .time : .name }

	var body: some View {
		let shown = list.map { fileEntriesArranged(entries: $0.entries, order: fileOrder, descending: descending, hidden: hidden, typed: typed) } ?? []
		List(shown, id: \.name) { entry in
			Button { open(entry) } label: { EntryLine(entry: entry) }
				.foregroundStyle(Color.ink)
				.disabled(entry.kind == .other)
		}
		.listStyle(.plain)
		.searchable(text: $typed, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Filter")
		.overlay { state(shown: shown) }
		.refreshable { list?.reload() }
		.navigationTitle(fileNameOf(path: list?.path ?? path))
		.navigationBarTitleDisplayMode(.inline)
		.toolbarVisibility(.visible, for: .navigationBar)
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Menu {
					Picker("Sort By", selection: Binding(get: { order }, set: { choose($0) })) {
						Label("Name", systemImage: "textformat").tag("name")
						Label("Size", systemImage: "arrow.up.arrow.down").tag("size")
						Label("Modified", systemImage: "clock").tag("time")
					}
					Toggle(isOn: $hidden) { Label("Show Hidden Files", systemImage: "eye") }
					Divider()
					if let parent = fileParent(path: list?.path ?? path) {
						Button("Enclosing Folder", systemImage: "arrow.up") { next = .folder(path: parent) }
					}
					Button("Copy Path", systemImage: "doc.on.doc") { Platform.copy(list?.path ?? path) }
				} label: {
					Label("Sort and Show", systemImage: "ellipsis.circle")
				}
			}
		}
		.navigationDestination(item: $next) { FilePlacePage(remote: remote, place: $0) }
		.onAppear {
			guard let list else {
				list = remote.folder(path)
				descending = fileOrderStartsDescending(order: fileOrder)
				return
			}
			list.reload()
		}
		.onDisappear { list?.close() }
	}

	/// An order chosen: the same one again turns it round.
	private func choose(_ chosen: String) {
		if chosen == order { descending.toggle() } else {
			order = chosen
			descending = fileOrderStartsDescending(order: fileOrder)
		}
	}

	@ViewBuilder private func state(shown: [FileEntry]) -> some View {
		switch list?.state {
		case .failed(let why)?: ContentUnavailableView(fileNameOf(path: path), systemImage: "exclamationmark.triangle", description: Text(why))
		case .reading(let count)? where shown.isEmpty: VStack(spacing: 8) { ProgressView(); if count > 0 { Text("\(count) entries so far").font(.meta).foregroundStyle(Color.quiet) } }
		case .whole? where shown.isEmpty: ContentUnavailableView(typed.isEmpty ? "Empty Folder" : "Nothing Has That Name", systemImage: "folder")
		default: EmptyView()
		}
	}

	private func open(_ entry: FileEntry) {
		let whole = ((list?.path ?? path).hasSuffix("/") ? (list?.path ?? path) : (list?.path ?? path) + "/") + entry.name
		switch entry.kind {
		case .folder: next = .folder(path: whole)
		case .file: next = .file(path: whole, lines: nil)
		case .other: break
		}
	}
}

/// One entry of a folder: its sign, its name, and its size and time below.
private struct EntryLine: View {
	let entry: FileEntry

	var body: some View {
		HStack(spacing: 12) {
			Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(entry.kind == .folder ? Color.accent : Color.faint).frame(width: 26)
			VStack(alignment: .leading, spacing: 2) {
				Text(entry.name).font(.text(15.5)).lineLimit(1).truncationMode(.middle).opacity(entry.name.hasPrefix(".") ? 0.6 : 1)
				Text(detail).font(.text(12.5)).foregroundStyle(Color.quiet).monospacedDigit()
			}
			Spacer(minLength: 0)
			if entry.kind == .folder { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.faint) }
		}
		.contentShape(.rect)
	}

	private var detail: String {
		let time = Date(timeIntervalSince1970: entry.mtime / 1000).formatted(date: .abbreviated, time: .shortened)
		return entry.kind == .folder ? time : "\(fileSizeText(bytes: entry.size)) · \(time)"
	}

	private var symbol: String {
		switch entry.kind {
		case .folder: "folder.fill"
		case .other: "link"
		case .file:
			switch fileKind(name: entry.name, head: nil) {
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
	}
}
