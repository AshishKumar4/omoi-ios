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
	static let types = [.fileURL] + (NSFilePromiseReceiver.readableDraggedTypes + NSImage.imageTypes).map { NSPasteboard.PasteboardType($0) }

	/// What a pasteboard holds now; promised files come after, through `receive`.
	struct Reading {
		var items: [Item]
		var promises: [NSFilePromiseReceiver]
	}

	/// Each item of the pasteboard once, read now, while the pasteboard still holds it: a file by its contents or its
	/// place, a promise kept to be received, picture data as it is.
	@MainActor static func read(_ pasteboard: NSPasteboard) -> Reading {
		// Only a drop can ask for what was promised: anywhere else, what the pasteboard holds is taken as it is.
		let promises = pasteboard.name == .drag ? (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]) ?? [] : []
		let promised = promises.isEmpty ? [] : Set(NSFilePromiseReceiver.readableDraggedTypes)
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

	static func read(_ file: URL) -> Item {
		let isAllowed = file.startAccessingSecurityScopedResource()
		defer { if isAllowed { file.stopAccessingSecurityScopedResource() } }
		let type = (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: file.pathExtension)
		guard type?.conforms(to: .image) == true, let data = try? Data(contentsOf: file) else { return .file(file) }
		return .picture(data)
	}

	/// Asks for the files the promises stand for, each told as it comes. Within the drop itself: AppKit ends the app of who
	/// asks a moment later.
	static func receive(_ promises: [NSFilePromiseReceiver]) -> AsyncStream<URL> {
		let (files, came) = AsyncStream<URL>.makeStream()
		let folder = FileManager.default.temporaryDirectory.appending(path: "omoi-dropped-\(UUID().uuidString)")
		try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let left = Countdown(promises.reduce(0) { $0 + max(1, $1.fileTypes.count) }, came)
		for promise in promises {
			// Told on the main queue, where it is read.
			promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { file, error in left.one(error == nil ? file : nil) }
		}
		return files
	}

	/// Gives each promised file as it comes, and ends after the last.
	private final class Countdown: Sendable {
		private let left: Mutex<Int>
		private let came: AsyncStream<URL>.Continuation

		init(_ count: Int, _ came: AsyncStream<URL>.Continuation) {
			left = Mutex(count)
			self.came = came
		}

		func one(_ file: URL?) {
			if let file { came.yield(file) }
			if left.withLock({ left in
				left -= 1
				return left
			}) == 0 { came.finish() }
		}
	}
}

/// A clear view in front of a conversation, for what is dropped anywhere on it. AppKit gives a drag to the front-most view
/// that takes its kind: behind this one, the message field, which would put a dropped file in as its path, never sees it.
/// Clicks go through, and so does a drag of text.
struct DropArea: NSViewRepresentable {
	@Binding var isTargeted: Bool
	/// Nil where nothing can be written now.
	let drop: ((NSPasteboard) -> Void)?

	func makeNSView(context _: Context) -> Area { Area() }
	func updateNSView(_ area: Area, context _: Context) { (area.drop, area.tellsTargeted) = (drop, { isTargeted = $0 }) }

	final class Area: NSView {
		var drop: ((NSPasteboard) -> Void)?
		var tellsTargeted: (Bool) -> Void = { _ in }

		init() {
			super.init(frame: .zero)
			registerForDraggedTypes(Pasted.types)
		}

		required init?(coder _: NSCoder) { nil }

		override func hitTest(_: NSPoint) -> NSView? { nil }
		override func draggingEntered(_: any NSDraggingInfo) -> NSDragOperation {
			guard drop != nil else { return [] }
			tellsTargeted(true)
			return .copy
		}
		override func draggingUpdated(_: any NSDraggingInfo) -> NSDragOperation { drop == nil ? [] : .copy }
		override func draggingExited(_: (any NSDraggingInfo)?) { tellsTargeted(false) }
		override func draggingEnded(_: any NSDraggingInfo) { tellsTargeted(false) }
		override func prepareForDragOperation(_: any NSDraggingInfo) -> Bool { drop != nil }
		override func performDragOperation(_ drag: any NSDraggingInfo) -> Bool {
			drop?(drag.draggingPasteboard)
			return drop != nil
		}
	}
}
