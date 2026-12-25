// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacRemote",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "KVMCore"),
        .executableTarget(name: "MacRemote", dependencies: ["KVMCore"]),
        .executableTarget(name: "MacRemoteAgent", dependencies: ["KVMCore"]),
        .testTarget(name: "KVMCoreTests", dependencies: ["KVMCore"]),
    ]
)
