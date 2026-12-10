// swift-tools-version:5.9
// Scenic's engine: image buffers, colour math, the processing modules, the
// pipeline, darktable library/XMP interop and the sync model (the merge rule; the hosted
// service that syncs through it is a separate, private module). No UI and no Apple-only
// frameworks in the core, so it builds and tests on Linux as well as iOS. ScenicApple
// holds the file reading and writing that needs Apple's frameworks.
import PackageDescription

/// The engine's pixel loops (decoding, resampling, proxies, the CPU pipeline) run 5–100×
/// slower unoptimised, which made Debug builds of the apps, the ones that run on a
/// developer's phone, unusable (a thumbnail a minute). So the engine is optimised in every
/// configuration; only the apps' own code stays debuggable in Debug.
let optimised: [SwiftSetting] = [.unsafeFlags(["-O"], .when(configuration: .debug))]
let optimisedCXX: [CXXSetting] = [.unsafeFlags(["-O2"], .when(configuration: .debug))]

let package = Package(
    name: "ScenicCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ScenicCore", targets: ["ScenicCore"]),
        .library(name: "ScenicGPU", targets: ["ScenicGPU"]),
        .library(name: "ScenicRaw", targets: ["ScenicRaw"]),
        .library(name: "ScenicApple", targets: ["ScenicApple"]),
        .executable(name: "scenic-cli", targets: ["scenic-cli"]),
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
        .target(name: "ScenicCore", dependencies: ["CSQLite", "CZlib", "CBZip2"], swiftSettings: optimised),
        // GPU rendering: a thin backend protocol with Metal and Vulkan implementations,
        // running kernels compiled from one Slang source (Shaders/Kernels.slang).
        .target(name: "ScenicGPU",
                dependencies: ["ScenicCore", .target(name: "CVulkan", condition: .when(platforms: [.linux]))],
                resources: [.copy("Kernels")], swiftSettings: optimised),
        // LibRaw 0.22.3 (vendored, CDDL-1.0) behind a small C interface. Same raw decoding
        // on every platform and OS version.
        .target(name: "CLibRaw",
                path: "Sources/CLibRaw",
                exclude: ["LibRaw/LICENSE.CDDL", "LibRaw/LICENSE.LGPL", "LibRaw/COPYRIGHT", "LibRaw/README.scenic.md"],
                sources: ["LibRaw/src", "shim"],
                publicHeadersPath: "include",
                cxxSettings: [
                    .headerSearchPath("LibRaw"),
                    .define("USE_ZLIB"),
                    .define("LIBRAW_NODLL"),
                ] + optimisedCXX,
                linkerSettings: [.linkedLibrary("z")]),
        .target(name: "ScenicRaw", dependencies: ["ScenicCore", "CLibRaw"], swiftSettings: optimised),
        // Reading and writing image files with Apple's frameworks (Core Image, ImageIO):
        // the first and last steps of every render. Empty on Linux; its tests run on a Mac.
        .target(name: "ScenicApple", dependencies: ["ScenicCore", "ScenicRaw"], swiftSettings: optimised),
        .executableTarget(name: "scenic-cli", dependencies: ["ScenicCore", "ScenicGPU", "ScenicRaw", "ScenicApple"]),
        .testTarget(name: "ScenicCoreTests", dependencies: ["ScenicCore", "CBZip2"]),
        .testTarget(name: "ScenicGPUTests", dependencies: ["ScenicGPU"]),
        .testTarget(name: "ScenicRawTests", dependencies: ["ScenicRaw"]),
        .testTarget(name: "ScenicAppleTests", dependencies: ["ScenicApple", "ScenicGPU"],
                    resources: [.copy("Fixtures")]),
    ],
    cxxLanguageStandard: .cxx14
)
