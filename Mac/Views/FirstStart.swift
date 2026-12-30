import OmpKit
import SwiftUI

/// No computer yet: pairing a PC comes first, as the iPhone pairs; then a computer reached with ssh; this Mac only when
/// omp is on it.
struct FirstStart: View {
	let desk: Desk
	/// Opened again to add a computer: its way out, and the end once one is added.
	var close: (() -> Void)?
	@State private var host = ""
	@State private var hosts: [String] = []

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 22) {
				VStack(alignment: .leading, spacing: 10) {
					OmoiMark().scaleEffect(0.8, anchor: .leading)
					Text("Connect your PC").font(.system(size: 26, weight: .bold))
					Text("Omoi shows the sessions and terminals of omp on your computers. Pair a PC once; it is found again by itself.")
						.font(.system(size: 14))
						.foregroundStyle(Color.quiet)
				}
				card {
					Text("Pair a PC").font(.system(size: 16, weight: .semibold))
					PairForm(desk: desk) { close?() }
				}
				card {
					Text("Or reach one with SSH").font(.system(size: 16, weight: .semibold))
					Text("It runs omp remote stdio there, through your own ssh and its settings.").font(.system(size: 13)).foregroundStyle(Color.quiet)
					HStack(spacing: 10) {
						TextField("Host, or user@host", text: $host).textFieldStyle(.roundedBorder).plainInput().onSubmit(addHost)
						Button("Add", action: addHost).disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
					}
					if !hosts.isEmpty {
						FlowHosts(hosts: hosts) { chosen in
							Task {
								await desk.add(.ssh(chosen))
								close?()
							}
						}
					}
				}
				if desk.hasOmpHere == true {
					card {
						HStack {
							VStack(alignment: .leading, spacing: 4) {
								Text("This Mac").font(.system(size: 16, weight: .semibold))
								Text("omp is on this Mac too.").font(.system(size: 13)).foregroundStyle(Color.quiet)
							}
							Spacer()
							Button("Add") {
								Task {
									await desk.add(.here)
									close?()
								}
							}
						}
					}
				}
			}
			.frame(maxWidth: 560, alignment: .leading)
			.padding(40)
			.frame(maxWidth: .infinity)
		}
		.background(Color.page)
		.overlay(alignment: .topTrailing) {
			if let close {
				Button("Cancel", action: close).keyboardShortcut(.cancelAction).help("Cancel (Esc)").padding(16)
			}
		}
		.task {
			hosts = SSHConfig.hosts()
			await desk.lookForOmpHere()
		}
	}

	private func card(@ViewBuilder _ content: () -> some View) -> some View {
		VStack(alignment: .leading, spacing: 12) { content() }
			.padding(18)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(Color.card, in: .rect(cornerRadius: 14, style: .continuous))
	}

	private func addHost() {
		let chosen = host.trimmingCharacters(in: .whitespaces)
		guard !chosen.isEmpty else { return }
		host = ""
		Task {
			await desk.add(.ssh(chosen))
			close?()
		}
	}
}

/// The hosts of the user's ssh configuration, one button each.
private struct FlowHosts: View {
	let hosts: [String]
	let add: (String) -> Void

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			Text("From your SSH configuration").font(.system(size: 12)).foregroundStyle(Color.faint)
			ForEach(hosts.prefix(8), id: \.self) { host in
				Button { add(host) } label: {
					HStack {
						Image(systemName: "plus.circle").foregroundStyle(Color.accent)
						Text(host).font(.system(size: 13, design: .monospaced))
						Spacer(minLength: 0)
					}
					.contentShape(.rect)
				}
				.buttonStyle(.plain)
			}
		}
	}
}
