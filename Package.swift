// swift-tools-version: 6.0
// glassline-backup-reader: an independent, open-source reader for Glassline backups (GLAR1).
// It does not use any Glassline app code; it implements FORMAT.md with Apple CryptoKit and the
// official Argon2 reference implementation (vendored, unmodified).
import PackageDescription

let package = Package(
    name: "glassline-backup-reader",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "glassline-backup-reader", targets: ["glassline-backup-reader"])],
    targets: [
        .target(name: "Argon2Ref", exclude: ["LICENSE", "VENDORED.md", "SHA256SUMS"], sources: ["src"],
                publicHeadersPath: "include", cSettings: [.define("ARGON2_NO_THREADS"), .headerSearchPath("src")]),
        .target(name: "GlasslineBackup", dependencies: ["Argon2Ref"]),
        .executableTarget(name: "glassline-backup-reader", dependencies: ["GlasslineBackup"]),
        // Test vectors in Tests/Vectors are real backups made by the Glassline app's own vault code
        // (native/PrivateLibraryKit PLVaultTests/BackupVectorExport).
        .testTarget(name: "GlasslineBackupTests", dependencies: ["GlasslineBackup"], resources: [.copy("Vectors")]),
    ],
    swiftLanguageModes: [.v6]
)
