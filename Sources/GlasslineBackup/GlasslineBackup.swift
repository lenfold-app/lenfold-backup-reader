// Independent implementation of the Glassline backup format (FORMAT.md). No Glassline app code.

import Foundation
import CryptoKit
import CommonCrypto
import Argon2Ref

public enum BackupError: Error, CustomStringConvertible, Equatable {
    case notABackup, malformed(String), wrongCredential, damaged(String), unsupported(String)
    public var description: String {
        switch self {
        case .notABackup: "This isn't a Glassline backup file."
        case .malformed(let why): "The backup file is malformed (\(why))."
        case .wrongCredential: "That passcode or recovery key doesn't open this backup."
        case .damaged(let why): "The backup is damaged or has been altered (\(why))."
        case .unsupported(let why): "Unsupported backup: \(why)."
        }
    }
}

public enum Credential { case passcode(String), recoveryKey(String) }

public struct BackupItem: Sendable {
    public let id: String
    public let kind: String
    public let format: String
    public let title: String
    public let capturedAt: Date
    public let favorite: Bool
    public let albumIDs: [String]
    public let original: Data
}

public struct BackupAlbum: Sendable { public let id: String; public let name: String; public let locked: Bool }

public struct OpenedBackup: Sendable {
    public let archiveID: String
    public let createdAt: Date
    public let items: [BackupItem]
    public let albums: [BackupAlbum]
}

// MARK: - Wire structures (FORMAT.md §2, §4)

struct Header: Decodable {
    struct Argon: Decodable { let memoryKiB: UInt32; let iterations: UInt32; let parallelism: UInt32 }
    let format: String
    let archiveID: String
    let createdAt: Date
    let iterations: UInt32
    let passSalt: Data
    let argon2: Argon?
    let passWrap: Data
    let recEphemeralPublic: Data
    let recWrap: Data
}

struct Manifest: Decodable {
    struct Item: Decodable {
        let id: String; let kind: String; let format: String; let title: String
        let capturedAt: Date; let favorite: Bool; let albumIDs: [String]
    }
    struct Album: Decodable { let id: String; let name: String; let locked: Bool }
    let items: [Item]
    let albums: [Album]
    let objectKeys: [String: Data]
}

// MARK: - Reading

public enum GlasslineBackup {
    static let magic = Data("GLAR1\n".utf8)

    /// Opens, decrypts and authenticates the whole backup. Throws without returning partial data.
    public static func open(_ url: URL, credential: Credential) throws -> OpenedBackup {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var r = Cursor(data)
        guard (try? r.take(6)) == magic else { throw BackupError.notABackup }
        let hLen = Int(try r.u32())
        guard (1...65_536).contains(hLen) else { throw BackupError.malformed("header size") }
        let header: Header
        do { header = try JSONDecoder().decode(Header.self, from: try r.take(hLen)) } catch { throw BackupError.malformed("header") }
        guard header.format == "GLAR1" else { throw BackupError.unsupported("format \(header.format)") }

        let ak = try archiveKey(header, credential)
        let mLen = Int(try r.u32())
        guard (1...(64 << 20)).contains(mLen) else { throw BackupError.malformed("manifest size") }
        let manifestPlain: Data
        do {
            manifestPlain = try gcmOpen(try r.take(mLen), key: hkdf(ak, salt: Data(), info: "GL/v0/manifest"),
                                        aad: "GLAR1/manifest/\(header.archiveID)")
        } catch { throw BackupError.damaged("manifest") }
        let manifest: Manifest
        do { manifest = try JSONDecoder().decode(Manifest.self, from: manifestPlain) } catch { throw BackupError.malformed("manifest JSON") }
        let objKeysKey = hkdf(ak, salt: Data(), info: "GL/v0/objkeys")

        var bodies: [String: Data] = [:]
        while !r.atEnd {
            let idLen = Int(try r.u32())
            guard (1...128).contains(idLen) else { throw BackupError.malformed("object id length") }
            guard let id = String(data: try r.take(idLen), encoding: .utf8) else { throw BackupError.malformed("object id") }
            let kind = try r.take(1)[0]
            guard kind <= 1 else { throw BackupError.malformed("object kind") }
            let len = try r.u64()
            guard len <= UInt64(data.count) else { throw BackupError.malformed("object length") }
            let tag = "\(id)/\(kind == 1 ? "t" : "o")"
            guard bodies[tag] == nil else { throw BackupError.damaged("duplicate object") }
            bodies[tag] = try r.take(Int(len))
        }

        var items: [BackupItem] = []
        for it in manifest.items {
            guard let o = bodies.removeValue(forKey: "\(it.id)/o"), let t = bodies.removeValue(forKey: "\(it.id)/t"),
                  let ow = manifest.objectKeys["\(it.id)/o"], let tw = manifest.objectKeys["\(it.id)/t"] else {
                throw BackupError.damaged("an item is missing")
            }
            do {
                let ok = try gcmOpen(ow, key: objKeysKey, aad: "GLAR1/objkey/\(it.id)/o")
                let tk = try gcmOpen(tw, key: objKeysKey, aad: "GLAR1/objkey/\(it.id)/t")
                _ = try readGLO1(t, objectID: it.id + "-t", key: SymmetricKey(data: tk))   // authenticate the thumbnail too
                let original = try readGLO1(o, objectID: it.id, key: SymmetricKey(data: ok))
                items.append(BackupItem(id: it.id, kind: it.kind, format: it.format, title: it.title,
                                        capturedAt: it.capturedAt, favorite: it.favorite, albumIDs: it.albumIDs, original: original))
            } catch let e as BackupError { throw e } catch { throw BackupError.damaged("item failed authentication") }
        }
        guard bodies.isEmpty else { throw BackupError.damaged("unexpected extra objects") }
        return OpenedBackup(archiveID: header.archiveID, createdAt: header.createdAt, items: items,
                            albums: manifest.albums.map { BackupAlbum(id: $0.id, name: $0.name, locked: $0.locked) })
    }

