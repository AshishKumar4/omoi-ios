import ImageIO
import OmpKit
import SwiftUI

/// Whose pictures a conversation shows: the computer's, of this session.
struct PictureSource: Equatable {
	let remote: Remote
	let session: Session

	static func == (a: Self, b: Self) -> Bool { a.remote === b.remote && a.session === b.session }

	/// A path its texts name, in the folder the session works in.
	@MainActor func whole(_ path: String) -> String? {
		let row = remote.sessions.first { $0.pid == session.pid }
		return remote.whole(path, in: row?.cwd ?? row?.project)
	}
}

extension EnvironmentValues {
	/// None where nothing brings pictures: a computer before them, or a text that is not a conversation's.
	@Entry var pictures: PictureSource?
}

extension CGImage {
	/// The picture in a file, no larger than it shows, off the main actor.
	@concurrent nonisolated static func drawn(_ url: URL, pixels: Int) async -> CGImage? {
		guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
		let options: [CFString: Any] = [
			kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
			kCGImageSourceShouldCacheImmediately: true,
		]
		return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
	}
}

/// A picture of an entry: the `index`th of its `count`.
struct PictureInEntry: Hashable, Identifiable {
	let entry: String
	let index: Int
	let count: Int
	var id: Self { self }

	static func all(of entry: String, count: Int) -> [Self] { (0..<count).map { Self(entry: entry, index: $0, count: count) } }

	/// Those the steps of a phase read, in order.
	static func all(of steps: some Sequence<Step>) -> [Self] { steps.flatMap { step in step.result.map { all(of: $0, count: Int(step.images)) } ?? [] } }
}

/// Pictures an agent read or the user sent: a row of previews, all of one height from the start, so that nothing moves as
/// they come. A click shows one large.
struct PictureRow: View {
	let pictures: [PictureInEntry]
	@Environment(\.pictures) private var source
	@State private var shown: [PictureInEntry: CGImage] = [:]
	/// Asked for and not to be had: gone from the computer, or no picture.
	@State private var missing: Set<PictureInEntry> = []
	@State private var problem: String?
	@State private var tries = 0
	@State private var opened: PictureInEntry?

	static let height: CGFloat = 104
	private static let most = 4
	/// Of the longer side: a wide one of this height, on a fine screen.
	private static let pixels = 480

	/// The newest of them have a preview.
	private var previewed: [PictureInEntry] { pictures.suffix(Self.most) }

	var body: some View {
		if let source, source.remote.showsPictures, !pictures.isEmpty {
			HStack(spacing: 8) {
				if pictures.count > Self.most {
					Button("+\(pictures.count - Self.most)") { opened = pictures[pictures.count - Self.most - 1] }.font(.text(14, .semibold)).foregroundStyle(Color.quiet).buttonStyle(.plain)
						.accessibilityLabel("\(pictures.count - Self.most) earlier pictures")
				}
				ForEach(previewed) { picture in
					Button { if problem == nil { opened = picture } else { tries += 1 } } label: { preview(picture) }.buttonStyle(.plain).accessibilityLabel("Picture")
				}
			}
			.frame(height: Self.height)
			.help(problem.map { "It did not come: \($0) Click to try again." } ?? "")
			.accessibilityIdentifier("pictures")
			.task(id: Asked(pictures: previewed, tries: tries)) { await load(from: source) }
			.sheet(item: $opened) { PicturePage(source: source, pictures: pictures, shown: $0) }
		}
	}

	private struct Asked: Equatable {
		let pictures: [PictureInEntry]
		let tries: Int
	}

	private func load(from source: PictureSource) async {
		problem = nil
		for (entry, wanted) in Dictionary(grouping: previewed.filter { shown[$0] == nil && !missing.contains($0) }, by: \.entry) {
			do {
				let files = try await source.remote.pictures(of: entry, in: source.session, count: wanted[0].count, most: Self.pixels)
				for picture in wanted {
					let file = files.indices.contains(picture.index) ? files[picture.index] : nil
					if let file, let drawn = await CGImage.drawn(file, pixels: Self.pixels) { shown[picture] = drawn } else { missing.insert(picture) }
				}
			} catch { if !Task.isCancelled { problem = error.localizedDescription } }
		}
	}

