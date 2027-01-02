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
	/// The computer of a conversation, as an attached file needs it.
	struct Host {
		var isHere: Bool
		var name: String
	}

	let session: Session
	/// The computer it is on: what is written belongs to that computer's conversation.
	let computer: String
	/// Where the computer is: a file is attached by its place only on this Mac.
	let host: Host
	let name: String
	/// Names that dictation spells as they are written here.
	let names: () -> [String]
	/// A question above it has the keyboard.
	let yieldsKeyboard: Bool
	let controls: () -> Void
	private let drafts = Drafts.shared
	/// How wide the field's box is: a narrow one shows less beside the text.
	@State private var width: CGFloat = 600
	@State private var isPickingPhotos = false
	@State private var picked: [PhotosPickerItem] = []
	@State private var isChoosingFiles = false
	/// The draft Photos or the file dialog were opened for.
	@State private var choosing: Origin?
	@State private var dictation = Dictation()
	/// The draft what is said goes to.
	@State private var dictating: Origin?
	@FocusState private var hasKeyboard: Bool
	@Environment(\.takesKeyboard) private var takesKeyboard
	@Environment(\.keyboardAsked) private var keyboardAsked
	@Environment(\.kept) private var kept

	/// The draft shown here: that of the conversation, or of the process while it has none yet.
	private var key: String { Drafts.key(computer: computer, session: session) }
	private var text: String { drafts[key].text }
	private var pictures: [Drafts.Picture] { drafts[key].pictures }
	private var typed: Binding<String> { Binding(get: { drafts[key].text }, set: { drafts[key].text = $0 }) }

	/// The draft shown here, as the place where something that takes time begins.
	private var here: Origin { Origin(computer: computer, session: session) }

	private var isShown: Bool { kept?.isShown == true }
	private var isFocused: Bool { !yieldsKeyboard && kept?.hasFocus == true }
	private var isEmpty: Bool { pictures.isEmpty && text.allSatisfy(\.isWhitespace) }
	/// The comments that go with the next message.
	private var remarks: Remarks { Remarks.of(key) }

	/// What the empty field says, but for what the session does.
	private var invitation: String? {
		let count = remarks.all.count
		if dictation.isOn { return dictation.isListening ? "Listening" : "Getting ready to listen" }
		if count > 0 { return width < 420 ? "Add a reply" : "Add a reply, or press Return to send \(count == 1 ? "the comment" : "the \(count) comments")" }
		return nil
	}

	/// Commands that fit what is typed, while that is one word.
	private var suggestions: [Wire.AvailableSlashCommand] {
		guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return [] }
		let word = text.dropFirst().lowercased()
		return Array(session.commands.filter { $0.name.lowercased().hasPrefix(word) && $0.name.lowercased() != word }.prefix(6))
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
			if let note = drafts[key].note { Text(note).font(.system(size: 12)).foregroundStyle(Color.quiet) }
			if !remarks.all.isEmpty { RemarksBar(remarks: remarks) }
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
				TextField("", text: typed, axis: .vertical)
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
					.onPasteCommand(of: [.image, .fileURL]) { _ in here.attach(.general, on: host) }
					.accessibilityLabel("Message")
					// Not the field's own: a field whose words change lays itself out anew.
					.overlay(alignment: .leadingFirstTextBaseline) { if text.isEmpty { Invitation(session: session, says: invitation, name: width < 420 ? nil : name) } }
				// A narrow field keeps its room for the text: the model is in the controls, paste and drop attach too.
				if width >= 260 {
					microphone
					attach
				}
				if width >= 420 { ModelButton(session: session, controls: controls) }
				// Also while a draft is written: the toolbar has no Stop.
				StopButton(session: session)
				if !isEmpty || !remarks.all.isEmpty {
					Button("Send", systemImage: "arrow.up") { send() }
						.labelStyle(.iconOnly).font(.system(size: 11, weight: .bold)).foregroundStyle(Color.inverse)
						.frame(width: 22, height: 22).background(Color.accent, in: .circle).buttonStyle(.plain)
						.help("Send (Return)")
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
			takeDraft()
			hasKeyboard = isFocused
		}
		.onChange(of: isShown) { if isShown { takeDraft() } else { endDictation() } }
		// The session learned its first conversation: what was written while it started is that conversation's draft.
		.onChange(of: session.sessionId) { drafts.settle(computer: computer, session: session) }
		.onChange(of: isEmpty) {
			guard isEmpty else { return }
			drafts[key].note = nil
			if let recovered = drafts[key].recovered { recovered.settleDraft(); drafts[key].recovered = nil }
		}
		.onChange(of: isFocused) { hasKeyboard = isFocused }
		.onChange(of: hasKeyboard) { if hasKeyboard { takesKeyboard() } }
		.onChange(of: keyboardAsked) { if isFocused { hasKeyboard = true } }
		.task(id: session.isCurrent) { await session.learnCommands() }
	}

	/// What was written here before the app ended, while the session was starting, is a draft again. Its note stays on disk
	/// until it is sent or let go.
	private func takeDraft() {
		drafts.settle(computer: computer, session: session)
		guard let recovered = session.takeDraft() else { return }
		drafts[key].text = [text, recovered.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
		drafts[key].pictures += recovered.images.compactMap(Drafts.Picture.init)
		drafts[key].recovered = session
	}

	/// What is said comes after what was typed, and is sent like it.
	private var microphone: some View {
		Button(dictation.isOn ? "Stop dictation" : "Dictate", systemImage: dictation.isOn ? "waveform" : "mic") {
			if dictation.isOn { return endDictation() }
			let origin = here
			let typed = text.isEmpty || text.last?.isWhitespace == true ? text : text + " "
			hasKeyboard = false
			dictating = origin
			dictation.start(names: names()) { origin.draft.text = typed + $0 }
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
			Button("Photos…", systemImage: "photo.on.rectangle") { (choosing, isPickingPhotos) = (here, true) }
			Button("Choose Files…", systemImage: "folder") { (choosing, isChoosingFiles) = (here, true) }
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
	/// is written in first, into the draft it was said for, and that draft goes.
	private func send() {
		guard dictation.isOn else { return send(here) }
		let origin = dictating ?? here
		Task {
			await dictation.stop()
			send(origin)
		}
	}

	/// What was written for `origin` goes out, only while its session shows that conversation: otherwise it stays in its
	/// draft, for when that conversation is shown again.
	private func send(_ origin: Origin) {
		let draft = origin.draft
		guard origin.isShown, draft.reading == 0 else { return }
		let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
		let commented = origin.remarks.message(with: text)
		guard commented != nil || !draft.pictures.isEmpty || !text.isEmpty else { return }
		// A draft of before a restart in it is handed over to the message durably by the session.
		origin.session.send(commented ?? text, images: draft.pictures.map(\.data), isComposed: true)
		origin.draft = Drafts.Draft()
	}

	/// Pictures picked in Photos go to the draft they were picked for, as pasted ones do.
	private func add(_ items: [PhotosPickerItem]) {
		guard !items.isEmpty else { return }
		let origin = choosing ?? here
		(picked, choosing) = ([], nil)
		origin.draft.reading += items.count
		for item in items {
			Task {
				let data = try? await item.loadTransferable(type: Data.self)
				origin.draft.reading -= 1
				if let data, let picture = Drafts.Picture(data) { origin.draft.pictures.append(picture) }
			}
		}
	}

	/// Pictures chosen among files go to the draft the dialog was opened for.
	private func add(_ files: [URL]) {
		let origin = choosing ?? here
		choosing = nil
		origin.take(Pasted.read(files), on: host)
	}
}

// What the session does changes with each message: these read it, and the field around them stays as it is.

/// What an empty field says: `says`, or whether what is written starts the session's work or steers it.
private struct Invitation: View {
	let session: Session
	let says: String?
	let name: String?

	var body: some View {
		Text(says ?? (session.isAtWork ? "Steer" : "Message") + (name.map { " \($0)" } ?? ""))
			.font(.system(size: 14)).foregroundStyle(.placeholder).lineLimit(1)
			.allowsHitTesting(false).accessibilityHidden(true)
	}
}

private struct ModelButton: View {
	let session: Session
	let controls: () -> Void

	var body: some View {
		Button(action: controls) {
			Text(session.status.model?.name ?? "").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.faint).lineLimit(1)
		}
		.buttonStyle(.plain)
		.help("Session controls")
	}
}

private struct StopButton: View {
	let session: Session
	@State private var stopping = false

	var body: some View {
		if session.isAtWork {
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

extension Session {
	fileprivate var isAtWork: Bool { status.working == true && isCurrent }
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
		/// Why a text came back into it, as a change of a waiting message that came too late.
		var note: String?
	}

	private var all: [String: Draft] = [:]
	/// Where the draft of a starting session went once it knew its conversation.
	private var moved: [String: String] = [:]

	func current(_ key: String) -> String { moved[key] ?? key }

	/// A draft something began in, empty or not, so that it moves with its session.
	func register(_ key: String) { if all[current(key)] == nil { all[current(key)] = Draft() } }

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

/// Where something that takes time began (dictation, a chooser, the change of a waiting message): that conversation's
/// draft, by value. What it brings back goes there, never to what shows when it ends; the draft of a session that was
/// still starting is found where it went once the session knew its conversation.
@MainActor struct Origin {
	let computer: String
	let session: Session
	private let key: String

	/// Its draft is there from now on, also when it is empty: a session that learns its conversation meanwhile takes it
	/// along, and what comes back later finds it there.
	init(computer: String, session: Session) {
		(self.computer, self.session, key) = (computer, session, Drafts.key(computer: computer, session: session))
		Drafts.shared.register(key)
	}

	/// The draft it began in, wherever that is now.
	var draft: Drafts.Draft {
		get { Drafts.shared[Drafts.shared.current(key)] }
		nonmutating set { Drafts.shared[Drafts.shared.current(key)] = newValue }
	}

	/// The comments made in that conversation, which go with what is sent there.
	var remarks: Remarks { Remarks.of(Drafts.shared.current(key)) }

	/// The session shows the conversation it began in: only then does what began there go out.
	var isShown: Bool { Drafts.key(computer: computer, session: session) == Drafts.shared.current(key) }

	/// Words that did not go into its message field, after what is there: a change that came too late with a word of why,
	/// a message taken back in time without one, as there is nothing to say then.
	func keep(_ text: String, pictures: [Data] = [], why: Why = .late) {
		draft.text = [draft.text, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
		draft.pictures += pictures.compactMap(Drafts.Picture.init)
		if why == .late { draft.note = Self.late }
	}

	static let late = "The agent had it already. Your change is here."

	/// What a drop or a paste brought, from its pasteboard: pictures go with the message, read now and, where they are
	/// promised, once they come; nothing goes while they are being read.
	func attach(_ pasteboard: NSPasteboard, on host: Composer.Host) {
		let reading = Pasted.read(pasteboard)
		take(reading.items, on: host)
		guard !reading.promises.isEmpty else { return }
		draft.reading += 1
		let files = Pasted.receive(reading.promises)
		Task {
			var promised: [Pasted.Item] = []
			for await file in files { promised.append(Pasted.read(file)) }
			draft.reading -= 1
			take(promised, on: host)
		}
	}

	/// Pictures go with the message; another file goes as its place where the session runs on this Mac, and elsewhere
	/// it is not attached, with a word of why.
	func take(_ items: [Pasted.Item], on host: Composer.Host) {
		var refused: [String] = []
		for item in items {
			switch item {
			case .picture(let data):
				if let picture = Drafts.Picture(data) { draft.pictures.append(picture) } else { refused.append("A picture") }
			case .file(let file) where host.isHere:
				draft.text = draft.text.isEmpty || draft.text.hasSuffix(" ") || draft.text.hasSuffix("\n") ? draft.text + file.path : draft.text + " " + file.path
			case .file(let file):
				refused.append(file.lastPathComponent)
			}
		}
		guard !refused.isEmpty else { return }
		draft.note = "\(refused.joined(separator: ", ")) cannot be attached: only pictures go to \(host.name)."
	}
}
