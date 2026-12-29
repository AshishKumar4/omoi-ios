import OmpKit
import SwiftUI

/// Ctrl and Alt of the key row: they stay for the next key, and a second tap holds them until a third.
@MainActor @Observable final class KeyLatch {
	enum State {
		case off, once, held

		var next: Self {
			switch self {
			case .off: .once
			case .once: .held
			case .held: .off
			}
		}
	}

	var control = State.off
	var alt = State.off

	/// What a key is with Ctrl and Alt as they stand; one that stays for one key is let go after it.
	func apply(to input: ScreenInput) -> ScreenInput {
		guard control != .off || alt != .off else { return input }
		let prefix = (control != .off ? "C-" : "") + (alt != .off ? "M-" : "")
		let applied: ScreenInput
		switch input {
		case .key(let name): applied = .key(prefix + name)
		case .text(let text) where text.count == 1:
			// tmux names a control letter by its small letter, and Space by its name.
			let name = text == " " ? "Space" : control != .off ? text.lowercased() : text
			applied = .key(prefix + name)
		default: applied = input
		}
		if control == .once { control = .off }
		if alt == .once { alt = .off }
		return applied
	}
}

/// The keys a phone's keyboard lacks, in a row above it: Esc, Tab, Ctrl and Alt, the arrows, the signs a shell needs,
/// paste, and the user's tmux keys in words.
struct KeyRow: View {
	let latch: KeyLatch
	let bindings: Bindings?
	let hasKeyboard: Bool
	let send: (ScreenInput) -> Void
	let tmux: (TmuxKeys.Action) -> Void
	let paste: () -> Void
	let keyboard: () -> Void

	var body: some View {
		HStack(spacing: 6) {
			ScrollView(.horizontal) {
				HStack(spacing: 6) {
					key("esc", label: "Escape") { send(.key("Escape")) }
					key("tab", label: "Tab") { send(.key("Tab")) }
					latched("ctrl", label: "Control", state: latch.control) { latch.control = latch.control.next }
					latched("alt", label: "Alt", state: latch.alt) { latch.alt = latch.alt.next }
					symbol("arrow.left", label: "Left") { send(.key("Left")) }
					symbol("arrow.up", label: "Up") { send(.key("Up")) }
					symbol("arrow.down", label: "Down") { send(.key("Down")) }
					symbol("arrow.right", label: "Right") { send(.key("Right")) }
					ForEach(["|", "/", "-", "~"], id: \.self) { sign in key(sign, label: sign) { send(.text(sign)) } }
					symbol("doc.on.clipboard", label: "Paste", action: paste)
					if let bindings { prefix(bindings) }
				}
				.padding(.horizontal, 8)
			}
			.scrollIndicators(.hidden)
			Button(hasKeyboard ? "Hide the keyboard" : "Show the keyboard", systemImage: hasKeyboard ? "keyboard.chevron.compact.down" : "keyboard", action: keyboard)
				.labelStyle(.iconOnly)
				.font(.system(size: 16, weight: .semibold))
				.foregroundStyle(Color.ink)
				.frame(width: 44, height: 38)
				.padding(.trailing, 6)
		}
		.frame(height: 48)
		.background(Color.card)
		.overlay(alignment: .top) { Rectangle().fill(Color.hair).frame(height: 0.5) }
	}

	private func key(_ title: String, label: String, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Text(title).font(.mono(15, .semibold)).frame(minWidth: 40, minHeight: 36).padding(.horizontal, 2)
		}
		.buttonStyle(RowKey(isOn: false))
		.accessibilityLabel(label)
	}

	private func symbol(_ name: String, label: String, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Image(systemName: name).font(.system(size: 15, weight: .semibold)).frame(width: 40, height: 36)
		}
		.buttonStyle(RowKey(isOn: false))
		.accessibilityLabel(label)
	}

	/// Ctrl and Alt show how they stand: lit for one key, lit and underlined while held.
	private func latched(_ title: String, label: String, state: KeyLatch.State, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Text(title).font(.mono(15, .semibold)).underline(state == .held).frame(minWidth: 44, minHeight: 36)
		}
		.buttonStyle(RowKey(isOn: state != .off))
		.accessibilityLabel(label)
		.accessibilityValue(state == .off ? "off" : state == .once ? "for the next key" : "held")
	}

	/// The user's tmux keys, by what they do.
	private func prefix(_ bindings: Bindings) -> some View {
		Menu {
			ForEach(bindings.keys, id: \.key) { binding in
				Button("\(TmuxKeys.words(for: binding.command))  ·  \(bindings.prefix) \(binding.key)") { tmux(TmuxKeys.action(binding.command)) }
			}
			Divider()
			Button("Send \(bindings.prefix) to the program") { tmux(.sendPrefix) }
		} label: {
			Text(bindings.prefix).font(.mono(15, .semibold)).frame(minWidth: 48, minHeight: 36)
		}
		.buttonStyle(RowKey(isOn: false))
		.accessibilityLabel("Your tmux keys")
	}
}

private struct RowKey: ButtonStyle {
	let isOn: Bool

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.foregroundStyle(isOn ? Color.inverse : Color.ink)
			.background(isOn ? Color.accent : configuration.isPressed ? Color.raised : Color.raised.opacity(0.55), in: .rect(cornerRadius: 9, style: .continuous))
			.contentShape(.rect)
	}
}
