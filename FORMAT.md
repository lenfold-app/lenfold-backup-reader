# Lenfold backup file format (GLAR1)

> Lenfold was called Glassline until December 2026. Backups keep the `.glassline` file extension, and this reader opens backups made under either name.

This document is enough to write your own reader for a Lenfold backup (`.glassline` file), in any language, without Lenfold. `lenfold-backup-reader` in this folder is one independent implementation of it.

All integers are **big-endian**. "AES-GCM" is AES-256-GCM with a 12-byte nonce and a 16-byte tag. A **sealed box** is `nonce (12) ‖ ciphertext ‖ tag (16)`. "HKDF" is HKDF-SHA256.

## 1. File layout
```
magic        "GLAR1\n"                      6 bytes
headerLen    u32
header       JSON (UTF-8), headerLen bytes  — not encrypted
manifestLen  u32
manifest     sealed box, manifestLen bytes  — encrypted
objects      repeated until end of file:
  idLen      u32  (1…128)
  id         UTF-8, idLen bytes
  kind       u8   (0 = original, 1 = thumbnail)
  len        u64
  body       GLO1 object, len bytes          — encrypted
```

## 2. Header (JSON)
| Key | Type | Meaning |
|---|---|---|
| `format` | string | `"GLAR1"` |
| `archiveID` | string | Unique backup ID; bound into every key wrap |
| `createdAt` | number | Seconds since 2001-01-01 00:00:00 UTC (Apple reference date) |
| `iterations` | number | PBKDF2 iterations (used only when `argon2` is absent) |
| `passSalt` | base64 | 16-byte salt for the passcode |
| `argon2` | object or absent | `{ "memoryKiB", "iterations", "parallelism" }`. Present means Argon2id; absent means PBKDF2 (older backups) |
| `passWrap` | base64 | Sealed box: the Archive Key (AK), wrapped for the passcode |
| `recEphemeralPublic` | base64 | 32-byte X25519 public key |
| `recWrap` | base64 | Sealed box: the AK, wrapped for the recovery key |

## 3. Getting the Archive Key (AK, 32 bytes)

### 3a. With the passcode
1. Normalise the passcode to Unicode NFC and encode it as UTF-8.
2. `pk` = **Argon2id**(password, salt = `passSalt`, t = `argon2.iterations`, m = `argon2.memoryKiB` KiB, p = `argon2.parallelism`, version 0x13, output 32 bytes).
   If `argon2` is absent, use `pk` = **PBKDF2-HMAC-SHA256**(password, `passSalt`, `iterations`, 32 bytes) instead.
3. `kek` = HKDF(ikm = `u32(len(pk)) ‖ pk`, salt = `passSalt`, info = `"GL/v0/archive/kek/pw"`, length 32).
4. AK = AES-GCM-open(`passWrap`, key `kek`, aad = `"GLAR1/ak/pass/" + archiveID`).

### 3b. With the recovery key
1. Decode the recovery key (`XXXX-XXXX-…`, Crockford Base32, alphabet `0123456789ABCDEFGHJKMNPQRSTVWXYZ`, ignoring `-` and spaces; read `O` as `0`, and `I` or `L` as `1`). Pack the 5-bit values MSB-first into bytes. The first 32 bytes are `rk`; the next 2 bytes must equal `SHA-256("GL/rk-check" ‖ rk)[0..2]`.
2. `seed` = HKDF(ikm = `rk`, salt = empty, info = `"GL/v0/recovery/x25519"`, length 32). This is the X25519 private key.
3. `shared` = X25519(`seed`, `recEphemeralPublic`).
4. `kek` = HKDF(ikm = `shared`, salt = `recEphemeralPublic`, info = `"GL/v0/archive/rec/" + archiveID`, length 32).
5. AK = AES-GCM-open(`recWrap`, key `kek`, aad = `"GLAR1/ak/rec/" + archiveID`).

## 4. Manifest
- `manifestKey` = HKDF(ikm = AK, salt = empty, info = `"GL/v0/manifest"`, 32).
- Plaintext = AES-GCM-open(manifest, `manifestKey`, aad = `"GLAR1/manifest/" + archiveID`). It's JSON:
  - `items`: an array of records. Fields: `id`, `kind` (`"photo"`/`"video"`), `format` (e.g. `"HEIC"`, `"JPEG"`, `"PNG"`, `"MOV"`, `"MP4"`, `"DNG"`), `title`, `capturedAt`, `importedAt` (dates as in §2), `favorite`, `albumIDs`, `tags`, `labels`, `ocr`, `sizeBytes`, `duration`, `version`, `aspect`, and two vault-internal key fields (`objKey`, `thumbKey`) that readers ignore.
  - `albums`: an array of `{ id, name, locked, coverID?, createdAt }`.
  - `objectKeys`: maps `"<id>/o"` (original) and `"<id>/t"` (thumbnail) to a sealed box holding that object's 32-byte key:
    `objKeysKey` = HKDF(AK, salt empty, info `"GL/v0/objkeys"`, 32); key = AES-GCM-open(box, `objKeysKey`, aad `"GLAR1/objkey/<id>/o"` or `…/t`).

## 5. GLO1 objects (each original and thumbnail)
```
magic       "GLO1"
chunkSize   u32   (≤ 16 MiB)
chunkCount  u32
plainLength u64
chunks      chunkCount × ( u32 len ‖ ciphertext ‖ tag(16) )
```
- Chunk `i` (from 0) uses nonce `00 00 00 00 ‖ u64(i)`. Each object has its own random key, so nonces never repeat under a key.
- AAD for chunk `i` = `"GLO1" ‖ objectID ‖ u64(i) ‖ u32(chunkCount) ‖ u8(isLast)`. The `objectID` is the item `id` for originals and `id + "-t"` for thumbnails.
- Concatenate the chunk plaintexts. The total must equal `plainLength`, and nothing may follow the last chunk.

## 6. Integrity rules a reader must enforce
- Every manifest item must have exactly one original and one thumbnail object. Fail on missing, duplicate or extra objects.
- Every chunk must authenticate. Any failure means the backup is damaged or altered, so don't output partial data as if it were good.
- Bound all lengths before reading. A file can be crafted, so treat it as untrusted.

## 7. Notes
- Backups are portable: they don't depend on any iPhone, Keychain, account or server.
- The passcode wrap can be guessed offline by anyone who has the file. Argon2id makes each guess expensive, but a long passcode matters. The recovery key (256 bits) can't be guessed.
- Format status: **pre-release**, pending independent review. A future format will use a new magic (`GLAR2`), and readers should reject anything they don't understand.
