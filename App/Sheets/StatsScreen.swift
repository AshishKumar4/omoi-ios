import Charts
import OmpKit
import SwiftUI

/// What the work cost.
struct StatsPart: View {
	let remote: Remote
	@State private var stats = Fetched<Stats>()
	@State private var range = StatsRange.week
	@State private var touched: Date?

	private static let money = FloatingPointFormatStyle<Double>.Currency(code: "USD")
	private static let names: [(value: StatsRange, name: String)] = [(.today, "Today"), (.week, "7 days"), (.month, "30 days"), (.all, "All")]

	var body: some View {
		VStack(alignment: .leading, spacing: 26) {
			Text("What your work would cost at API prices").font(.meta).foregroundStyle(Color.quiet)
			Choice(options: Self.names, chosen: $range)
			Waiting(fetched: stats)
			if let value = stats.value { content(value).opacity(stats.isLoading ? 0.4 : 1).animation(.smooth, value: stats.isLoading) }
		}
		.task(id: [range.rawValue, "\(remote.isCurrent)"]) { if remote.isCurrent { await stats.load(.stats(over: range), from: remote) } }
	}

	private func shown(_ stats: Stats) -> Stats.Point? {
		touched.flatMap { date in stats.series.min { abs($0.at / 1000 - date.timeIntervalSince1970) < abs($1.at / 1000 - date.timeIntervalSince1970) } }
	}

	@ViewBuilder private func content(_ stats: Stats) -> some View {
		let point = shown(stats)
		VStack(alignment: .leading, spacing: 4) {
			Text(point?.cost ?? stats.cost, format: Self.money).font(.system(size: 54, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(Color.accent).contentTransition(.numericText()).minimumScaleFactor(0.6).lineLimit(1)
			Text(point.map { Date(timeIntervalSince1970: $0.at / 1000).formatted(range == .today ? .dateTime.hour() : .dateTime.weekday(.wide).day().month()) } ?? "in total").font(.meta).foregroundStyle(Color.quiet)
		}
		.animation(.snappy(duration: 0.18), value: point)
		Chart(stats.series, id: \.at) { bar in
			BarMark(x: .value("Time", Date(timeIntervalSince1970: bar.at / 1000), unit: range == .today ? .hour : .day), y: .value("Cost", bar.cost), width: .ratio(0.72))
				.foregroundStyle(point == nil || point == bar ? AnyShapeStyle(LinearGradient(colors: [.accent, .of(.magenta).opacity(0.6)], startPoint: .top, endPoint: .bottom)) : AnyShapeStyle(Color.ink.opacity(0.18)))
				.clipShape(.rect(cornerRadius: 5))
		}
		.chartXSelection(value: $touched)
		.chartYAxis(.hidden)
		.chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(Color.faint) } }
		.frame(height: 190)
		.sensoryFeedback(.selection, trigger: point)
		HStack(spacing: 0) {
			figure(stats.tokens.formatted(.number.notation(.compactName)), "tokens")
			figure(stats.cacheRate.formatted(.percent.precision(.fractionLength(0))), "from cache")
			figure(stats.requests.formatted(.number.notation(.compactName)), "requests")
		}
		shares("Models", stats.models)
		shares("Projects", stats.projects)
	}

	private func figure(_ value: String, _ label: String) -> some View {
		VStack(alignment: .leading, spacing: 1) {
			Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
			Text(label).font(.text(13)).foregroundStyle(Color.quiet)
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.accessibilityElement(children: .combine)
	}

	@ViewBuilder private func shares(_ title: String, _ shares: [Stats.Share]) -> some View {
		if let most = shares.map(\.cost).max(), !shares.isEmpty {
			VStack(alignment: .leading, spacing: 14) {
				Heading(title)
				ForEach(Array(shares.enumerated()), id: \.offset) { _, share in
					VStack(alignment: .leading, spacing: 7) {
						HStack {
							Text(share.name).font(.text(16, .medium)).lineLimit(1)
							Spacer()
							Text(share.cost, format: Self.money).font(.system(size: 15, weight: .medium, design: .rounded)).monospacedDigit()
						}
						GeometryReader { space in Capsule().fill(Color.own(share.name)).frame(width: max(3, space.size.width * (most > 0 ? share.cost / most : 0))) }.frame(height: 5)
					}
					.accessibilityElement(children: .combine)
				}
			}
		}
	}
}
