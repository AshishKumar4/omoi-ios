import OmpKit
import OmpRpc
import ImageIO
import PhotosUI
import SwiftUI

struct Composer: View {
	let session: Session
	/// Names that dictation spells as they are written here.
	let names: () -> [String]
	@FocusState.Binding var isWriting: Bool
	let stop: () async -> Void
	/// A text given back to the field, as a change that came too late for a waiting message.
	@Binding var kept: String
	@Binding var keptPictures: [Data]
	@State private var text = ""
	@State private var photos: [Photo] = []
	@State private var picked: [PhotosPickerItem] = []
	@State private var isPicking = false
	@State private var commands: [Wire.AvailableSlashCommand] = []
	@State private var stopping = false
	@State private var sent = 0
	@State private var dictation = Dictation()
	@Environment(\.scenePhase) private var phase

	private struct Photo: Identifiable {
		let id = UUID()
		var data: Data
		var preview: UIImage
	}

	private var isWorking: Bool { session.status.working == true && session.isCurrent }
	/// The comments that go with the next message.
	private var comments: Comments { Comments.of(session.commented) }
	private var isEmpty: Bool { photos.isEmpty && text.allSatisfy(\.isWhitespace) && comments.all.isEmpty }

	private var invitation: String {
		if dictation.isOn { return dictation.isListening ? "Listening" : "Getting ready to listen" }
		return comments.all.isEmpty ? isWorking ? "Steer this session" : "Message" : "Add a reply"
	}

	/// Commands that fit what is typed, while that is still one word.
	private var suggestions: [Wire.AvailableSlashCommand] {
		guard text.hasPrefix("/"), !text.contains(where: \.isWhitespace) else { return [] }
		let word = text.dropFirst().lowercased()
		return Array(commands.filter { $0.name.lowercased().hasPrefix(word) && $0.name.lowercased() != word }.prefix(5))
	}

