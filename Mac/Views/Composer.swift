import AppKit
import ImageIO
import OmpKit
import OmpRpc
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The line to write in: Return sends, Shift-Return or Option-Return starts a new line. While the session works, what
/// is sent steers it. Pictures come from the paper clip, by pasting, or dropped anywhere on the conversation; what is said
/// to the microphone is written in.
struct Composer: View {
	let session: Session
	/// The computer it is on: what is written belongs to that computer's conversation.
	let computer: String
	let name: String
	/// Names that dictation spells as they are written here.
	let names: [String]
	let isFocused: Bool
	let controls: () -> Void
	private let drafts = Drafts.shared
	@State private var commands: [Wire.AvailableSlashCommand] = []
	@State private var stopping = false
	/// How wide the field's box is: a narrow one shows less beside the text.
	@State private var width: CGFloat = 600
	@State private var isPickingPhotos = false
	@State private var picked: [PhotosPickerItem] = []
	@State private var isChoosingFiles = false
	@State private var dictation = Dictation()
	@FocusState private var hasKeyboard: Bool
	@Environment(\.takesKeyboard) private var takesKeyboard
	@Environment(\.keyboardAsked) private var keyboardAsked

	/// The draft shown here: that of the conversation, or of the process while it has none yet.
	private var key: String { Drafts.key(computer: computer, session: session) }
	private var text: String { drafts[key].text }
	private var pictures: [Drafts.Picture] { drafts[key].pictures }
	private var typed: Binding<String> { Binding(get: { drafts[key].text }, set: { drafts[key].text = $0 }) }

	private var isWorking: Bool { session.status.working == true && session.isCurrent }
	private var isEmpty: Bool { pictures.isEmpty && text.allSatisfy(\.isWhitespace) }

