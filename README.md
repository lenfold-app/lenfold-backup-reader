# lenfold-backup-reader

> Lenfold was called Glassline until December 2026. Backups keep the `.glassline` file extension, and this reader opens backups made under either name.

**Your photos shouldn't depend on any app, including ours.**

This free, open-source command-line tool opens a **Lenfold** backup on a Mac and saves your original photos and videos, without the Lenfold app, an iPhone, an account or the internet. If Lenfold ever disappeared, your backups would still open.

- It's a separate implementation of the published format ([FORMAT.md](FORMAT.md)) and shares no code with the app.
- It uses Apple CryptoKit plus the official Argon2 reference implementation (vendored unmodified; see `Sources/Argon2Ref/VENDORED.md`).
- It verifies every item before it saves anything, and it never overwrites existing files.
- It makes no network connections.

## Build
Requires macOS 15+ and Xcode or the Swift toolchain.
```bash
swift build -c release
```
The tool is then at `.build/release/lenfold-backup-reader`.

## Use
```bash
# Save everything (asks for your passcode):
lenfold-backup-reader "Lenfold Backup.glassline" ~/Desktop/My-Photos

# Use your recovery key instead:
lenfold-backup-reader "Lenfold Backup.glassline" ~/Desktop/My-Photos --recovery-key

# Just list what's inside:
lenfold-backup-reader "Lenfold Backup.glassline" --list
```
- Photos in an album go in a folder named after that album. Everything else goes in the main folder.
- Files keep their original format (HEIC, JPEG, PNG, MOV and so on) and their original dates.
- The passcode or key is typed without being shown. For scripts, pipe it in on standard input.

## Test
```bash
swift test
```
`Tests/LenfoldBackupTests/Vectors` holds real backups made by the Lenfold app's own code, and the SHA-256 of every original. The tests check that this reader recovers each file byte-for-byte, with the passcode and with the recovery key, and that wrong, altered or truncated files are rejected.

## Security notes
- Anyone with a backup file can try to guess its passcode offline. Argon2id makes each guess expensive, but use a long passcode. The 256-bit recovery key can't be guessed.
- Decrypted files are written where you choose. Treat that folder as you would the photos themselves.
- Status: pre-release, pending independent security review. Please report issues to gpsfxdesign@gmail.com.

## License
Apache License 2.0 (see `LICENSE`). The vendored Argon2 code is CC0 / Apache 2.0 (`Sources/Argon2Ref/LICENSE`).
