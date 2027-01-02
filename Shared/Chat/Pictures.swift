import ImageIO
import OmpKit
import SwiftUI

/// Whose pictures a conversation shows: the computer's, of this session.
struct PictureSource: Equatable {
	let remote: Remote
	let session: Session

	static func == (a: Self, b: Self) -> Bool { a.remote === b.remote && a.session === b.session }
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

/// A picture of an entry, by its place there.
struct PictureInEntry: Hashable, Identifiable {
	let entry: String
	let index: Int
	var id: Self { self }

	static func all(of entry: String, count: Int) -> [Self] { (0..<count).map { Self(entry: entry, index: $0) } }

	/// Those the steps of a phase read, in order.
	static func all(of steps: some Sequence<Step>) -> [Self] { steps.flatMap { step in step.result.map { all(of: $0, count: Int(step.images)) } ?? [] } }
}

/// Pictures an agent read or the user sent: a row of previews, all of one height from the start, so that nothing moves as
/// they come. A click shows one large.
struct PictureRow: View {
	let pictures: [PictureInEntry]
	@Environment(\.pictures) private var source

	var body: some View {
		// A row used again for another conversation begins anew.
		if let source, source.remote.showsPictures, !pictures.isEmpty { Previews(source: source, pictures: pictures).id(ObjectIdentifier(source.session)) }
	}
}

private struct Previews: View {
	let source: PictureSource
	let pictures: [PictureInEntry]
	@State private var shown: [PictureInEntry: CGImage] = [:]
	/// Why one did not come.
	@State private var problems: [PictureInEntry: String] = [:]
	@State private var tries = 0
	@State private var opened: PictureInEntry?

	private static let height: CGFloat = 104
	private static let most = 4
	/// Of the longer side: a wide one of this height, on a fine screen.
	private static let pixels = 480

	/// The newest of them have a preview.
	private var previewed: [PictureInEntry] { pictures.suffix(Self.most) }

	var body: some View {
		HStack(spacing: 8) {
			if pictures.count > Self.most {
				Button("+\(pictures.count - Self.most)") { opened = pictures[pictures.count - Self.most - 1] }.font(.text(14, .semibold)).foregroundStyle(Color.quiet).buttonStyle(.plain)
					.accessibilityLabel("\(pictures.count - Self.most) earlier pictures")
			}
			ForEach(previewed) { picture in
				Button { if problems[picture] == nil { opened = picture } else { tries += 1 } } label: { preview(picture) }
					.buttonStyle(.plain)
					.help(problems[picture].map { "\($0). Click to try again." } ?? "")
					.accessibilityLabel("Picture")
			}
		}
		.frame(height: Self.height)
		.accessibilityIdentifier("pictures")
		.task(id: Asked(pictures: previewed, tries: tries)) { await load() }
		.sheet(item: $opened) { PicturePage(source: source, pictures: pictures, shown: $0) }
	}

	private struct Asked: Equatable {
		let pictures: [PictureInEntry]
		let tries: Int
	}

	private func load() async {
		// A row used again for other pictures lets go of those it drew.
		(problems, shown) = ([:], shown.filter { previewed.contains($0.key) })
		for picture in previewed where shown[picture] == nil {
			do {
				let file = try await source.remote.picture(picture.index, of: picture.entry, in: source.session, most: Self.pixels)
				let drawn = if let file { await CGImage.drawn(file, pixels: Self.pixels) } else { CGImage?.none }
				guard !Task.isCancelled else { return }
				if let drawn { shown[picture] = drawn } else { problems[picture] = "It cannot be drawn" }
			} catch {
				guard !Task.isCancelled else { return }
				problems[picture] = error.localizedDescription
			}
		}
	}

	@ViewBuilder private func preview(_ picture: PictureInEntry) -> some View {
		let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
		Group {
			if let drawn = shown[picture] {
				Image(decorative: drawn, scale: 1).resizable().scaledToFit().frame(maxWidth: 260)
			} else {
				Image(systemName: problems[picture] == nil ? "photo" : "photo.badge.exclamationmark")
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
				let came = try await source.remote.picture(shown.index, of: shown.entry, in: source.session, most: 2000)
				// The next one is asked for already: this answer is not its.
				guard !Task.isCancelled else { return }
				(file, problem) = (came, came == nil ? "It could not be kept on this device." : nil)
			} catch { if !Task.isCancelled { problem = error.localizedDescription } }
		}
	}
}

/// A picture in a file of the computer, where a reply shows one in its text; a click opens the file. Only a whole path
/// shows by itself: one of a folder is read where the session works now, which can be another place than it was then.
struct FilePicture: View {
	let path: String
	let text: String
	@Environment(\.pictures) private var source
	@Environment(\.openURL) private var openURL

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			if let source, source.remote.showsPictures, path.hasPrefix("/") || path.hasPrefix("~/") {
				Button { open() } label: { FileDrawing(remote: source.remote, path: path) }
					.buttonStyle(.plain)
					.accessibilityLabel(text.isEmpty ? "Picture" : text)
					.id("\(ObjectIdentifier(source.remote).hashValue)/\(path)")
			}
			Button { open() } label: {
				Label(text.isEmpty ? fileNameOf(path: path) : text, systemImage: "photo").font(.text(13)).foregroundStyle(Color.quiet)
			}
			.buttonStyle(.plain)
			.help(path)
		}
	}

	private func open() { if let url = FileLink(path: path).url { openURL(url) } }
}

private struct FileDrawing: View {
	let remote: Remote
	let path: String
	@State private var drawn: CGImage?
	@State private var problem: String?

	private static let pixels = 1200

	var body: some View {
		let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
		Group {
			if let drawn {
				Image(decorative: drawn, scale: 1).resizable().scaledToFit()
			} else {
				VStack(spacing: 8) {
					Image(systemName: problem == nil ? "photo" : "photo.badge.exclamationmark").font(.system(size: 20))
					if let problem { Text(problem).font(.text(12.5)) }
				}
				.foregroundStyle(Color.faint).frame(width: 320).frame(maxHeight: .infinity).background(Color.card)
			}
		}
		.clipShape(shape)
		.overlay { shape.strokeBorder(Color.hair, lineWidth: 1) }
		.contentShape(shape)
		// As high from the start as with the picture, which takes what it needs of it.
		.frame(maxWidth: .infinity, alignment: .leading)
		.frame(height: 280)
		.task {
			do {
				let file = if let whole = remote.whole(path, in: nil) { try await remote.picture(at: whole, most: Self.pixels) } else { URL?.none }
				let picture = if let file { await CGImage.drawn(file, pixels: Self.pixels) } else { CGImage?.none }
				guard !Task.isCancelled else { return }
				(drawn, problem) = (picture, picture == nil ? "It cannot be drawn" : nil)
			} catch { if !Task.isCancelled { problem = error.localizedDescription } }
		}
	}
}
