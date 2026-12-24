// swift-tools-version:5.9
// Lightmill's engine: image buffers, colour math, the processing modules, the
// pipeline, darktable library/XMP interop and the sync model (the merge rule; the hosted
// service that syncs through it is a separate, private module). No UI and no Apple-only
// frameworks in the core, so it builds and tests on Linux as well as iOS. LightmillApple
// holds the file reading and writing that needs Apple's frameworks.
import PackageDescription

/// The engine's pixel loops (decoding, resampling, proxies, the CPU pipeline) run 5–100×
/// slower unoptimised, which made Debug builds of the apps, the ones that run on a
/// developer's phone, unusable (a thumbnail a minute). So the engine is optimised in every
/// configuration; only the apps' own code stays debuggable in Debug.
let optimised: [SwiftSetting] = [.unsafeFlags(["-O"], .when(configuration: .debug))]
let optimisedCXX: [CXXSetting] = [.unsafeFlags(["-O2"], .when(configuration: .debug))]

let package = Package(
    name: "LightmillCore",
    // Text people see is localized from each target's string catalog
    // (Resources/Localizable.xcstrings); American English is the only language yet.
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "LightmillCore", targets: ["LightmillCore"]),
        .library(name: "LightmillGPU", targets: ["LightmillGPU"]),
        .library(name: "LightmillRaw", targets: ["LightmillRaw"]),
        .library(name: "LightmillApple", targets: ["LightmillApple"]),
        .executable(name: "lightmill-cli", targets: ["lightmill-cli"]),
        // For the tests of the app's model (App/Tests).
        .library(name: "LightmillTestSupport", targets: ["LightmillTestSupport"]),
    ],
    targets: [
        // System libraries present on both iOS and Linux.
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
        .systemLibrary(name: "CZlib", path: "Sources/CZlib"),
        // For unpacking lensfun's database, which is published as .tar.bz2.
        .systemLibrary(name: "CBZip2", path: "Sources/CBZip2"),
        // Vulkan is only used on Linux (development, tests, and a possible Android or
        // Linux version later). Apple platforms use Metal.
        .systemLibrary(name: "CVulkan", path: "Sources/CVulkan"),
        .target(name: "LightmillCore", dependencies: ["CSQLite", "CZlib", "CBZip2"],
                resources: [.process("Resources")], swiftSettings: optimised),
        // GPU rendering: a thin backend protocol with Metal and Vulkan implementations,
        // running kernels compiled from one Slang source (Shaders/Kernels.slang).
        .target(name: "LightmillGPU",
                dependencies: ["LightmillCore", .target(name: "CVulkan", condition: .when(platforms: [.linux]))],
                resources: [.copy("Kernels")], swiftSettings: optimised),
        // LibRaw 0.22.3 (vendored, CDDL-1.0) behind a small C interface. Same raw decoding
        // on every platform and OS version.
        .target(name: "CLibRaw",
                path: "Sources/CLibRaw",
                exclude: ["LibRaw/LICENSE.CDDL", "LibRaw/LICENSE.LGPL", "LibRaw/COPYRIGHT", "LibRaw/README.lightmill.md"],
                sources: ["LibRaw/src", "shim"],
                publicHeadersPath: "include",
                cxxSettings: [
                    .headerSearchPath("LibRaw"),
                    .define("USE_ZLIB"),
                    .define("LIBRAW_NODLL"),
                ] + optimisedCXX,
                linkerSettings: [.linkedLibrary("z")]),
        .target(name: "LightmillRaw", dependencies: ["LightmillCore", "CLibRaw"], swiftSettings: optimised),
        // Reading and writing image files with Apple's frameworks (Core Image, ImageIO):
        // the first and last steps of every render. Empty on Linux; its tests run on a Mac.
        .target(name: "LightmillApple", dependencies: ["LightmillCore", "LightmillRaw"],
                resources: [.process("Resources")], swiftSettings: optimised),
        .executableTarget(name: "lightmill-cli", dependencies: ["LightmillCore", "LightmillGPU", "LightmillRaw", "LightmillApple"]),
        // What the tests share (synthetic raws, masks); used only by the test targets.
        .target(name: "LightmillTestSupport", dependencies: ["LightmillCore"], swiftSettings: optimised),
        .testTarget(name: "LightmillCoreTests", dependencies: ["LightmillCore", "LightmillTestSupport", "CBZip2"], resources: [.copy("Fixtures")]),
        .testTarget(name: "LightmillGPUTests", dependencies: ["LightmillGPU", "LightmillTestSupport"]),
        .testTarget(name: "LightmillRawTests", dependencies: ["LightmillRaw", "CLibRaw", "LightmillTestSupport"]),
        .testTarget(name: "LightmillAppleTests", dependencies: ["LightmillApple", "LightmillGPU", "LightmillTestSupport"],
                    resources: [.copy("Fixtures")]),
    ],
    cxxLanguageStandard: .cxx14
)
