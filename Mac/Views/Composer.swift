import AppKit
import ImageIO
import OmpKit
import OmpRpc
import SwiftUI
import UniformTypeIdentifiers

/// The line to write in: Return sends, Shift-Return or Option-Return starts a new line. While the session works, what
/// is sent steers it. Pictures come by pasting or dropping.
struct Composer: View {
	let session: Session
	/// The computer it is on: what is written belongs to that computer's conversation.
	let computer: String
	let name: String
	let isFocused: Bool
	let controls: () -> Void
	private let drafts = Drafts.shared
	@State private var commands: [Wire.AvailableSlashCommand] = []
	@State private var stopping = false
	@State private var isTargeted = false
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
				// Its own placeholder on one line, ending in "…": the field's own wraps letter by letter in a narrow part.
				TextField("", text: typed, axis: .vertical)
					.textFieldStyle(.plain)
					.font(.system(size: 14))
					.lineLimit(1...12)
					.overlay(alignment: .topLeading) {
						if drafts[key].text.isEmpty {
							Text(isWorking ? "Steer \(name)" : "Message \(name)")
								.font(.system(size: 14))
								.foregroundStyle(Color(nsColor: .placeholderTextColor))
								.lineLimit(1)
								.truncationMode(.tail)
								.allowsHitTesting(false)
								.accessibilityHidden(true)
						}
					}
					.layoutPriority(1)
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
					.onKeyPress(.tab) {
						guard let first = suggestions.first else { return .ignored }
						drafts[key].text = "/\(first.name) "
						return .handled
					}
					.onPasteCommand(of: [.image, .fileURL], perform: paste)
					.accessibilityLabel("Message")
				Button(action: controls) {
					Text(session.status.model?.name ?? "").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.faint).lineLimit(1)
				}
				.buttonStyle(.plain)
				.help("Session controls")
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
		.background(Color.card, in: .rect(cornerRadius: 12, style: .continuous))
		.overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(isTargeted ? Color.accent : hasKeyboard ? Color.accent.opacity(0.35) : Color.hair, lineWidth: isTargeted ? 1.5 : 0.8) }
		.dropDestination(for: Data.self, action: { items, _ in add(items) }, isTargeted: { isTargeted = $0 })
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

	/// Nothing goes while a pasted picture is still being read: it would join the next message.
	private func send() {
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

	private func add(_ items: [Data]) -> Bool {
		let added = items.compactMap(Drafts.Picture.init)
		drafts[key].pictures += added
		return !added.isEmpty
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
