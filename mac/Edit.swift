import AppKit
import ApplicationServices
import IOKit.pwr_mgt

// Runs Edit for one photo: working copy, launch, retries, save, checks and cleanup.
// The controls themselves are in Controls.swift.
struct EditTask {
    var input: String, output: String?   // output nil: read settings only
    var xml: Bool                        // output is a Sony settings file
    var lookOptional: Bool               // batches may skip a look the camera does not offer
    var session: EditSession?
}
struct EditResult { var settings: J = .null, rendered: ImageFacts?, lookSkipped = false }

let editId = editInfo?["CFBundleIdentifier"] as? String ?? "com.sony.Edit"
func editPids() -> [pid_t] {
    NSRunningApplication.runningApplications(withBundleIdentifier: editId).filter { !$0.isTerminated }.map(\.processIdentifier)
}

// MARK: Silent mode

// Every run works in the background: Edit's window stays behind the user's windows and never takes the keyboard.
// Silent mode also keeps watching for the whole run and returns the front at once should Edit get it.
//
// Edit cannot be hidden instead. While it has no visible window it quits as soon as any of its small windows closes,
// even the list of a pop-up or the progress window of an export.
var silent = false
func readSilent(_ args: inout [String]) throws {
    let count = args.filter { $0 == "--silent" }.count
    args.removeAll { $0 == "--silent" }
    try check(count <= 1, "Duplicate --silent")
    silent = count > 0 || truthy("IEDT_SILENT")
    guard silent else { return }
    let verb = positionals(args).first
    try check(verb != "open", "open shows Edit to the user and cannot run silently")
    try check(verb != "flow" && !args.contains("--flow"), "--silent cannot drive Adobe Flow; export silently, then run the flow")
}

// MARK: Exporting without a file dialog

// Edit can send a photo to a registered program: it renders the picture in the registered format into its export
// folder and opens it with that program. IEDT registers a program that does nothing, so the picture is simply left in
// the folder. This is the only export in Edit that needs no file dialog, and file dialogs work only in front.
enum Handover {
    static let support = NSHomeDirectory() + "/Library/Application Support/iedt"
    static let receiver = support + "/IedtReceiver.app"
    static func title(tif: Bool) -> String { tif ? "iedt-tif" : "iedt-jpg" }
    private static let config = NSHomeDirectory() + "/Library/Preferences/Imaging Edge/Edit/config.xml"
    private static let original = support + "/edit-config.plist"  // {"config": the user's file} or {} when there was none

