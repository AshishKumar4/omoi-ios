import AVFoundation
import Foundation
import Observation
import Speech

/// Speech to text on the device itself: Apple's recognizer sends no sound anywhere.
@Observable
final class Dictation {
	enum Failure: LocalizedError {
		case notAllowed, noMicrophone, unknownLanguage

		var errorDescription: String? {
			#if os(iOS)
				switch self {
				case .notAllowed: "Omoi may not use the microphone. Allow it in Settings > Apps > Omoi."
				case .noMicrophone: "There is no microphone to listen with."
				case .unknownLanguage: "Dictation does not know the language of this iPhone."
				}
			#else
				switch self {
				case .notAllowed: "Omoi may not use the microphone. Allow it in System Settings > Privacy & Security > Microphone."
				case .noMicrophone: "There is no microphone to listen with."
				case .unknownLanguage: "Dictation does not know the language of this Mac."
				}
			#endif
		}
	}

	private(set) var isOn = false
	/// The microphone is open. Before the first time, iOS may have to get the language.
	private(set) var isListening = false
	private(set) var problem: String?
	@ObservationIgnored private var work: Task<Void, Never>?
	@ObservationIgnored private var recording: Task<CMTime?, any Error>?

	/// Listens until `stop`, and spells `names` as they are written here. `write` gets all that was said since the start, again
	/// with every word: the end of it still changes while more is said.
	func start(names: [String], write: @escaping (String) -> Void) {
		guard work == nil else { return }
		(problem, isOn) = (nil, true)
		work = Task {
			do { try await listen { write(Self.spelled($0, as: names)) } } catch is CancellationError {} catch { problem = error.localizedDescription }
			(work, recording, isOn, isListening) = (nil, nil, false, false)
		}
	}

	/// Stops listening, and returns once the last word is written.
	func stop() async {
		if let recording { recording.cancel() } else { work?.cancel() }
		await work?.value
	}

	private func listen(_ write: @escaping (String) -> Void) async throws {
		guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Failure.notAllowed }
		guard let microphone = AVCaptureDevice.default(.microphone, for: .audio, position: .unspecified) else { throw Failure.noMicrophone }
		let transcriber = try await Self.transcriber()
		let source = try await CaptureInputSequenceProvider.providerWithSession(from: microphone, compatibleWith: [transcriber])
		try Task.checkCancellation()
		await Self.run(source.captureSession, true)
		isListening = true
		let result = await Result { try await recognize(source.analyzerInputs, with: transcriber, write) }
		await Self.run(source.captureSession, false)
		try result.get()
	}

	static func transcriber(for locale: Locale = .current) async throws -> SpeechTranscriber {
		guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw Failure.unknownLanguage }
		let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
		// The system gets the language once, for all apps.
		try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
		return transcriber
	}

	/// Turns sound into text until the sound ends or `recording` is cancelled.
	func recognize(_ sound: some AsyncSequence<AnalyzerInput, any Error> & Sendable, with transcriber: SpeechTranscriber, _ write: @escaping (String) -> Void) async throws {
		let analyzer = SpeechAnalyzer(modules: [transcriber])
		let reading = Task {
			var final = ""
			for try await result in transcriber.results {
				let said = String(result.text.characters)
				if result.isFinal { final += said }
				write(result.isFinal ? final : final + said)
			}
		}
		let recording = Task { try await analyzer.analyzeSequence(sound) }
		self.recording = recording
		// Stopped while the microphone was still opening.
		if Task.isCancelled { recording.cancel() }
		do {
			if let end = try await recording.value { try await analyzer.finalizeAndFinish(through: end) } else { await analyzer.cancelAndFinishNow() }
		} catch {
			await analyzer.cancelAndFinishNow()
			reading.cancel()
			throw error
		}
		try await reading.value
	}

	/// The recognizer writes a name as the words it hears, "image pipeline" for ImagePipeline. A name of one word stays as it is
	/// heard: it can be a word of its own.
	static func spelled(_ text: String, as names: [String]) -> String {
		names.reduce(text) { text, name in
			let parts = name.matches(of: /[A-Z]+(?![a-z])|[A-Z]?[a-z]+|[0-9]+/).map { String($0.output) }
			guard parts.count > 1 else { return text }
			return text.replacingOccurrences(
				of: "\\b" + parts.joined(separator: "[ .-]?") + "\\b", with: NSRegularExpression.escapedTemplate(for: name), options: [.regularExpression, .caseInsensitive])
		}
	}

	/// Starting and stopping the microphone takes a moment, which the screen does not wait for.
	@concurrent private static func run(_ session: AVCaptureSession, _ on: Bool) async { on ? session.startRunning() : session.stopRunning() }
}

extension Result where Failure == any Error {
	fileprivate init(_ work: () async throws -> Success) async { do { self = .success(try await work()) } catch { self = .failure(error) } }
}
