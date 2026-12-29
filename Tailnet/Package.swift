// swift-tools-version: 6.2
import PackageDescription

// TailscaleKit.xcframework is built by scripts/tailscale.sh.
let package = Package(
	name: "Tailnet",
	platforms: [.iOS(.v26)],
	products: [.library(name: "Tailnet", targets: ["Tailnet"])],
	targets: [
		.binaryTarget(name: "TailscaleKit", path: "Vendor/TailscaleKit.xcframework"),
		.target(name: "Tailnet", dependencies: ["TailscaleKit"]),
	]
)