    // Call before starting Edit, which reads the file once. The user's file is kept on disk until Edit has closed.
    static func prepare(_ folder: String) throws {
        try installReceiver()
        if !isFile(original) {
            let old = fm.contents(atPath: config).map { ["config": $0] } ?? [:]
            try PropertyListSerialization.data(fromPropertyList: old, format: .xml, options: 0).write(to: URL(fileURLWithPath: original), options: .atomic)
        }
        let saved = fm.contents(atPath: config).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
        var c = saved?["Configuration"] as? [String: Any] ?? ["MonitorProfilePath": "", "UseMonitorProfile": 0, "WorkingColorSpace": 0]
        for k in c.keys where k.hasPrefix("RegisteredApplication") { c[k] = nil }
        func format(_ tif: Bool) -> [String: Any] { ["Type": tif ? 2 : 1, "BitCount": tif ? 16 : 8, "Quality": 100, "ColorSpace": 0, "Path": receiver, "Name": title(tif: tif)] }
        if c["ExportParameters"] == nil { c["ExportParameters"] = ["Type": 2, "BitCount": 16, "Quality": 100, "ColorSpace": 0, "Path": ""] as [String: Any] }
        c["RegisteredApplicationCount"] = 2
        c["RegisteredApplication_0"] = ["ExportParameters": format(true)]
        c["RegisteredApplication_1"] = ["ExportParameters": format(false)]
        c["ExportDirPath"] = folder
        try fm.createDirectory(atPath: iedt.folder(config), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["Configuration": c], format: .xml, options: 0).write(to: URL(fileURLWithPath: config), options: .atomic)
    }
    // Call only when Edit is not running, because Edit writes the file when it quits.
    static func restore() {
        guard let d = fm.contents(atPath: original), let old = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Data] else { return }
        do {
            if let file = old["config"] { try file.write(to: URL(fileURLWithPath: config), options: .atomic) } else if isFile(config) { try fm.removeItem(atPath: config) }
            try fm.removeItem(atPath: original)
        } catch { note("iedt-config not restored: " + text(error)) }
    }

    // The receiver is this program in an application folder. It has no window or Dock icon.
    private static func installReceiver() throws {
        let contents = receiver + "/Contents", binary = contents + "/MacOS/IedtReceiver"
        if isFile(binary) && fm.contentsEqual(atPath: binary, andPath: exePath) { return }
        try? fm.removeItem(atPath: receiver)
        try fm.createDirectory(atPath: contents + "/MacOS", withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "local.iedt.receiver", "CFBundleName": "IedtReceiver", "CFBundleExecutable": "IedtReceiver", "CFBundlePackageType": "APPL",
                                   "LSBackgroundOnly": true, "CFBundleDocumentTypes": [["CFBundleTypeRole": "Viewer", "LSHandlerRank": "None", "LSItemContentTypes": ["public.tiff", "public.jpeg"]] as [String: Any]]]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: URL(fileURLWithPath: contents + "/Info.plist"))
        try fm.copyItem(atPath: exePath, toPath: binary)
    }
}
private final class Receiver: NSObject, NSApplicationDelegate {
    private func quit(after s: Double) { DispatchQueue.main.asyncAfter(deadline: .now() + s) { exit(0) } }
    func applicationDidFinishLaunching(_ n: Notification) { quit(after: 20) }
    func application(_ app: NSApplication, open urls: [URL]) { quit(after: 1) }  // stay long enough for Edit to see the launch succeed
}
func runReceiver() -> Never {
    let d = Receiver()
    NSApplication.shared.delegate = d
    NSApplication.shared.run()
    exit(0)
}

// MARK: Starting and ending Edit

func openForUser(_ path: String) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-a", editApp, path]
    try p.run(); p.waitUntilExit()
    try check(p.terminationStatus == 0, "Could not open Edit")
}
// AppKit updates what it knows about other apps only while a run loop runs, which a command line tool has to do itself.
func frontApp() -> NSRunningApplication? {
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    return NSWorkspace.shared.frontmostApplication
}

final class EditSession {
    private var app: NSRunningApplication?
    private(set) var dir = ""  // working folder: photo copies and rendered pictures
    var pid: pid_t { app?.processIdentifier ?? 0 }
    var alive: Bool { app.map { !$0.isTerminated && kill($0.processIdentifier, 0) == 0 } ?? false }

