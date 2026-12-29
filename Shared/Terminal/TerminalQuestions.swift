import OmpKit
import SwiftUI

extension View {
	/// The questions of a terminal: what closes, and its new name.
	func asks(for control: TerminalControl) -> some View {
		modifier(TerminalQuestions(control: control))
	}
}

private struct TerminalQuestions: ViewModifier {
	@Bindable var control: TerminalControl

	func body(content: Content) -> some View {
		content
			.confirmationDialog(control.ending?.question ?? "", isPresented: Binding(get: { control.ending != nil }, set: { if !$0 { control.ending = nil } }), titleVisibility: .visible, presenting: control.ending) { ending in
				Button(ending.button, role: .destructive) { control.end(ending) }
			} message: { _ in
				Text("What runs there ends.")
			}
			.alert("Rename the terminal", isPresented: Binding(get: { control.renaming != nil }, set: { if !$0 { control.renaming = nil } }), presenting: control.renaming) { renaming in
				TextField("Name", text: Binding(get: { control.renaming?.name ?? renaming.name }, set: { control.renaming?.name = $0 }))
				Button("Rename") { if let renaming = control.renaming { control.rename(renaming) } }
				Button("Cancel", role: .cancel) {}
			}
	}
}
