// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = [
    .library(name: "BurinKernel", targets: ["BurinKernel"]),
    .library(name: "BurinLang", targets: ["BurinLang"]),
    .library(name: "BurinIO", targets: ["BurinIO"]),
    .library(name: "BurinSession", targets: ["BurinSession"]),
    .executable(name: "burin", targets: ["BurinCLI"]),
]

#if os(macOS)
let appleDependencies: [Target.Dependency] = ["BurinApple"]
#else
let appleDependencies: [Target.Dependency] = []
#endif

var targets: [Target] = [
    // Manifold v3.5.5 (Apache-2.0), vendored, plus a C boundary (requirement A3).
    .target(
        name: "CManifold",
        path: "Sources/CManifold",
        exclude: ["manifold/LICENSE"],
        sources: ["burin_manifold.cpp", "manifold/src"],
        publicHeadersPath: "include",
        cxxSettings: [
            .headerSearchPath("manifold/include"),
            .headerSearchPath("manifold/src"),
            .define("MANIFOLD_PAR", to: "-1"),
            .define("MANIFOLD_NO_IOSTREAM"),
            .unsafeFlags(["-w"]),
            .unsafeFlags(["-O3"], .when(configuration: .release)),
        ]
    ),
    .target(name: "BurinKernel", dependencies: ["CManifold"]),
    .target(name: "BurinLang", dependencies: ["BurinKernel"]),
    .target(name: "BurinIO", dependencies: ["BurinKernel"]),
    .target(name: "BurinSession", dependencies: ["BurinLang", "BurinIO", "BurinKernel"], resources: [.copy("std")]),
    .executableTarget(
        name: "BurinCLI",
        dependencies: [
            "BurinSession", "BurinLang",
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ] + appleDependencies
    ),
    .testTarget(name: "BurinKernelTests", dependencies: ["BurinKernel"]),
    .testTarget(
        name: "BurinLangTests",
        dependencies: ["BurinLang", "BurinSession", "BurinIO"],
        resources: [.copy("Conformance"), .copy("Examples")]
    ),
]

#if os(macOS)
products.append(.library(name: "BurinApple", targets: ["BurinApple"]))
targets.append(.target(name: "BurinApple", dependencies: ["BurinKernel", "BurinIO", "BurinSession"]))
targets.append(.testTarget(name: "BurinAppleTests", dependencies: ["BurinApple"]))
#endif

let package = Package(
    name: "Burin",
    platforms: [.macOS(.v15)],
    products: products,
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.5.0"),
    ],
    targets: targets,
    cxxLanguageStandard: .cxx17
)
