// swift-tools-version:5.9
import PackageDescription

// Everything that is not UI: name parsing, the FTP (h5ai) crawler, IMDb matching,
// trending, recommendations and the viewer's own data. Tested on macOS with `swift test`.
let package = Package(
    name: "FlixCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "FlixCore", targets: ["FlixCore"])],
    targets: [
        .target(name: "FlixCore"),
        .testTarget(name: "FlixCoreTests", dependencies: ["FlixCore"], resources: [.copy("Fixtures")]),
    ]
)