    // MARK: Archive key (FORMAT.md §3)

    static func archiveKey(_ h: Header, _ credential: Credential) throws -> SymmetricKey {
        do {
            switch credential {
            case .passcode(let passcode):
                let password = Data(passcode.precomposedStringWithCanonicalMapping.utf8)
                let pk: Data
                if let a = h.argon2 {
                    guard (1024...1_048_576).contains(a.memoryKiB), (1...10).contains(a.iterations), (1...4).contains(a.parallelism) else {
                        throw BackupError.unsupported("Argon2id parameters out of range")
                    }
                    pk = try argon2id(password, salt: h.passSalt, t: a.iterations, mKiB: a.memoryKiB, p: a.parallelism)
                } else {
                    guard (10_000...10_000_000).contains(h.iterations) else { throw BackupError.unsupported("PBKDF2 iterations") }
                    pk = try pbkdf2(password, salt: h.passSalt, iterations: h.iterations)
                }
                var ikm = Data(); appendU32(&ikm, UInt32(pk.count)); ikm.append(pk)
                let kek = hkdf(SymmetricKey(data: ikm), salt: h.passSalt, info: "GL/v0/archive/kek/pw")
                return SymmetricKey(data: try gcmOpen(h.passWrap, key: kek, aad: "GLAR1/ak/pass/\(h.archiveID)"))
            case .recoveryKey(let code):
                guard let rk = decodeRecoveryKey(code) else { throw BackupError.wrongCredential }
                let seed = hkdf(SymmetricKey(data: rk), salt: Data(), info: "GL/v0/recovery/x25519")
                let priv = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: seed.withUnsafeBytes { Data($0) })
                let shared = try priv.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: h.recEphemeralPublic))
                let kek = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: h.recEphemeralPublic,
                                                         sharedInfo: Data("GL/v0/archive/rec/\(h.archiveID)".utf8), outputByteCount: 32)
                return SymmetricKey(data: try gcmOpen(h.recWrap, key: kek, aad: "GLAR1/ak/rec/\(h.archiveID)"))
            }
        } catch let e as BackupError where e != .wrongCredential {
            throw e
        } catch {
            throw BackupError.wrongCredential
        }
    }

    /// Crockford Base32 recovery key with a 2-byte SHA-256 checksum (FORMAT.md §3b).
    public static func decodeRecoveryKey(_ code: String) -> Data? {
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        var value = 0, bits = 0, bytes = Data()
        for ch in code.uppercased() {
            let c: Character = ch == "O" ? "0" : (ch == "I" || ch == "L") ? "1" : ch
            if c == "-" || c == " " { continue }
            guard let idx = alphabet.firstIndex(of: c) else { return nil }
            value = (value << 5) | idx; bits += 5
            if bits >= 8 { bytes.append(UInt8((value >> (bits - 8)) & 0xFF)); bits -= 8 }
            value &= (1 << bits) - 1
        }
        guard bytes.count >= 34 else { return nil }
        let rk = bytes.prefix(32)
        guard Data(SHA256.hash(data: Data("GL/rk-check".utf8) + rk).prefix(2)) == bytes.subdata(in: 32..<34) else { return nil }
        return Data(rk)
    }

    // MARK: GLO1 (FORMAT.md §5)

    static func readGLO1(_ d: Data, objectID: String, key: SymmetricKey) throws -> Data {
        var r = Cursor(d)
        guard try r.take(4) == Data("GLO1".utf8) else { throw BackupError.damaged("object header") }
        let chunkSize = try r.u32(), count = try r.u32(), length = try r.u64()
        guard chunkSize > 0, chunkSize <= 16 << 20, count > 0, count <= 1 << 22 else { throw BackupError.malformed("object bounds") }
        var out = Data()
        for i in 0..<UInt64(count) {
            let len = Int(try r.u32())
            guard len >= 16, len <= Int(chunkSize) + 16 else { throw BackupError.malformed("chunk length") }
            let body = try r.take(len)
            var nonce = Data(count: 4); appendU64(&nonce, i)
            var aad = Data("GLO1".utf8); aad.append(Data(objectID.utf8)); appendU64(&aad, i); appendU32(&aad, count)
            aad.append(i == UInt64(count) - 1 ? 1 : 0)
            let box = try AES.GCM.SealedBox(nonce: .init(data: nonce), ciphertext: body.prefix(len - 16), tag: body.suffix(16))
            out.append(try AES.GCM.open(box, using: key, authenticating: aad))
        }
        guard r.atEnd, UInt64(out.count) == length else { throw BackupError.damaged("object length") }
        return out
    }

    // MARK: Primitives

    static func hkdf(_ ikm: SymmetricKey, salt: Data, info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data(info.utf8), outputByteCount: 32)
    }

    static func gcmOpen(_ combined: Data, key: SymmetricKey, aad: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: key, authenticating: Data(aad.utf8))
    }

    static func argon2id(_ password: Data, salt: Data, t: UInt32, mKiB: UInt32, p: UInt32) throws -> Data {
        var out = Data(count: 32)
        let rc = out.withUnsafeMutableBytes { o in password.withUnsafeBytes { pw in salt.withUnsafeBytes { s in
            argon2id_hash_raw(t, mKiB, p, pw.baseAddress, pw.count, s.baseAddress, s.count, o.baseAddress, 32)
        } } }
        guard rc == ARGON2_OK.rawValue else { throw BackupError.malformed("Argon2id error \(rc)") }
        return out
    }

    static func pbkdf2(_ password: Data, salt: Data, iterations: UInt32) throws -> Data {
        var out = [UInt8](repeating: 0, count: 32)
        let status = password.withUnsafeBytes { pw in salt.withUnsafeBytes { s in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw.baseAddress?.assumingMemoryBound(to: Int8.self), pw.count,
                                 s.baseAddress?.assumingMemoryBound(to: UInt8.self), s.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &out, 32)
        } }
        guard status == kCCSuccess else { throw BackupError.malformed("PBKDF2") }
        return Data(out)
    }

    static func appendU32(_ d: inout Data, _ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
    static func appendU64(_ d: inout Data, _ v: UInt64) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
}

struct Cursor {
    let data: Data
    var at: Int
    init(_ d: Data) { data = d; at = d.startIndex }
    var atEnd: Bool { at == data.endIndex }
    mutating func take(_ n: Int) throws -> Data {
        guard n >= 0, at + n <= data.endIndex else { throw BackupError.malformed("truncated") }
        defer { at += n }
        return data.subdata(in: at..<(at + n))
    }
    mutating func u32() throws -> UInt32 { try take(4).reduce(0) { ($0 << 8) | UInt32($1) } }
    mutating func u64() throws -> UInt64 { try take(8).reduce(0) { ($0 << 8) | UInt64($1) } }
}
