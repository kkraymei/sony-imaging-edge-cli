import ApplicationServices
import Foundation

// Sony Imaging Edge CLI for macOS. Commands, options and JSON follow the Windows version (../Iedt.cs).
let editApp = full(env["IEDT_EDIT"] ?? "/Applications/Imaging Edge/Edit.app")
let editInfo = NSDictionary(contentsOfFile: editApp + "/Contents/Info.plist")
let editVersion = editInfo?["CFBundleShortVersionString"] as? String
let editBinary = editApp + "/Contents/MacOS/" + (editInfo?["CFBundleExecutable"] as? String ?? "Edit")
let adobe = env["IEDT_ADOBE"].map { full($0) }

let usage = """
iedt \(iedtVersion) status | preset ARW OUT.xml [--preset FILE] [--set key=value]... [--apply] | read ARW|JPEG [--preset FILE] [--set key=value]... | inspect IMAGE | \
open ARW|JPEG [--apply] | export ARW|JPEG OUT.jpg|OUT.tif [--preset FILE] [--set key=value]... [--flow PLAN] [--apply] | \
batch SRC OUT [--input jpeg] --format jpg|tif|xml [--preset FILE] [--set key=value]... [--reuse] [--strict-look] [--resume] [--apply] | \
flow PLAN IMAGE [--apply] | approve PLAN.json [--code DIGEST6] | apply PLAN.json [--apply] | rollback PLAN.json [--apply] | trust [status|remove] | ui | \
update [--check|--rollback|--auto] [--json] [--yes] | --version  \
(read, export, preset and batch accept --silent; export, preset and batch accept --plan PLAN.json, and --apply from a non-interactive caller needs an approved plan)
update runs creative_update.py iedt \(iedtVersion) in the install folder (default: upgrade); use iedt update --help for its options.
Set CREATIVE_UPDATE_IEDT=1 to check for updates on interactive runs; stdin/stdout redirection disables the automatic check.
"""

// Runs an Adobe CLI flow when IEDT_ADOBE points to one.
func flow(_ plan: String, _ file: String, apply: Bool) throws -> Int32 {
    guard let adobe, isFile(adobe), isFile(plan), isFile(file) else { throw Err("Missing Adobe CLI (IEDT_ADOBE), plan or input") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: adobe)
    p.arguments = ["flow", plan, "--set", "input=" + file] + (apply ? ["--apply"] : [])
    try p.run(); p.waitUntilExit()
    return p.terminationStatus
}

func run(_ input: [String]) -> Int32 {
    do { return try command(input) } catch { printJson(["error": J(text(error))]); return 2 }
}
private func command(_ input: [String]) throws -> Int32 {
    let args = try parseSettings(input), apply = args.contains("--apply")
    try check(args.filter { $0 == "--apply" }.count <= 1, "Duplicate --apply")
    let a = args.filter { $0 != "--apply" }
    guard let verb = a.first, verb != "--help" else { line(usage); return 0 }
    try check(!displays.contains { expected[$0] != nil } || (verb == "read" && a.count == 2 && isJpeg(a[1])), "Display controls require JPEG read")
    if verb == "status" && a.count == 1 {
        printJson(["cliVersion": J(iedtVersion), "edit": J(editApp), "version": J(editVersion), "adobe": J(adobe), "flow": J(adobe.map(isFile) ?? false),
                   "busy": J(!editPids().isEmpty), "accessibility": J(AXIsProcessTrusted())])
        return 0
    }
    if verb == "ui" && a.count == 1 { return try dumpEdit() }
    if verb == "inspect" && a.count == 2 { printJson(try inspect(full(a[1]))); return 0 }
    if verb == "update" { return try updateCommand(a, apply: apply) }
    if verb == "batch" { return try batch(a, apply: apply) }
    if verb == "flow" && a.count == 3 { return try flow(full(a[1]), full(a[2]), apply: apply) }
    try check((verb == "preset" && a.count == 3) || (["open", "read"].contains(verb) && a.count == 2)
              || (verb == "export" && (a.count == 3 || (a.count == 5 && a[3] == "--flow"))), usage)
    let source = full(a[1]), jpeg = isJpeg(source)
    try check(isFile(editBinary) && isFile(source) && (jpeg || ext(source) == "arw"), "Missing Edit or ARW/JPEG")
    if jpeg { try check(verb != "preset", "JPEG XML preset unavailable"); try validateJpeg(source) } else { try validateGeometry(xml: verb == "preset") }
    if verb == "open" {
        if apply { try openForUser(source) }
        printJson(["preview": J(!apply), "input": J(source)]); return 0
    }
    if verb == "read" {
        let r = try export(EditTask(input: source, output: nil, xml: false, lookOptional: false))
        var out: [(String, J)] = [("input", J(source)), ("settings", r.settings)]
        if !jpeg && geometry.contains(where: { expected[$0] != nil }) {
            out.append(("geometry", ["requested": true, "rotation": J(option("rotate")), "tiltTenths": J(option("tilt")), "width": J(option("crop-width")), "height": J(option("crop-height"))]))
        }
        printJson(.object(out)); return 0
    }
    let output = full(a[2]), plan = a.count == 5 ? full(a[4]) : nil, xml = verb == "preset"
    try check(!jpeg || isJpeg(output), "Choose JPEG output for JPEG input")
    try check((xml ? ["xml"] : ["jpg", "jpeg", "tif", "tiff"]).contains(ext(output)) && !fm.fileExists(atPath: output), "Choose a new JPEG/TIFF for export or XML for preset")
    if let plan { try check(isFile(plan) && adobe.map(isFile) == true, "Missing flow plan or Adobe CLI (IEDT_ADOBE)") }
    if !apply {
        printJson(["preview": true, "input": J(source), "output": J(output), "outputs": J([output]), "plan": J(plan), "from": J(presetFrom),
                   "expected": J(expected), "curves": curveJson(curves), "nr": J(nr)])
        return 0
    }
    try check(isDir(folder(output)), "Output folder not found: " + folder(output))
    let r = try export(EditTask(input: source, output: output, xml: xml, lookOptional: false))
    if xml { printJson(["output": J(output), "outputs": J([output]), "settings": r.settings]); return 0 }
    if let plan { note("Exported " + output); return try flow(plan, output, apply: true) }
    printJson(["output": J(output), "outputs": J([output]), "image": try inspect(output), "settings": r.settings])
    return 0
}

func start() -> Int32 {
    var args = Array(CommandLine.arguments.dropFirst())
    if args.first == guardVerb { return guardEdit(args) }
    if args.count == 1 && (args[0] == "--version" || args[0] == "version") { line(iedtVersion); return 0 }
    maybeAutoUpdate(args)
    do {
        if let code = try plans(&args) { return code }
        try readSilent(&args)
        return finishPlan(run(args))
    } catch { printJson(["error": J(text(error))]); return finishPlan(2) }
}
if Bundle.main.bundlePath == Handover.receiver { runReceiver() }
exit(start())
