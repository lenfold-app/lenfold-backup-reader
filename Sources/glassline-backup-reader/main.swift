// glassline-backup-reader — open a Glassline backup on a Mac and save the original photos and videos.
//
//   glassline-backup-reader <backup-file> <output-folder> [--recovery-key] [--list]
//
// Asks for the passcode (or, with --recovery-key, the recovery key) without echoing it. Nothing
// is written until the whole backup has been verified. Existing files are never overwritten.

import Foundation
import GlasslineBackup

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

/// Asks without echoing when run in Terminal; reads one line from standard input when piped
/// (for scripts), e.g. `pbpaste | glassline-backup-reader backup.glassline out --recovery-key`.
func readSecret(_ prompt: String) -> String {
    if isatty(STDIN_FILENO) == 0 {
        guard let line = readLine(strippingNewline: true) else { fail("no passcode on standard input") }
        return line
    }
    guard let raw = getpass(prompt) else { fail("couldn't read input") }
    return String(cString: raw)
}

let args = Array(CommandLine.arguments.dropFirst())
let flags = Set(args.filter { $0.hasPrefix("--") })
let paths = args.filter { !$0.hasPrefix("--") }
if flags.contains("--help") || paths.isEmpty || (!flags.contains("--list") && paths.count < 2) {
    print("""
    glassline-backup-reader: open a Glassline backup without the app.

    usage:
      glassline-backup-reader <backup-file> <output-folder> [--recovery-key]
      glassline-backup-reader <backup-file> --list [--recovery-key]

    You'll be asked for your passcode, or your recovery key with --recovery-key.
    Every item is verified before anything is saved. Existing files are never overwritten.
    """)
    exit(paths.isEmpty ? 1 : 0)
}

let backupURL = URL(fileURLWithPath: paths[0])
let credential: Credential = flags.contains("--recovery-key")
    ? .recoveryKey(readSecret("Recovery key: "))
    : .passcode(readSecret("Passcode: "))

print("Opening and verifying the backup…")
let backup: OpenedBackup
do { backup = try GlasslineBackup.open(backupURL, credential: credential) } catch { fail("\(error)") }

let albumNames = Dictionary(uniqueKeysWithValues: backup.albums.map { ($0.id, $0.name) })
let created = backup.createdAt.formatted(date: .abbreviated, time: .shortened)
print("Verified: \(backup.items.count) item(s), \(backup.albums.count) album(s), backed up \(created).")

if flags.contains("--list") {
    for item in backup.items {
        let albums = item.albumIDs.compactMap { albumNames[$0] }.joined(separator: ", ")
        print("  \(item.capturedAt.formatted(date: .numeric, time: .omitted))  \(item.format.lowercased())  \(item.title)\(albums.isEmpty ? "" : "  [\(albums)]")")
    }
    exit(0)
}

func fileExtension(_ format: String) -> String {
    switch format.uppercased() {
    case "HEIC": "heic"; case "JPEG": "jpg"; case "PNG": "png"; case "TIFF": "tiff"; case "PDF": "pdf"
    case "MOV", "PRORES": "mov"; case "MP4": "mp4"; default: "dng"
    }
}

func safeName(_ s: String) -> String {
    let cleaned = s.map { "/:\\\0".contains($0) ? "-" : $0 }
    return String(String(cleaned).prefix(80)).trimmingCharacters(in: .whitespaces)
}

let outDir = URL(fileURLWithPath: paths[1], isDirectory: true)
do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) } catch { fail("can't create \(outDir.path)") }

var saved = 0
for item in backup.items {
    // Items in albums go in a folder per album (the first one); the rest go in the main folder.
    var folder = outDir
    if let first = item.albumIDs.first, let name = albumNames[first] {
        folder = outDir.appendingPathComponent(safeName(name), isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let base = safeName("\(item.capturedAt.formatted(.iso8601.year().month().day())) \(item.title)")
    var url = folder.appendingPathComponent(base).appendingPathExtension(fileExtension(item.format))
    var n = 2
    while FileManager.default.fileExists(atPath: url.path) {
        url = folder.appendingPathComponent("\(base) (\(n))").appendingPathExtension(fileExtension(item.format)); n += 1
    }
    guard FileManager.default.createFile(atPath: url.path, contents: item.original) else { fail("couldn't write \(url.path)") }
    try? FileManager.default.setAttributes([.modificationDate: item.capturedAt, .creationDate: item.capturedAt], ofItemAtPath: url.path)
    saved += 1
}
print("Saved \(saved) original(s) to \(outDir.path)")