	/// Commands that fit what is typed, while that is one word.
	private var suggestions: [Wire.AvailableSlashCommand] {
		guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return [] }
		let word = text.dropFirst().lowercased()
		return Array(commands.filter { $0.name.lowercased().hasPrefix(word) && $0.name.lowercased() != word }.prefix(6))
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			ForEach(suggestions, id: \.name) { command in
				Button { drafts[key].text = "/\(command.name) " } label: {
					HStack(spacing: 10) {
						Text("/\(command.name)").font(.system(size: 12.5, weight: .semibold, design: .monospaced))
						if let description = command.description { Text(description).font(.system(size: 12)).foregroundStyle(Color.quiet).lineLimit(1) }
						Spacer(minLength: 0)
					}
					.frame(height: 24)
					.contentShape(.rect)
				}
				.buttonStyle(.plain)
			}
			if let problem = dictation.problem { Text(problem).font(.system(size: 12)).foregroundStyle(Color.bad) }
			if !pictures.isEmpty {
				HStack(spacing: 8) {
					ForEach(pictures) { picture in
						Image(nsImage: picture.preview).resizable().scaledToFill().frame(width: 52, height: 52).clipShape(.rect(cornerRadius: 9))
							.overlay(alignment: .topTrailing) {
								Button("Remove picture", systemImage: "xmark.circle.fill") { drafts[key].pictures.removeAll { $0.id == picture.id } }
									.labelStyle(.iconOnly).symbolRenderingMode(.palette).foregroundStyle(Color.inverse, Color.ink).buttonStyle(.plain).padding(2)
							}
					}
				}
			}
			HStack(alignment: .firstTextBaseline, spacing: 10) {
				Text("›").font(.system(size: 15, weight: .bold, design: .monospaced)).foregroundStyle(Color.accent)
				TextField(dictation.isListening ? "Listening" : dictation.isOn ? "Getting ready to listen" : (isWorking ? "Steer" : "Message") + (width < 420 ? "" : " \(name)"), text: typed, axis: .vertical)
					.textFieldStyle(.plain)
					.font(.system(size: 14))
					.lineLimit(1...12)
					.focused($hasKeyboard)
					.onKeyPress(.return, phases: .down) { press in
						if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
							drafts[key].text += "\n"
							return .handled
						}
						send()
						return .handled
					}
					// Where the field takes Return itself, it submits.
					.onSubmit(send)
					// ↑ in an empty field changes the newest message that waits on the PC, as a terminal's history does.
					.onKeyPress(.upArrow) { text.isEmpty && WaitingEdits.shared.askLast(in: session) ? .handled : .ignored }
					.onKeyPress(.tab) {
						guard let first = suggestions.first else { return .ignored }
						drafts[key].text = "/\(first.name) "
						return .handled
					}
					.onPasteCommand(of: [.image, .fileURL], perform: paste)
					.accessibilityLabel("Message")
				// A narrow field keeps its room for the text: the model is in the controls, paste and drop attach too.
				if width >= 260 {
					microphone
					attach
				}
				if width >= 420 {
					Button(action: controls) {
						Text(session.status.model?.name ?? "").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.faint).lineLimit(1)
					}
					.buttonStyle(.plain)
					.help("Session controls")
				}
				if isWorking, isEmpty {
					Button("Stop", systemImage: "stop.fill") {
						stopping = true
						Task {
							_ = try? await session.run(Wire.Command.Abort())
							stopping = false
						}
					}
					.labelStyle(.iconOnly).font(.system(size: 11, weight: .bold)).foregroundStyle(Color.bad).buttonStyle(.plain)
					.disabled(stopping)
					.help("Stop (⌘.)")
				}
			}
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 11)
		.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
		.background(Color.card, in: .rect(cornerRadius: 12, style: .continuous))
		.overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(hasKeyboard ? Color.accent.opacity(0.35) : Color.hair, lineWidth: 0.8) }
		.photosPicker(isPresented: $isPickingPhotos, selection: $picked, maxSelectionCount: 6, matching: .images)
		.onChange(of: picked) { _, items in add(items) }
		.fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
			add((try? result.get()) ?? [])
		}
		// Who types wants to change the text; a field that goes away listens no more.
		.onChange(of: hasKeyboard) { if hasKeyboard, dictation.isOn { endDictation() } }
		.onDisappear(perform: endDictation)
		.onAppear {
			drafts.settle(computer: computer, session: session)
			// What was written here before the app ended, while the session was starting: a draft again. Its note stays on
			// disk until it is sent or let go.
			if let recovered = session.takeDraft() {
				drafts[key].text = [text, recovered.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
				drafts[key].pictures += recovered.images.compactMap(Drafts.Picture.init)
				drafts[key].recovered = session
			}
			hasKeyboard = isFocused
		}
		// The session learned its first conversation: what was written while it started is that conversation's draft.
		.onChange(of: session.sessionId) { drafts.settle(computer: computer, session: session) }
		.onChange(of: isEmpty) { if isEmpty, let recovered = drafts[key].recovered { recovered.settleDraft(); drafts[key].recovered = nil } }
		.onChange(of: isFocused) { hasKeyboard = isFocused }
		.onChange(of: hasKeyboard) { if hasKeyboard { takesKeyboard() } }
		.onChange(of: keyboardAsked) { if isFocused { hasKeyboard = true } }
		.task(id: session.isCurrent) {
			if session.isCurrent, commands.isEmpty { commands = (try? await session.run(Wire.Command.GetAvailableCommands()).commands) ?? [] }
		}
	}

	/// What is said comes after what was typed, and is sent like it.
	private var microphone: some View {
		Button(dictation.isOn ? "Stop dictation" : "Dictate", systemImage: dictation.isOn ? "waveform" : "mic") {
			if dictation.isOn { return endDictation() }
			let (drafts, key) = (drafts, key)
			let typed = text.isEmpty || text.last?.isWhitespace == true ? text : text + " "
			hasKeyboard = false
			dictation.start(names: names) { drafts[drafts.current(key)].text = typed + $0 }
		}
		.labelStyle(.iconOnly)
		.font(.system(size: 13, weight: .medium))
		.foregroundStyle(dictation.isOn ? Color.bad : .faint)
		.symbolEffect(.variableColor.iterative, isActive: dictation.isListening)
		.buttonStyle(.plain)
		.help(dictation.isOn ? "Stop dictation" : "Dictate")
	}

	/// Pictures from the Photos library or from files.
	private var attach: some View {
		Menu {
			Button("Photos…", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
			Button("Choose Files…", systemImage: "folder") { isChoosingFiles = true }
		} label: {
			Image(systemName: "paperclip").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.faint)
		}
		.menuStyle(.button)
		.menuIndicator(.hidden)
		.buttonStyle(.plain)
		.fixedSize()
		.help("Add pictures")
		.accessibilityLabel("Add pictures")
	}

	private func endDictation() { Task { await dictation.stop() } }

	/// Nothing goes while a pasted picture is still being read: it would join the next message. What is still being said
	/// is written in first.
	private func send() {
		if dictation.isOn {
			Task {
				await dictation.stop()
				send()
			}
			return
		}
		let draft = drafts[key]
		guard !isEmpty, draft.reading == 0 else { return }
		// A draft of before a restart in it is handed over to the message durably by the session.
		session.send(draft.text.trimmingCharacters(in: .whitespacesAndNewlines), images: draft.pictures.map(\.data), isComposed: true)
		drafts[key] = Drafts.Draft()
	}

	/// A pasted picture goes to the draft it was pasted into, whichever composer shows that draft by the time it is read.
	private func paste(_ providers: [NSItemProvider]) {
		let (drafts, key) = (drafts, key)
		for provider in providers {
			drafts[key].reading += 1
			_ = provider.loadDataRepresentation(for: .image) { data, _ in
				Task { @MainActor in
					// The draft may have moved to the conversation the session learned meanwhile.
					let key = drafts.current(key)
					drafts[key].reading -= 1
					if let data, let picture = Drafts.Picture(data) { drafts[key].pictures.append(picture) }
				}
			}
		}
	}

	/// Pictures picked in Photos go to the draft they were picked for, as pasted ones do.
	private func add(_ items: [PhotosPickerItem]) {
		guard !items.isEmpty else { return }
		let (drafts, key) = (drafts, key)
		picked = []
		drafts[key].reading += items.count
		for item in items {
			Task {
				let data = try? await item.loadTransferable(type: Data.self)
				let key = drafts.current(key)
				drafts[key].reading -= 1
				if let data, let picture = Drafts.Picture(data) { drafts[key].pictures.append(picture) }
			}
		}
	}

	/// Pictures chosen among files.
	private func add(_ files: [URL]) {
		for file in files {
			let isAllowed = file.startAccessingSecurityScopedResource()
			defer { if isAllowed { file.stopAccessingSecurityScopedResource() } }
			if let data = try? Data(contentsOf: file), let picture = Drafts.Picture(data) { drafts[key].pictures.append(picture) }
		}
	}
}

