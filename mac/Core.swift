import CryptoKit
import Foundation

struct Err: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
func check(_ ok: Bool, _ why: @autoclosure () -> String) throws { if !ok { throw Err(why()) } }
func text(_ e: Error) -> String { (e as? Err)?.message ?? e.localizedDescription }

let env = ProcessInfo.processInfo.environment
func truthy(_ name: String) -> Bool {
    guard let v = env[name], !v.isEmpty else { return false }
    return v != "0" && v.lowercased() != "false"
}
func envInt(_ name: String, _ range: ClosedRange<Int>, _ fallback: Int) -> Int {
    guard let v = env[name], let n = Int(v), range.contains(n) else { return fallback }
    return n
}
let timing = truthy("IEDT_TIMING")

// Standard output can be captured: plan mode runs the preview in this process and stores its JSON.
var captured: [String]?
func line(_ s: String) {
    if captured != nil { captured!.append(s); return }
    FileHandle.standardOutput.write(Data((s + "\n").utf8))
}
func printJson(_ j: J) { line(j.text) }
func note(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

let fm = FileManager.default
// Absolute path with . and .. removed. Symbolic links are kept as given.
func full(_ path: String, in dir: String? = nil) -> String {
    let p = (path as NSString).expandingTildeInPath
    let base = p.hasPrefix("/") ? p : (dir ?? fm.currentDirectoryPath) + "/" + p
    var parts: [Substring] = []
    for part in base.split(separator: "/") where part != "." {
        if part == ".." { _ = parts.popLast() } else { parts.append(part) }
    }
    return "/" + parts.joined(separator: "/")
}
func name(_ p: String) -> String { (p as NSString).lastPathComponent }
func folder(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
func stem(_ p: String) -> String { (name(p) as NSString).deletingPathExtension }
func ext(_ p: String) -> String { (p as NSString).pathExtension.lowercased() }
func join(_ a: String, _ b: String) -> String { (a as NSString).appendingPathComponent(b) }
func isFile(_ p: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &d) && !d.boolValue }
func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
func isJpeg(_ p: String) -> Bool { ["jpg", "jpeg"].contains(ext(p)) }

struct Stamp: Equatable { let bytes: Int, written: Int }  // written: modification time in nanoseconds since 1970
func stamp(_ path: String) -> Stamp? {
    var s = stat()
    guard stat(path, &s) == 0 else { return nil }
    return Stamp(bytes: Int(s.st_size), written: Int(s.st_mtimespec.tv_sec) * 1_000_000_000 + Int(s.st_mtimespec.tv_nsec))
}
func fileSize(_ p: String) -> Int { stamp(p)?.bytes ?? 0 }

// The folder behind symbolic links, so two names for one output folder share a job lock.
func realPath(_ path: String) -> String {
    var dir = path, rest = ""
    while !isDir(dir) && dir != "/" { rest = "/" + name(dir) + rest; dir = folder(dir) }
    guard let r = realpath(dir, nil) else { return path }
    defer { free(r) }
    let real = String(cString: r)
    return (real == "/" ? "" : real) + rest
}

func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 { bytes.map { String(format: "%02x", $0) }.joined() }
func hashText(_ s: String) -> String { hex(SHA256.hash(data: Data(s.utf8))) }
func hashFile(_ path: String) throws -> String {
    guard let f = FileHandle(forReadingAtPath: path) else { throw Err("Cannot read " + path) }
    defer { try? f.close() }
    var sha = SHA256()
    while try autoreleasepool(invoking: {
        guard let d = try f.read(upToCount: 4 << 20), !d.isEmpty else { return false }
        sha.update(data: d)
        return true
    }) {}
    return hex(sha.finalize())
}

private let isoFraction: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
func iso(_ d: Date = Date()) -> String { isoFraction.string(from: d) }
func parseIso(_ s: String) -> Date? { isoFraction.date(from: s) ?? ISO8601DateFormatter().date(from: s) }

// Fails when the file already exists: used to claim plans and to write new files only.
func createNew(_ path: String, _ text: String) throws {
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
    guard fd >= 0 else { throw Err("Cannot create " + path + ": " + String(cString: strerror(errno))) }
    let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try h.write(contentsOf: Data(text.utf8))
    try h.close()
}
// Write, flush to disk, then replace in one step.
func writeAtomic(_ path: String, _ text: String) throws {
    let tmp = path + "." + UUID().uuidString.lowercased() + ".tmp"
    try createNew(tmp, text)
    let fd = open(tmp, O_RDONLY)
    if fd >= 0 { _ = fcntl(fd, F_FULLFSYNC); close(fd) }
    guard rename(tmp, path) == 0 else {
        let why = String(cString: strerror(errno))
        unlink(tmp)
        throw Err("Cannot update " + path + ": " + why)
    }
}
// Moves without ever replacing an existing file. Across volumes the copy only gets the final name once complete.
func moveNew(_ from: String, _ to: String) throws {
    if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
    let why = errno
    guard why == EXDEV || why == ENOTSUP else { throw Err("Cannot move to " + to + ": " + String(cString: strerror(why))) }
    let part = to + "." + UUID().uuidString.lowercased() + ".tmp"
    do {
        try fm.copyItem(atPath: from, toPath: part)
        try check(!fm.fileExists(atPath: to), "Output already exists: " + to)
        try fm.moveItem(atPath: part, toPath: to)
        try fm.removeItem(atPath: from)
    } catch { try? fm.removeItem(atPath: part); throw error }
}

// Lock files replace the named mutexes of the Windows version. The system releases flock when a process ends.
final class Gate {
    private let fd: Int32
    private init(_ fd: Int32) { self.fd = fd }
    func release() { flock(fd, LOCK_UN); close(fd) }

    static func acquire(_ lock: String, _ resource: String) throws -> Gate {
        let dir = NSHomeDirectory() + "/Library/Application Support/iedt/locks"
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let timeout = envInt("IEDT_QUEUE_TIMEOUT_MS", 0...86_400_000, 3_600_000)
        let fd = open(join(dir, lock), O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        try check(fd >= 0, "Cannot open lock file in " + dir)
        let clock = Clock()
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if clock.ms >= Double(timeout) {
                close(fd)
                throw Err(timeout == 0 ? "Busy" : "Busy: timed out after \(timeout) ms waiting for \(resource)")
            }
            usleep(150_000)
        }
        return Gate(fd)
    }
}
struct Clock {
    private let start = DispatchTime.now().uptimeNanoseconds
    var ms: Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
    var seconds: Double { ms / 1000 }
}

// Quotes an argument for display so a command can be pasted into zsh or bash.
func quoteArg(_ a: String) -> String {
    let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./=:,+@%"))
    if !a.isEmpty && a.unicodeScalars.allSatisfy(plain.contains) { return a }
    return "'" + a.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

var exePath: String {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var b = [CChar](repeating: 0, count: Int(size) + 1)
    _NSGetExecutablePath(&b, &size)
    return realPath(folder(full(String(cString: b)))) + "/" + name(String(cString: b))
}
