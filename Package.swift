// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VistaBar",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "VistaBar", path: "Sources/VistaBar")]
)
