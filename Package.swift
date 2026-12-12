// swift-tools-version: 6.2
import Foundation
import PackageDescription

let brew = FileManager.default.fileExists(atPath: "/opt/homebrew/lib/libzstd.a") ? "/opt/homebrew" : "/usr/local"
let package = Package(
    name: "SessionDesk",
    platforms: [.macOS("27.0")],
    products: [.executable(name: "SessionDesk", targets: ["SessionDesk"])],
    targets: [
        .target(
            name: "CSessionStream",
            cSettings: [.unsafeFlags(["-I" + brew + "/include"])],
            linkerSettings: [
                .unsafeFlags([brew + "/lib/libzstd.a", brew + "/lib/libsimdjson_static.a", brew + "/lib/libyaml.a"]),
                .linkedLibrary("c++"),
            ]
        ),
        .target(name: "SessionCore", dependencies: ["CSessionStream"]),
        .executableTarget(
            name: "SessionDesk", dependencies: ["SessionCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "SessionCoreTests", dependencies: ["SessionCore"]),
    ],
    cxxLanguageStandard: .cxx17
)
