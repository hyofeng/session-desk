// swift-tools-version: 6.2
import Foundation
import PackageDescription

#if os(Windows)
let environment = ProcessInfo.processInfo.environment
let dependencyRoot = environment["SESSION_DESK_DEPS"]
    ?? ((environment["VCPKG_ROOT"] ?? "C:/vcpkg") + "/installed/x64-windows-static-md")
let include = dependencyRoot + "/include"
let lib = dependencyRoot + "/lib"
func library(_ names: String...) -> String {
    guard let file = names.map({ lib + "/" + $0 + ".lib" }).first(where: FileManager.default.fileExists(atPath:)) else {
        fatalError("Missing \(names.joined(separator: " or ")) in \(lib). Run Scripts/build-windows.ps1 first.")
    }
    return file
}
let nativeLibraries: [LinkerSetting] = [
    .unsafeFlags([library("zstd", "zstd_static"), library("simdjson", "simdjson_static"),
                  library("yaml", "libyaml"), library("sqlite3")]),
    .linkedLibrary("bcrypt"),
]
let coreFlags: [SwiftSetting] = [.unsafeFlags(["-Xcc", "-I" + include])]
#else
let brew = FileManager.default.fileExists(atPath: "/opt/homebrew/lib/libzstd.a") ? "/opt/homebrew" : "/usr/local"
let include = brew + "/include"
let nativeLibraries: [LinkerSetting] = [
    .unsafeFlags([brew + "/lib/libzstd.a", brew + "/lib/libsimdjson_static.a", brew + "/lib/libyaml.a"]),
    .linkedLibrary("c++"),
]
let coreFlags: [SwiftSetting] = []
#endif

var products: [Product] = [.executable(name: "SessionDeskHost", targets: ["SessionDeskHost"])]
var targets: [Target] = [
    .target(name: "CSessionStream", cSettings: [.unsafeFlags(["-I" + include])], linkerSettings: nativeLibraries),
    .target(name: "SessionCore", dependencies: ["CSessionStream"], swiftSettings: coreFlags),
    .executableTarget(name: "SessionDeskHost", dependencies: ["SessionCore"], swiftSettings: coreFlags),
    .testTarget(name: "SessionCoreTests", dependencies: ["SessionCore"], swiftSettings: coreFlags),
]
#if os(macOS)
products.append(.executable(name: "SessionDesk", targets: ["SessionDesk"]))
targets.append(.executableTarget(
    name: "SessionDesk", dependencies: ["SessionCore"],
    swiftSettings: [.defaultIsolation(MainActor.self)]
))
#endif

let package = Package(
    name: "SessionDesk",
    platforms: [.macOS("27.0")],
    products: products,
    targets: targets,
    cxxLanguageStandard: .cxx17
)
