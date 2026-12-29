import Darwin
import Foundation

let iedtVersion = "1.0.0"
let updateProject = "iedt"
let updateScriptName = "creative_update.py"
let autoUpdateVariable = "CREATIVE_UPDATE_IEDT"
let updateHelp = """
Usage: iedt update [--check|--rollback|--auto] [--json] [--yes]
  Default action is upgrade. --check checks for an update, --rollback restores the previous version.
  --auto is silent except for reminders on stderr. --json selects helper JSON output; --yes skips confirmation.
  The command runs creative_update.py iedt 1.0.0 from the installation folder and forwards its output and exit code.
  Python 3 is required. Set IEDT_PYTHON to choose an interpreter; otherwise /usr/bin/env finds python3.
  CREATIVE_UPDATE_IEDT: 0/false/no/off disable automatic mode; 1/true/yes/on/enable/enabled use the root policy; other nonempty values override the update source.
  Automatic checks run only in an interactive terminal, skip update/version/help, and inherit stderr so --auto can detect its TTY.
  Automatic checks are skipped when stdin or stdout is redirected.
"""

func interactiveTerminal() -> Bool {
    isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0
}

// 0/false/no/off disable automatic mode. ON literals enable the root policy; any other nonempty value is a source override.
func autoUpdateEnabled(_ value: String?) -> Bool {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return false }
    return !["0", "false", "no", "off"].contains(trimmed.lowercased())
}

func updatePython() throws -> String {
    if let configured = env["IEDT_PYTHON"], !configured.isEmpty {
        let path = full(configured)
        try check(isFile(path), "IEDT_PYTHON not found: " + configured)
        return path
    }
    return "python3"
}

func startUpdateProcess(_ extra: [String]) throws -> Process {
    let root = folder(exePath), helper = join(root, updateScriptName)
    try check(isFile(helper), "Update helper not found: " + helper)
    let python = try updatePython()
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = [python, updateScriptName, updateProject, iedtVersion] + extra
    p.currentDirectoryURL = URL(fileURLWithPath: root, isDirectory: true)
    do { try p.run() } catch { throw Err("Could not start Python: " + text(error)) }
    return p
}

func updateCommand(_ args: [String], apply: Bool) throws -> Int32 {
    try check(!apply, "update does not use --apply")
    if args.contains("--help") {
        try check(args.count == 2, "Use: iedt update --help")
        line(updateHelp)
        return 0
    }
    var mode: String?, json = false, yes = false
    for arg in args.dropFirst() {
        switch arg {
        case "--check", "--rollback", "--auto":
            try check(mode == nil, "Choose only one of --check, --rollback or --auto")
            mode = arg
        case "--json":
            try check(!json, "Duplicate --json"); json = true
        case "--yes":
            try check(!yes, "Duplicate --yes"); yes = true
        default:
            throw Err("Unknown update option: " + arg)
        }
    }
    var extra: [String] = []
    if let mode { extra.append(mode) }
    if json { extra.append("--json") }
    if yes { extra.append("--yes") }
    let p = try startUpdateProcess(extra)
    p.waitUntilExit()
    return p.terminationStatus
}

// Automatic checks are a convenience for a person at a terminal. They are best-effort and never affect the command.
func maybeAutoUpdate(_ args: [String]) {
    guard interactiveTerminal(), autoUpdateEnabled(env[autoUpdateVariable]), let first = args.first else { return }
    if ["update", "--version", "version", "--help", "-h", "help"].contains(first) { return }
    let root = folder(exePath)
    guard isFile(join(root, updateScriptName)) else { return }
    let python: String
    if let configured = env["IEDT_PYTHON"], !configured.isEmpty {
        let path = full(configured)
        guard isFile(path) else { return }
        python = path
    } else {
        python = "python3"
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = [python, updateScriptName, updateProject, iedtVersion, "--auto"]
    p.currentDirectoryURL = URL(fileURLWithPath: root, isDirectory: true)
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    // Wait so inherited stderr stays connected to the terminal and the reminder is not lost.
    do { try p.run(); p.waitUntilExit() } catch {}
}