// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BackupCrypto",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "BackupCrypto", targets: ["BackupCrypto"])],
    targets: [
        // 串行计算四个 lane，避免在移动设备上临时创建多组工作线程。
        .target(name: "CArgon2", cSettings: [.define("ARGON2_NO_THREADS")]),
        .target(name: "BackupCrypto", dependencies: ["CArgon2"]),
        .testTarget(name: "BackupCryptoTests", dependencies: ["BackupCrypto"])
    ])
