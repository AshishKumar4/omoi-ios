import AppKit
import Synchronization
import SwiftUI
import UniformTypeIdentifiers

/// What a pasteboard holds for a message, read in one place for a drop, a paste and the paper clip: pictures in every form
/// the Mac gives them (picture data, a picture file, a file promised by the screenshot thumbnail, Photos or a browser), and
/// other files by their place.
enum Pasted {
	enum Item: Sendable {
		case picture(Data)
		/// A file that is not a picture.
		case file(URL)
	}

	/// What can be dropped on a conversation.
	static let types: [UTType] = [.fileURL, .image] + NSFilePromiseReceiver.readableDraggedTypes.compactMap { UTType($0) }

	/// What a pasteboard holds now; promised files come after, through `received`.
	struct Reading {
		var items: [Item]
		var promises: [NSFilePromiseReceiver]
	}

	/// Each item of the pasteboard once, read now, while the pasteboard still holds it: a file by its contents or its
	/// place, a promise kept to be received, picture data as it is.
	@MainActor static func read(_ pasteboard: NSPasteboard) -> Reading {
		let promises = (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]) ?? []
		let promised = Set(NSFilePromiseReceiver.readableDraggedTypes)
		var items: [Item] = []
		for item in pasteboard.pasteboardItems ?? [] where !item.types.contains(where: { promised.contains($0.rawValue) }) {
			if let link = item.string(forType: .fileURL), let file = URL(string: link), file.isFileURL {
				items.append(read(file))
			} else if let type = item.types.first(where: { UTType($0.rawValue)?.conforms(to: .image) == true }), let data = item.data(forType: type) {
				items.append(.picture(data))
			}
		}
		return Reading(items: items, promises: promises)
	}

	/// Files chosen with the paper clip.
	static func read(_ files: [URL]) -> [Item] { files.map(read) }

	private static func read(_ file: URL) -> Item {
		let isAllowed = file.startAccessingSecurityScopedResource()
		defer { if isAllowed { file.stopAccessingSecurityScopedResource() } }
		let type = (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: file.pathExtension)
		guard type?.conforms(to: .image) == true, let data = try? Data(contentsOf: file) else { return .file(file) }
		return .picture(data)
	}

	/// The files the promises bring, each read as a dropped file is, once all have come.
	static func received(_ promises: [NSFilePromiseReceiver]) async -> [Item] {
		guard !promises.isEmpty else { return [] }
		let folder = FileManager.default.temporaryDirectory.appending(path: "omoi-dropped-\(UUID().uuidString)")
		try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		var items: [Item] = []
		for promise in promises {
			let count = max(1, promise.fileTypes.count)
			let (files, came) = AsyncStream<URL?>.makeStream()
			let left = Countdown(count, came)
			// Told on the main queue, where it is read.
			promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { file, error in
				left.one(error == nil ? file : nil)
			}
			for await file in files { if let file { items.append(read(file)) } }
		}
		return items
	}

	/// Gives each promised file as it comes, and ends after the last.
	private final class Countdown: Sendable {
		private let left: Mutex<Int>
		private let came: AsyncStream<URL?>.Continuation

		init(_ count: Int, _ came: AsyncStream<URL?>.Continuation) {
			left = Mutex(count)
			self.came = came
		}

		func one(_ file: URL?) {
			came.yield(file)
			if left.withLock({ left in
				left -= 1
				return left
			}) == 0 { came.finish() }
		}
	}
}

/// A text the user types in takes text from a drag, never a file: AppKit would put a dropped file in as its path. With
/// it, a drop on the message field goes on to the conversation around it, which takes pictures as pictures. Kept for the
/// window it is in: whichever text field has the keyboard.
struct TypedTextTakesNoFiles: NSViewRepresentable {
	func makeNSView(context _: Context) -> Watcher { Watcher() }
	func updateNSView(_: Watcher, context _: Context) {}

	/// The text with the keyboard in `window` takes no files from here on.
	static func now(_ window: NSWindow) {
		guard let text = window.firstResponder as? NSTextView, text.isEditable else { return }
		text.unregisterDraggedTypes()
		text.registerForDraggedTypes([.string])
	}

	final class Watcher: NSView {
		private var watching: NSKeyValueObservation?

		override func viewDidMoveToWindow() {
			super.viewDidMoveToWindow()
			watching = window?.observe(\.firstResponder, options: [.initial, .new]) { window, _ in
				MainActor.assumeIsolated {
					// A text field sets its text view up once that has the keyboard, and it takes files again: after that.
					DispatchQueue.main.async { [weak window] in window.map(TypedTextTakesNoFiles.now) }
				}
			}
		}

		override func hitTest(_: NSPoint) -> NSView? { nil }
	}
}
