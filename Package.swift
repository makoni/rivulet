// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "rivulet",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "RivuletCore", targets: ["RivuletCore"]),
        .library(name: "RivuletApp", targets: ["RivuletApp"]),
        .executable(name: "rivulet", targets: ["rivulet"]),
    ],
    dependencies: [
        .package(url: "https://github.com/vapor/vapor.git", from: "4.122.2"),
        .package(url: "https://github.com/vapor/console-kit.git", from: "4.14.0"),
        .package(url: "https://github.com/vapor/fluent.git", from: "4.13.0"),
        .package(url: "https://github.com/vapor/fluent-kit.git", from: "1.57.0"),
        .package(url: "https://github.com/vapor/fluent-sqlite-driver.git", from: "4.9.0"),
        .package(url: "https://github.com/vapor/sql-kit.git", from: "3.36.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.16.1"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.14.3"),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.36.2"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.104.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "4.5.2"),
        .package(url: "https://github.com/tayloraswift/swift-png.git", from: "4.5.2"),
        .package(url: "https://github.com/tayloraswift/swift-jpeg.git", from: "2.1.0"),
    ],
    targets: [
        .target(
            name: "RivuletCore",
            dependencies: [
                .product(name: "FluentKit", package: "fluent-kit"),
                .product(name: "SQLKit", package: "sql-kit"),
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                // The integrity check opens a connection of its own to the copy, so the module that
                // reads the file needs the driver it opens it with. Both are already in the graph;
                // `NIOPosix` and `swift-log` are the two the check names for its event loop and its
                // logger, which the check module uses directly.
                .product(name: "FluentSQLiteDriver", package: "fluent-sqlite-driver"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "Logging", package: "swift-log"),
                // The fetcher uses AsyncHTTPClient directly; it is already in the dependency graph
                // through Vapor, and depending on it here keeps RivuletCore free of Vapor itself.
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                // Pre-approved for hashing. Adding it as a direct dependency of the module that uses it
                // keeps RivuletCore free of Vapor, which already carries swift-crypto.
                .product(name: "Crypto", package: "swift-crypto"),
                // Approved for the icon resize path: both are pure Swift and build on Linux, which is
                // the platform this project targets, and the resize step needs a pixel decoder for the
                // formats the reference's `resizeIcon` switch has and a PNG encoder, because that switch
                // always writes the resized icon as PNG.
                .product(name: "PNG", package: "swift-png"),
                .product(name: "JPEG", package: "swift-jpeg"),
            ]
        ),
        .target(
            name: "RivuletApp",
            dependencies: [
                "RivuletCore",
                .product(name: "Vapor", package: "vapor"),
                .product(name: "ConsoleKit", package: "console-kit"),
                .product(name: "Fluent", package: "fluent"),
                .product(name: "FluentSQLiteDriver", package: "fluent-sqlite-driver"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .executableTarget(
            name: "rivulet",
            dependencies: [
                "RivuletApp",
                .product(name: "ConsoleKit", package: "console-kit"),
            ]
        ),
        .testTarget(
            name: "RivuletCoreTests",
            dependencies: ["RivuletCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "RivuletAppTests",
            dependencies: [
                "RivuletApp",
                "RivuletCore",
                // The documentation suite reads the command signatures the CLI registers.
                .product(name: "ConsoleKit", package: "console-kit"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .testTarget(
            name: "RivuletIntegrationTests",
            dependencies: [
                "RivuletCore",
                "RivuletApp",
                .product(name: "Vapor", package: "vapor"),
                .product(name: "Fluent", package: "fluent"),
                .product(name: "FluentSQLiteDriver", package: "fluent-sqlite-driver"),
                .product(name: "SQLKit", package: "sql-kit"),
                .product(name: "Logging", package: "swift-log"),
                // The stub feed server is a NIO HTTP server bound to port 0.
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                // The error-mapping test compares against the client's own error, so it names it.
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                // The webhook pin recomputes the signature with the same primitive the client uses, so
                // the pin does not compare the value under test against itself.
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            // The recorded client calling sets `ClientSequenceReplayTests` replays.
            resources: [.copy("CallingSets")]
        ),
    ]
)
