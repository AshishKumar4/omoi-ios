// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "OmpKit",
	platforms: [.iOS(.v26), .macOS(.v26)],
	products: [.library(name: "OmpKit", targets: ["OmpKit"])],
	dependencies: [.package(path: "../../omp-sync/sdk/swift/omp-rpc")],
	targets: [
		.target(name: "OmpKit", dependencies: [.product(name: "OmpRpc", package: "omp-rpc")]),
		.testTarget(name: "OmpKitTests", dependencies: ["OmpKit"]),
	]
)
