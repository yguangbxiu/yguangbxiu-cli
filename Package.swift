// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Ygbx",
    defaultLocalization: "en",
    platforms: [
        // .v14 floor — `@Observable` macro requires Sonoma+. Dropping further
        // would mean reverting all session models to ObservableObject + @Published.
        .macOS(.v14)
    ],
    dependencies: [],
    targets: [
        // Thin executable: main.swift only. Everything else lives in YgbxKit so
        // tests can `@testable import` it (SPM doesn't allow importing executables).
        .executableTarget(
            name: "Ygbx",
            dependencies: ["YgbxKit"],
            path: "Sources/Ygbx"
        ),
        // Tiny stand-alone CLI invoked from Claude Code / Codex hooks. Reads
        // $YGBX_SURFACE_ID from env, opens the unix socket the running app
        // owns, writes one JSON line, exits. Doesn't link YgbxKit on purpose
        // — keeps the binary fast and dependency-free.
        .executableTarget(
            name: "YgbxHook",
            dependencies: ["YgbxHookKit"],
            path: "Sources/YgbxHook"
        ),
        // User-facing control CLI (`ygbx-cli`): open tabs / run commands /
        // resume conversations / list / focus / close / status over the same
        // unix socket, but request-response instead of fire-and-forget.
        // Separate from YgbxHook on purpose — hook argv is positional
        // (`ygbx-hook <agent> <event>`) and a custom agent id could collide
        // with a verb. Doesn't link YgbxKit for the same reason YgbxHook
        // doesn't: the binary must stay small and AppKit-free. The target
        // IS the shipped binary name so one name holds across dev builds,
        // the bundle, and the Application Support mirror (nobody imports an
        // executable, so the mangled module name never surfaces).
        .executableTarget(
            name: "ygbx-cli",
            dependencies: ["YgbxHookKit"],
            path: "Sources/YgbxCLI"
        ),
        // Payload builders + stdin parsing extracted out of `main.swift` so
        // they're unit-testable without spawning a subprocess. Foundation /
        // Darwin only — must not depend on YgbxKit (would bloat the CLI).
        .target(
            name: "YgbxHookKit",
            path: "Sources/YgbxHookKit"
        ),
        .target(
            name: "YgbxKit",
            dependencies: [
                "GhosttyKit",
                // Zstandard decoder for reading DSH session logs
                // (`session.vN.jsonl.zstd`). Single-file upstream
                // amalgamation, BSD — macOS exposes no public zstd API.
                "CZstd",
                // Auto-update engine. Vendored as a local binary target so the
                // build is reproducible offline; fetch via scripts/setup-sparkle.sh.
                "Sparkle",
                // CLI wire types (YgbxCLIRequest/Response) — compiled into
                // both ends so the protocol can't drift. One-way dependency;
                // YgbxHookKit stays Foundation/Darwin-only.
                "YgbxHookKit",
            ],
            path: "Sources/YgbxKit",
            resources: [
                .process("Resources"),
            ],
            linkerSettings: [
                // libghostty bundles C++ deps (glslang, spirv-cross, imgui)
                // and uses Metal for rendering; link the system frameworks.
                .linkedLibrary("c++"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("CoreText"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("IOSurface"),
                // GPU utilisation / memory for the continuous performance monitor
                // (IOAccelerator PerformanceStatistics).
                .linkedFramework("IOKit"),
                // Text Input Services — libghostty uses TIS to read the active
                // keyboard layout. Pulled in implicitly by SwiftTerm before;
                // now declared directly.
                .linkedFramework("Carbon"),
            ]
        ),
        // Zstandard decoder (decompression only) for DSH's zstd-compressed
        // session logs. Upstream: facebook/zstd v1.5.7
        // build/single_file_libs/zstddeclib.c — regenerated with
        // `python3 combine.py -r ../../lib -x legacy/zstd_legacy.h -o zstddeclib.c zstddeclib-in.c`.
        // The header only declares the streaming decoder used by
        // `DshZstdStream`; the amalgamation carries the full zstd.h.
        .target(
            name: "CZstd",
            path: "Sources/CZstd",
            exclude: ["LICENSE"],
            publicHeadersPath: "include"
        ),
        .binaryTarget(
            name: "GhosttyKit",
            // Run scripts/setup-libghostty.sh to populate this; not committed.
            path: "Vendor/GhosttyKit.xcframework"
        ),
        .binaryTarget(
            name: "Sparkle",
            // Run scripts/setup-sparkle.sh to populate this; not committed.
            path: "Vendor/Sparkle.xcframework"
        ),
        .testTarget(
            name: "YgbxKitTests",
            // YgbxHookKit is listed so socket integration tests can drive
            // HookServer with the real CLI transport client.
            dependencies: ["YgbxKit", "YgbxHookKit"],
            path: "Tests/YgbxKitTests"
        ),
        .testTarget(
            name: "YgbxHookKitTests",
            dependencies: ["YgbxHookKit"],
            path: "Tests/YgbxHookKitTests"
        ),
    ]
)
