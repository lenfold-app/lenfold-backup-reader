// The reader opens REAL Glassline backups. Tests/Vectors holds backups made by the Glassline app's
// own vault code (which this reader shares no code with), plus the SHA-256 of every original.

import Foundation
import Testing
import CryptoKit
@testable import GlasslineBackup

@Suite("Glassline backup test vectors")
struct RoundTripTests {
    struct Expected: Decodable {
        struct Item: Decodable { let title: String; let format: String; let size: Int; let sha256: String }
        let passcode: String; let recoveryKey: String; let album: String; let albumItemTitle: String; let items: [Item]
    }

    static func vector(_ name: String) throws -> (URL, Expected) {
        let dir = try #require(Bundle.module.url(forResource: "Vectors", withExtension: nil))
        let expected = try JSONDecoder().decode(Expected.self, from: Data(contentsOf: dir.appendingPathComponent("\(name).json")))
        return (dir.appendingPathComponent("\(name).glassline"), expected)
    }

    static func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    private func check(_ b: OpenedBackup, _ e: Expected) {
        #expect(b.items.count == e.items.count)
        for want in e.items {
            let got = b.items.first { $0.title == want.title }
            #expect(got?.format == want.format)
            #expect(got.map { Self.sha($0.original) } == want.sha256, "\(want.title) is byte-for-byte identical")
            #expect(got?.original.count == want.size)
        }
        #expect(b.albums.map(\.name) == [e.album])
        let inAlbum = b.items.first { !$0.albumIDs.isEmpty }
        #expect(inAlbum?.title == e.albumItemTitle)
    }

    @Test(arguments: ["argon2id", "pbkdf2-legacy"])
    func opensWithPasscode(_ name: String) throws {
        let (url, e) = try Self.vector(name)
        check(try GlasslineBackup.open(url, credential: .passcode(e.passcode)), e)
    }

    @Test(arguments: ["argon2id", "pbkdf2-legacy"])
    func opensWithRecoveryKey(_ name: String) throws {
        let (url, e) = try Self.vector(name)
        check(try GlasslineBackup.open(url, credential: .recoveryKey(e.recoveryKey.lowercased())), e)
    }

    @Test func wrongCredentialsAreRejected() throws {
        let (url, _) = try Self.vector("argon2id")
        #expect(throws: BackupError.wrongCredential) { try GlasslineBackup.open(url, credential: .passcode("nope")) }
        #expect(throws: BackupError.wrongCredential) { try GlasslineBackup.open(url, credential: .recoveryKey("AAAA-BBBB")) }
    }

    @Test func anyAlterationOrTruncationIsDetected() throws {
        let (url, e) = try Self.vector("argon2id")
        let bytes = try Data(contentsOf: url)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("glbr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        for offset in [bytes.count - 40, bytes.count / 2, 900] {
            var altered = bytes
            altered[offset] ^= 0x01
            let f = tmp.appendingPathComponent("altered-\(offset).glassline")
            try altered.write(to: f)
            #expect(throws: (any Error).self, "byte \(offset) flipped") { try GlasslineBackup.open(f, credential: .passcode(e.passcode)) }
        }
        let cut = tmp.appendingPathComponent("cut.glassline")
        try bytes.prefix(bytes.count - 100).write(to: cut)
        #expect(throws: (any Error).self) { try GlasslineBackup.open(cut, credential: .passcode(e.passcode)) }
        let notBackup = tmp.appendingPathComponent("photo.jpg")
        try Data("hello".utf8).write(to: notBackup)
        #expect(throws: BackupError.notABackup) { try GlasslineBackup.open(notBackup, credential: .passcode(e.passcode)) }
    }

    @Test func malformedRecoveryKeysAreRejected() {
        #expect(GlasslineBackup.decodeRecoveryKey("not-a-key") == nil)
        #expect(GlasslineBackup.decodeRecoveryKey("") == nil)
    }
}
