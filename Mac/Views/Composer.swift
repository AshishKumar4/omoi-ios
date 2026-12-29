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
	@State private var text = ""
	@State private var pictures: [Picture] = []
	/// Pictures being read from what was pasted: nothing is sent until they are in, or they would join the next message.
	@State private var reading = 0
	@State private var commands: [Wire.AvailableSlashCommand] = []
	@State private var stopping = false
	@State private var isTargeted = false
	@FocusState private var hasKeyboard: Bool
	@Environment(\.takesKeyboard) private var takesKeyboard
	@Environment(\.keyboardAsked) private var keyboardAsked

	private struct Picture: Identifiable {
		let id = UUID()
		var data: Data
		var preview: NSImage

		/// Models read no more than about 1568 points; the rest would only cost data.
		init?(_ data: Data) {
			guard let sent = data.jpeg(within: 1568), let preview = NSImage(data: sent) else { return nil }
			(self.data, self.preview) = (sent, preview)
		}
	}

	/// What was written in each conversation of each computer and not sent, for as long as the app runs. A draft stays
	/// with its conversation: when the session goes on with another one, the other's draft takes its place.
	private static var drafts: [String: (text: String, pictures: [Picture])] = [:]
	private func key(_ conversation: String?) -> String { "\(computer)/\(conversation ?? "\(session.pid)")" }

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
				Button { text = "/\(command.name) " } label: {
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
								Button("Remove picture", systemImage: "xmark.circle.fill") { pictures.removeAll { $0.id == picture.id } }
									.labelStyle(.iconOnly).symbolRenderingMode(.palette).foregroundStyle(Color.inverse, Color.ink).buttonStyle(.plain).padding(2)
							}
					}
				}
			}
			HStack(alignment: .firstTextBaseline, spacing: 10) {
				Text("›").font(.system(size: 15, weight: .bold, design: .monospaced)).foregroundStyle(Color.accent)
				TextField(isWorking ? "Steer \(name)" : "Message \(name)", text: $text, axis: .vertical)
					.textFieldStyle(.plain)
					.font(.system(size: 14))
					.lineLimit(1...12)
					.focused($hasKeyboard)
					.onKeyPress(.return, phases: .down) { press in
						if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
							text += "\n"
							return .handled
						}
						send()
						return .handled
					}
					// Where the field takes Return itself, it submits.
					.onSubmit(send)
					.onKeyPress(.tab) {
						guard let first = suggestions.first else { return .ignored }
						text = "/\(first.name) "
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
			(text, pictures) = Self.drafts[key(session.sessionId)] ?? ("", [])
			// What was written here before the app ended, while the session was starting: a draft again.
			if let draft = session.takeDraft() {
				text = [text, draft.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
				pictures += draft.images.compactMap(Picture.init)
			}
			hasKeyboard = isFocused
		}
		.onChange(of: session.sessionId) { before, now in
			keep(for: before)
			(text, pictures) = Self.drafts[key(now)] ?? ("", [])
		}
		.onDisappear { keep(for: session.sessionId) }
		.onChange(of: isFocused) { hasKeyboard = isFocused }
		.onChange(of: hasKeyboard) { if hasKeyboard { takesKeyboard() } }
		.onChange(of: keyboardAsked) { if isFocused { hasKeyboard = true } }
		.task(id: session.isCurrent) {
			if session.isCurrent, commands.isEmpty { commands = (try? await session.run(Wire.Command.GetAvailableCommands()).commands) ?? [] }
		}
	}

	private func keep(for conversation: String?) {
		Self.drafts[key(conversation)] = text.isEmpty && pictures.isEmpty ? nil : (text, pictures)
	}

	private func send() {
		guard !isEmpty, reading == 0 else { return }
		session.send(text.trimmingCharacters(in: .whitespacesAndNewlines), images: pictures.map(\.data))
		text = ""
		pictures = []
		Self.drafts[key(session.sessionId)] = nil
	}

	/// A pasted picture belongs to the draft it was pasted into, also when another conversation shows by the time it is
	/// read.
	private func paste(_ providers: [NSItemProvider]) {
		let draft = key(session.sessionId)
		for provider in providers {
			reading += 1
			_ = provider.loadDataRepresentation(for: .image) { data, _ in
				Task { @MainActor in
					reading -= 1
					guard let data, let picture = Picture(data) else { return }
					if key(session.sessionId) == draft { pictures.append(picture) } else { Self.drafts[draft, default: ("", [])].pictures.append(picture) }
				}
			}
		}
	}

	private func add(_ items: [Data]) -> Bool {
		let added = items.compactMap(Picture.init)
		pictures += added
		return !added.isEmpty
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