/// What was written in each conversation of each computer and not sent, for as long as the app runs. A draft stays with
/// its conversation: when the session goes on with another one, the other's draft takes its place.
@MainActor @Observable final class Drafts {
	static let shared = Drafts()

	struct Picture: Identifiable {
		let id = UUID()
		var data: Data
		var preview: NSImage

		/// Models read no more than about 1568 points; the rest would only cost data.
		init?(_ data: Data) {
			guard let sent = data.jpeg(within: 1568), let preview = NSImage(data: sent) else { return nil }
			(self.data, self.preview) = (sent, preview)
		}
	}

	struct Draft {
		var text = ""
		var pictures: [Picture] = []
		/// Pictures still being read from a paste.
		var reading = 0
		/// The session whose draft of before a restart is in it: its note goes once it is sent or let go.
		var recovered: Session?
	}

	private var all: [String: Draft] = [:]
	/// Where the draft of a starting session went once it knew its conversation.
	private var moved: [String: String] = [:]

	func current(_ key: String) -> String { moved[key] ?? key }

	subscript(key: String) -> Draft {
		get { all[key] ?? Draft() }
		set { all[key] = newValue }
	}

	/// The draft of a session's conversation, or of its process while it has none.
	static func key(computer: String, session: Session) -> String { "\(computer)/\(session.sessionId ?? "pid-\(session.pid)")" }

	/// What was written in the process before it knew its conversation belongs to that conversation now.
	func settle(computer: String, session: Session) {
		let starting = "\(computer)/pid-\(session.pid)"
		guard session.sessionId != nil, let early = all.removeValue(forKey: starting) else { return }
		moved[starting] = Self.key(computer: computer, session: session)
		var draft = self[Self.key(computer: computer, session: session)]
		draft.text = [draft.text, early.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
		draft.pictures += early.pictures
		draft.reading += early.reading
		draft.recovered = draft.recovered ?? early.recovered
		self[Self.key(computer: computer, session: session)] = draft
	}
}

extension Data {
	/// The picture in it as a JPEG, upright and no longer than `side`.
	fileprivate func jpeg(within side: Int) -> Data? {
		let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side]
		guard let source = CGImageSourceCreateWithData(self as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
		return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
	}
}
