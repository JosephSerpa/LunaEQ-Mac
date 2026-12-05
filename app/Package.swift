// swift-tools-version: 6.0
import Foundation
import PackageDescription

// La librería del motor (Rust) la compila scripts/build.sh antes que Swift.
let engineLib = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../engine/target/aarch64-apple-darwin/release")
    .standardizedFileURL.path

let package = Package(
    name: "LunaEQ",
    defaultLocalization: "es",
    platforms: [.macOS(.v15)],
    targets: [
        .systemLibrary(name: "CLunaDSP", path: "Sources/CLunaDSP"),
        .executableTarget(
            name: "LunaEQ",
            dependencies: ["CLunaDSP"],
            path: "Sources/LunaEQ",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-L", engineLib]),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