    // One folder for the whole session, because Edit learns its export folder only when it starts.
    func prepare(beside place: String) throws {
        if alive { return }
        dir = join(place, "iedt-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Handover.prepare(dir)
    }
    // Opens a file in Edit without bringing it forward.
    func open(_ file: String) throws {
        let c = NSWorkspace.OpenConfiguration()
        c.activates = false; c.addsToRecentItems = false
        let fresh = !alive, before = frontApp(), done = DispatchSemaphore(value: 0)
        var opened: NSRunningApplication?, problem: Error?
        NSWorkspace.shared.open([URL(fileURLWithPath: file)], withApplicationAt: URL(fileURLWithPath: editApp), configuration: c) {
            opened = $0; problem = $1; done.signal()
        }
        try check(done.wait(timeout: .now() + 40) == .success, "Timeout: start Edit")
        guard let opened, problem == nil else { throw Err("Could not start Edit: " + (problem.map(text) ?? "unknown error")) }
        app = opened
        if fresh { startGuard(opened.processIdentifier) }
        if let before, before.processIdentifier != pid { userApp = before }
        guardFrontUntil = Date().addingTimeInterval(silent ? .infinity : 10)
        Edit.stayBehind = { [weak self] in self?.stayBehind() }
        stayBehind()
    }
    // Edit never needs the front. macOS sometimes gives it the front shortly after it starts; hand it back at once.
    // Later on, a visible Edit in front means that the user has clicked it, so only silent mode keeps watching.
    private var userApp: NSRunningApplication?, guardFrontUntil = Date.distantPast
    private func stayBehind() {
        guard alive, Date() < guardFrontUntil, let front = frontApp() else { return }
        if front.processIdentifier != pid { userApp = front; return }
        userApp?.activate()
        if let u = userApp, frontApp()?.processIdentifier == pid { UI.app(u.processIdentifier).set(kAXFrontmostAttribute, kCFBooleanTrue) }
        if timing { note("iedt-front " + J.object([("returnedTo", J(userApp?.localizedName))]).text) }
    }
    // Ends only the Edit this session started, removes the working folder and puts the user's configuration back.
    func close() {
        if alive, let app {
            app.terminate()
            let clock = Clock()
            while alive && clock.seconds < 2 { wakeEdit(pid); usleep(100_000) }
            if alive { kill(app.processIdentifier, SIGKILL) }
            while alive && clock.seconds < 8 { usleep(100_000) }
        }
        app = nil
        Edit.stayBehind = nil
        Handover.restore()
        if !dir.isEmpty && !truthy("IEDT_KEEP_TEMP") { removeFolder(dir) }
        dir = ""
    }
}
// The folder's name holds a fresh UUID, so nothing else can live there.
private func removeFolder(_ dir: String) {
    for _ in 0..<10 where isDir(dir) { do { try fm.removeItem(atPath: dir) } catch { usleep(200_000) } }
}

// A small second process that ends Edit if this CLI dies first (Ctrl+C, a timeout, a crash), so no busy or hidden
// Edit is left behind. It exits as soon as either process ends.
let guardVerb = "__guard"
private func startGuard(_ pid: pid_t) {
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr); defer { posix_spawnattr_destroy(&attr) }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))  // Ctrl+C in the terminal must not reach it
    var files: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&files); defer { posix_spawn_file_actions_destroy(&files) }
    for fd in Int32(0)...2 { posix_spawn_file_actions_addopen(&files, fd, "/dev/null", O_RDWR, 0) }
    let args = [exePath, guardVerb, String(getpid()), String(pid)]
    var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var child: pid_t = 0
    if posix_spawn(&child, exePath, &files, &attr, &argv, environ) != 0 { note("iedt-guard could not start") }
}
func guardEdit(_ args: [String]) -> Int32 {
    guard args.count == 3, let owner = pid_t(args[1]), let edit = pid_t(args[2]) else { return 2 }
    guard NSRunningApplication(processIdentifier: edit)?.bundleIdentifier == editId else { return 2 }
    let q = kqueue()
    for p in [owner, edit] {
        var e = kevent(ident: UInt(p), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        if kevent(q, &e, 1, nil, 0, nil) != 0 { if p == owner { endOrphan(edit) }; return 0 }
    }
    var e = kevent()
    while kevent(q, nil, 0, &e, 1, nil) < 0 && errno == EINTR {}
    if e.ident == UInt(owner) { endOrphan(edit) }
    return 0
}
private func endOrphan(_ edit: pid_t) {
    kill(edit, SIGKILL)
    for _ in 0..<50 where kill(edit, 0) == 0 { usleep(100_000) }
    Handover.restore()
}

// MARK: Running one photo

struct Timer {
    private var total = Clock(), lap = Clock(), phases: [J] = []
    mutating func mark(_ name: String) { phases.append(["name": J(name), "ms": J(Int(lap.ms))]); lap = Clock() }
    func emit(_ command: String, _ pid: pid_t, error: String? = nil) {
        if timing { note("iedt-timing " + J.object([("command", J(command)), ("pid", J(Int(pid))), ("ok", J(error == nil)), ("totalMs", J(Int(total.ms))), ("phases", .array(phases)), ("error", J(error))]).text) }
    }
}

func wait<T>(_ step: String, _ seconds: Double = 40, every: UInt32 = 120_000, _ find: () throws -> T?) throws -> T {
    let clock = Clock()
    repeat {
        Edit.stayBehind?()
        if let v = try find() { return v }
        usleep(every)
    } while clock.seconds < seconds
    throw Err("Timeout: " + step)
}

private var awake: IOPMAssertionID = 0
// Holds off idle sleep until this process ends, then runs one photo while no other export is using Edit.
func export(_ task: EditTask) throws -> EditResult {
    try requireAccess()
    if awake == 0 { IOPMAssertionCreateWithName("PreventUserIdleSystemSleep" as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "iedt export" as CFString, &awake) }
    let gate = try Gate.acquire("export", "another IEDT export")
    defer { gate.release() }
    return try runEdit(task)
}

// Errors another attempt cannot fix. Everything else (timing in Edit's windows) gets IEDT_RETRIES more attempts.
private let permanent = ["Please close Sony Edit first", "Unsupported Edit", "Accessibility permission", "Look unavailable on this RAW", "RAW file"]
func runEdit(_ task: EditTask) throws -> EditResult {
    try requireAccess()
    let retries = envInt("IEDT_RETRIES", 0...3, 1)
    var attempt = 0
    while true {
        do { return try autoreleasepool { try runOnce(task) } } catch {
            let why = text(error)
            if attempt >= retries || task.output.map(isFile) == true || permanent.contains(where: why.hasPrefix) { throw error }
            attempt += 1
            note("iedt-retry " + J.object([("input", J(name(task.input))), ("attempt", J(attempt)), ("error", J(why))]).text)
        }
    }
}

private func runOnce(_ task: EditTask) throws -> EditResult {
    var timer = Timer(), result = EditResult()
    let session = task.session ?? EditSession(), running = editPids(), jpeg = isJpeg(task.input), label = jpeg ? "jpeg" : "arw"
    try check(running.isEmpty || (session.alive && running == [session.pid]), "Please close Sony Edit first")
    if !jpeg, let problem = rawProblem(task.input) { throw Err(problem) }
    if running.isEmpty { Handover.restore() }  // left over if both a run and its guard were killed
    do {
        try session.prepare(beside: task.output.map(folder) ?? realPath(NSTemporaryDirectory()))
        let copy = join(session.dir, UUID().uuidString.lowercased() + (jpeg ? ".JPG" : ".ARW"))
        try fm.copyItem(atPath: task.input, toPath: copy)
        chmod(copy, 0o644)
        if jpeg { try normalizeMirroredJpeg(copy) }
        let orientation = try jpeg ? readImage(copy).orientation : rawOrientation(copy)
        timer.mark("prepare")
        let edit = Edit(session, copy)
        try edit.open()
        timer.mark("launch")
        if jpeg { result.settings = try edit.adjustJpeg() } else { (result.settings, result.lookSkipped) = try edit.adjustRaw(task) }
        timer.mark("tune")
        if let output = task.output, !task.xml {
            let tif = ext(output).hasPrefix("t"), made = try jpeg ? edit.saveJpeg() : edit.export(tif: tif)
            timer.mark("render")
            var facts = try readImage(made, bits: tif ? 16 : 8)
            try verifyGeometry(orientation, facts)
            try edit.close()
            try moveNew(made, output)
            if let s = stamp(output) { facts.path = output; facts.written = s.written; facts.bytes = s.bytes }
            result.rendered = facts
        }
        let pid = session.pid
        try edit.close()  // does nothing when the photo is closed already
        if task.session == nil { session.close() } else { try? fm.removeItem(atPath: copy) }
        timer.mark("close"); timer.emit(label, pid)
        return result
    } catch {
        let pid = session.pid
        timer.emit(label, pid, error: text(error))
        session.close()
        throw Err(text(error) + " | Edit PID \(pid)")
    }
}
// Edit stores pixels as shot and writes the rotation to the EXIF orientation.
private func verifyGeometry(_ before: Int, _ image: ImageFacts) throws {
    if option("rotate") != 0 {
        let turns = [1, 6, 3, 8], start = turns.firstIndex(of: before)
        try check(start != nil && image.orientation == turns[(start! + option("rotate") / 90) % 4], "EXIF rotation mismatch: source \(before), output \(image.orientation)")
    }
    if option("crop-width") > 0 {
        try check(image.displayWidth == option("crop-width") && image.displayHeight == option("crop-height"), "Rendered crop mismatch: \(image.displayWidth)x\(image.displayHeight)")
    }
}
func dumpEdit() throws -> Int32 {
    try requireAccess()
    guard let pid = editPids().first else { throw Err("Edit is not running") }
    UI.app(pid).dump()
    return 0
}