	var body: some View {
		VStack(alignment: .leading, spacing: suggestions.isEmpty ? 8 : 0) {
			ForEach(suggestions, id: \.name) { command in
				Button { text = "/\(command.name) " } label: {
					HStack(spacing: 10) {
						Text("/\(command.name)").font(.subheadline.monospaced().weight(.semibold))
						if let description = command.description { Text(description).font(.footnote).foregroundStyle(Color.quiet).lineLimit(1) }
						Spacer(minLength: 0)
					}
					.padding(.horizontal, 8)
					.frame(minHeight: 40)
					.contentShape(.rect)
				}
				.buttonStyle(.plain)
			}
			if let problem = dictation.problem { Text(problem).font(.footnote).foregroundStyle(Color.bad).padding(.horizontal, 8) }
			if !comments.all.isEmpty { CommentChips(comments: comments) }
			if !photos.isEmpty {
				HStack(spacing: 8) {
					ForEach(photos) { photo in
						Image(uiImage: photo.preview).resizable().scaledToFill().frame(width: 58, height: 58).clipShape(.rect(cornerRadius: 12))
							.overlay(alignment: .topTrailing) {
								Button("Remove photo", systemImage: "xmark.circle.fill") { photos.removeAll { $0.id == photo.id } }
									.labelStyle(.iconOnly)
									.symbolRenderingMode(.palette)
									.foregroundStyle(Color.inverse, Color.ink)
									.padding(3)
							}
					}
				}
			}
			HStack(alignment: .bottom, spacing: 10) {
				Button("Add photos", systemImage: "plus") { isPicking = true }.labelStyle(.iconOnly).font(.system(size: 18, weight: .medium))
					.frame(width: 32, height: 38)
				TextField(invitation, text: $text, axis: .vertical)
					.lineLimit(1...8)
					.focused($isWriting)
					// ↑ on a keyboard, in an empty field, changes the newest message that waits on the PC.
					.onKeyPress(.upArrow) { text.isEmpty && WaitingEdits.shared.askLast(in: session) ? .handled : .ignored }
					.accessibilityIdentifier("composer")
					.padding(.vertical, 8)
				microphone
				if isWorking, isEmpty {
					round("stop.fill", "Stop") {
						stopping = true
						Task {
							await stop()
							stopping = false
						}
					}
					.disabled(stopping)
				} else {
					round("arrow.up", "Send") {
						Task {
							await dictation.stop()
							send()
						}
					}
					.disabled(isEmpty)
				}
			}
		}
		.padding(.leading, 10)
		.padding(.trailing, 7)
		.padding(.vertical, 6)
		// Tinted, so that the conversation behind does not mix with what is typed.
		.glassEffect(.regular.tint(.page.opacity(0.72)).interactive(), in: .rect(cornerRadius: 26))
		.sensoryFeedback(.impact(weight: .light), trigger: sent)
		.sensoryFeedback(trigger: dictation.isListening) { _, isListening in isListening ? .start : .stop }
		// Who touches the text wants to change it.
		.onChange(of: isWriting) { if isWriting { endDictation() } }
		.onChange(of: phase) { if phase == .background { endDictation() } }
		.onDisappear(perform: endDictation)
		.photosPicker(isPresented: $isPicking, selection: $picked, maxSelectionCount: 6, matching: .images)
		.onChange(of: picked) { _, items in Task { await add(items) } }
		.task(id: session.isCurrent) {
			if session.isCurrent, commands.isEmpty {
				commands = (try? await session.run(Wire.Command.GetAvailableCommands()).commands) ?? []
			}
		}
		.onAppear {
			text = Self.drafts[session.sessionId ?? ""] ?? ""
			// What was written here before the app ended, while the session was starting: a draft again.
			if let draft = session.takeDraft() {
				text = [text, draft.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
				photos += draft.images.compactMap { data in UIImage(data: data).map { Photo(data: data, preview: $0) } }
			}
		}
		.onChange(of: text) { Self.drafts[session.sessionId ?? ""] = text.isEmpty ? nil : text }
		.onChange(of: kept) {
			guard !kept.isEmpty else { return }
			text = [text, kept].filter { !$0.isEmpty }.joined(separator: "\n\n")
			kept = ""
		}
		.onChange(of: keptPictures) {
			guard !keptPictures.isEmpty else { return }
			photos += keptPictures.compactMap { data in UIImage(data: data).map { Photo(data: data, preview: $0) } }
			keptPictures = []
		}
	}

	/// What was typed in each session and not sent.
	private static var drafts: [String: String] = [:]

	/// A text for the draft of a conversation that does not show now, after what it has.
	static func keep(_ text: String, for conversation: String?) {
		let key = conversation ?? ""
		drafts[key] = [drafts[key] ?? "", text].filter { !$0.isEmpty }.joined(separator: "\n\n")
	}

	/// What is said comes after what was typed, and is sent like it.
	private var microphone: some View {
		Button(dictation.isOn ? "Stop dictation" : "Dictate", systemImage: dictation.isOn ? "waveform" : "mic") {
			if dictation.isOn { return endDictation() }
			isWriting = false
			let typed = text.isEmpty || text.last?.isWhitespace == true ? text : text + " "
			dictation.start(names: names()) { text = typed + $0 }
		}
		.labelStyle(.iconOnly)
		.font(.system(size: 17, weight: .medium))
		.foregroundStyle(dictation.isOn ? Color.bad : .quiet)
		.symbolEffect(.variableColor.iterative, isActive: dictation.isListening)
		.frame(width: 32, height: 38)
	}

	private func endDictation() { Task { await dictation.stop() } }

	private func send() {
		let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
		let commented = comments.message(with: said)
		session.send(commented ?? said, images: photos.map(\.data), isComposed: true)
		// The session keeps them from here on, until they have arrived.
		if commented != nil { comments.remove(comments.all.map(\.id)) }
		text = ""
		photos = []
		sent += 1
		// The reply needs the room more than the keyboard does.
		isWriting = false
	}

	/// Models read no more than about 1568 points; the rest would only cost data.
	private func add(_ items: [PhotosPickerItem]) async {
		guard !items.isEmpty else { return }
		picked = []
		for item in items {
			guard let data = try? await item.loadTransferable(type: Data.self), let sent = await data.picture(within: 1568)?.jpegData(compressionQuality: 0.8) else { continue }
			if let preview = await data.picture(within: 180) { photos.append(Photo(data: sent, preview: preview)) }
		}
	}

	private func round(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Image(systemName: icon)
				.font(.system(size: 16, weight: .bold))
				.foregroundStyle(Color.inverse)
				.frame(width: 38, height: 38)
				.background(icon == "stop.fill" ? Color.bad : .accent.opacity(isEmpty ? 0.35 : 1), in: .circle)
		}
		.buttonStyle(.plain)
		.accessibilityLabel(label)
	}
}

extension Data {
	/// The picture in it, upright and no longer than `side`, without ever having all of it in memory.
	@concurrent fileprivate func picture(within side: Int) async -> UIImage? {
		let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true]
		guard let source = CGImageSourceCreateWithData(self as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
		return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
	}
}
