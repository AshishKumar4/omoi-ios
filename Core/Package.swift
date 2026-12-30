// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "OmpKit",
	platforms: [.iOS(.v26), .macOS(.v26)],
	products: [.library(name: "OmpKit", targets: ["OmpKit"])],
	// The service's Swift types and the core the apps share, both of omoi at scripts/omoi-revision.
	dependencies: [.package(path: "../../omp-sync/sdk/swift/omp-rpc"), .package(path: "../../omp-sync/OmoiCore")],
	targets: [
		.target(name: "OmpKit", dependencies: [.product(name: "OmpRpc", package: "omp-rpc"), .product(name: "OmoiCore", package: "OmoiCore")]),
		.testTarget(name: "OmpKitTests", dependencies: ["OmpKit"]),
	]
)