	@ViewBuilder private func preview(_ picture: PictureInEntry) -> some View {
		let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
		Group {
			if let drawn = shown[picture] {
				Image(decorative: drawn, scale: 1).resizable().scaledToFit().frame(maxWidth: 260)
			} else {
				Image(systemName: missing.contains(picture) ? "photo.badge.exclamationmark" : problem == nil ? "photo" : "arrow.clockwise")
					.font(.system(size: 17)).foregroundStyle(Color.faint).frame(width: 150, height: Self.height).background(Color.card)
			}
		}
		.clipShape(shape)
		.overlay { shape.strokeBorder(Color.hair, lineWidth: 1) }
		.contentShape(shape)
	}
}

/// One of the pictures as large as there is room for, and the way to those beside it.
private struct PicturePage: View {
	let source: PictureSource
	let pictures: [PictureInEntry]
	@State var shown: PictureInEntry
	@State private var file: URL?
	@State private var problem: String?
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		VStack(spacing: 0) {
			HStack(spacing: 14) {
				if pictures.count > 1, let index = pictures.firstIndex(of: shown) {
					Button("Previous", systemImage: "chevron.left") { shown = pictures[index - 1] }.disabled(index == 0).keyboardShortcut(.leftArrow, modifiers: [])
					Text("\(index + 1) of \(pictures.count)").font(.text(13)).foregroundStyle(Color.quiet).monospacedDigit()
					Button("Next", systemImage: "chevron.right") { shown = pictures[index + 1] }.disabled(index == pictures.count - 1).keyboardShortcut(.rightArrow, modifiers: [])
				}
				Spacer(minLength: 0)
				if let file { ShareLink(item: file) { Label("Share", systemImage: "square.and.arrow.up") } }
				Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).labelStyle(.titleOnly)
			}
			.labelStyle(.iconOnly)
			.padding(.horizontal, 16)
			.frame(height: 48)
			Divider()
			if let file {
				PictureView(url: file, size: 0, name: "Picture", version: 0).id(file)
			} else if let problem {
				ContentUnavailableView("The picture did not come", systemImage: "photo.badge.exclamationmark", description: Text(problem)).frame(maxHeight: .infinity)
			} else {
				ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
			}
		}
		.background(Color.page)
		#if os(macOS)
			.frame(minWidth: 560, idealWidth: 1100, minHeight: 420, idealHeight: 760)
		#endif
		.task(id: shown) {
			(file, problem) = (nil, nil)
			do {
				let files = try await source.remote.pictures(of: shown.entry, in: source.session, count: shown.count, most: 2000)
				file = files.indices.contains(shown.index) ? files[shown.index] : nil
				if file == nil { problem = "\(source.remote.name) does not have it any more." }
			} catch { if !Task.isCancelled { problem = error.localizedDescription } }
		}
	}
}

/// A picture in a file of the computer, where a reply shows one in its text; a click opens the file.
struct FilePicture: View {
	let path: String
	let text: String
	@Environment(\.pictures) private var source
	@Environment(\.openURL) private var openURL
	@State private var shown: CGImage?
	@State private var problem: String?

	private static let height: CGFloat = 280

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			if let source, source.remote.showsPictures, problem == nil {
				let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
				Button { open() } label: {
					Group {
						if let shown {
							Image(decorative: shown, scale: 1).resizable().scaledToFit()
						} else {
							Image(systemName: "photo").font(.system(size: 20)).foregroundStyle(Color.faint).frame(width: 320).frame(maxHeight: .infinity).background(Color.card)
						}
					}
					.clipShape(shape)
					.overlay { shape.strokeBorder(Color.hair, lineWidth: 1) }
				}
				.buttonStyle(.plain)
				.frame(maxWidth: .infinity, maxHeight: Self.height, alignment: .leading)
				.frame(height: Self.height)
				.accessibilityLabel(text.isEmpty ? "Picture" : text)
				.task(id: path) {
					do {
						guard let whole = source.whole(path) else { return problem = "Its folder is not known." }
						shown = if let file = try await source.remote.picture(at: whole, most: 1200) { await CGImage.drawn(file, pixels: 1200) } else { nil }
						if shown == nil { problem = "It cannot be drawn." }
					} catch { if !Task.isCancelled { problem = error.localizedDescription } }
				}
			}
			Button { open() } label: {
				Label(text.isEmpty ? fileNameOf(path: path) : text, systemImage: "photo").font(.text(13)).foregroundStyle(Color.quiet)
			}
			.buttonStyle(.plain)
			.help(problem ?? path)
		}
	}

	private func open() { if let url = FileLink(path: path).url { openURL(url) } }
}
