// swift-tools-version: 6.0
// lenfold-backup-reader: an independent, open-source reader for Lenfold backups (GLAR1).
// It does not use any Lenfold app code; it implements FORMAT.md with Apple CryptoKit and the
// official Argon2 reference implementation (vendored, unmodified).
import PackageDescription

let package = Package(
    name: "lenfold-backup-reader",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "lenfold-backup-reader", targets: ["lenfold-backup-reader"])],
    targets: [
        .target(name: "Argon2Ref", exclude: ["LICENSE", "VENDORED.md", "SHA256SUMS"], sources: ["src"],
                publicHeadersPath: "include", cSettings: [.define("ARGON2_NO_THREADS"), .headerSearchPath("src")]),
        .target(name: "LenfoldBackup", dependencies: ["Argon2Ref"]),
        .executableTarget(name: "lenfold-backup-reader", dependencies: ["LenfoldBackup"]),
        // Test vectors in Tests/Vectors are real backups made by the Lenfold app's own vault code
        // (native/PrivateLibraryKit PLVaultTests/BackupVectorExport).
        .testTarget(name: "LenfoldBackupTests", dependencies: ["LenfoldBackup"], resources: [.copy("Vectors")]),
    ],
    swiftLanguageModes: [.v6]
)
