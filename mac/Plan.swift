import Foundation

// Plan, approve, apply and rollback for export, preset and batch.
//   iedt batch SRC OUT --format jpg --set ... --plan PLAN.json   preview, record inputs, write the plan
//   iedt approve PLAN.json                                       a person confirms in a terminal
//   iedt apply PLAN.json [--apply]                               preview; with --apply runs the recorded command once
let valueOptions = ["--set", "--preset", "--format", "--input", "--flow"]
private let plannable = ["export", "preset", "batch"]
private let directApply = "IEDT_DIRECT_APPLY"

func positionals(_ argv: [String]) -> [String] {
    var list: [String] = [], i = 0
    while i < argv.count {
        if valueOptions.contains(argv[i]) { i += 2; continue }
        if !argv[i].hasPrefix("--") { list.append(argv[i]) }
        i += 1
    }
    return list
}
func optionValue(_ argv: [String], _ key: String) -> String? {
    argv.firstIndex(of: key).flatMap { $0 + 1 < argv.count ? argv[$0 + 1] : nil }
}

struct Plan {
    let json: J
    init(_ path: String) throws {
        try check(isFile(path), "Plan not found: " + path)
        try check(fileSize(path) < 64 << 20, "Plan is oversized")
        guard let j = try? J.parse(String(contentsOfFile: path, encoding: .utf8)), j["kind"]?.string == "iedt-plan", j["version"]?.int == 1,
              j["cwd"]?.string != nil, let e = j["expires"]?.string, parseIso(e) != nil, !j["argv"]!.strings.isEmpty else { throw Err("Not an IEDT plan: " + path) }
        json = j
    }
    var argv: [String] { json["argv"]?.strings ?? [] }
    var cwd: String { json["cwd"]!.string! }
    var expires: Date { parseIso(json["expires"]!.string!)! }
    var positionals: [String] { iedt.positionals(argv) }
    var isBatch: Bool { positionals.first == "batch" && positionals.count >= 3 }
    var inputs: [String] { json["inputs"]?.array?.compactMap { $0["path"]?.string } ?? [] }
    var outputs: [String] { json["preview"]?["outputs"]?.strings.map { full($0, in: cwd) } ?? [] }
    // Files a plan may create: its planned outputs, plus the batch journal.
    var journal: String? { isBatch ? journalPath(full(positionals[2], in: cwd)) : nil }
    var targets: [String] { outputs + (journal.map { [$0] } ?? []) }
    // Space a batch plan still needs now; nil for single exports and presets.
    func disk() throws -> DiskState? {
        guard isBatch, let format = optionValue(argv, "--format")?.lowercased() else { return nil }
        let out = full(positionals[2], in: cwd)
        return try diskFor(inputs.filter { isFile($0) && !isFile(join(out, stem($0) + "." + format)) }, out, format)
    }

    // The files whose content the plan binds, plus Edit and this program.
    static func state(_ argv: [String], cwd: String) throws -> [(String, J)] {
        let p = iedt.positionals(argv)
        try check(p.count >= 2, "Plan needs an input")
        let files = try p[0] == "batch" ? batchInputs(full(p[1], in: cwd), jpeg: optionValue(argv, "--input") == "jpeg") : [full(p[1], in: cwd)]
        let hashed = { (f: String) throws -> J in ["path": J(f), "sha256": J(try hashFile(f))] }
        return [("inputs", .array(try files.map(hashed))),
                ("preset", try optionValue(argv, "--preset").map { try hashed(full($0, in: cwd)) } ?? .null),
                ("edit", ["path": J(editApp), "version": J(editVersion), "sha256": J(try? hashFile(editBinary))]),
                ("iedt", J(try hashFile(exePath)))]
    }
    func checkDrift() throws {
        for (key, now) in try Plan.state(argv, cwd: cwd) {
            try check((json[key] ?? .null).canonical == now.canonical, "Plan no longer matches \(key) on disk. Nothing was run; create and approve a new plan.")
        }
    }
    var summary: String {
        var s = ["IEDT 计划  " + positionals[0] + (argv.contains("--silent") ? "（静默）" : ""),
                 "命令      iedt " + argv.map(quoteArg).joined(separator: " "), "工作目录  " + cwd]
        if let p = json["preset"]?["path"]?.string { s.append("模板      " + p) }
        let sets = argv.indices.dropLast().filter { argv[$0] == "--set" }.map { argv[$0 + 1] }
        s.append("参数      " + (sets.isEmpty ? "(无 --set)" : sets.joined(separator: "  ")))
        s.append("Sony Edit " + (json["edit"]?["version"]?.string ?? "?"))
        s.append("输入 \(inputs.count) 个，计划输出 \(outputs.count) 个" + (json["preview"]?["state"]?.string.map { "，批次状态 " + $0 } ?? ""))
        if let d = try? disk() { s.append("磁盘      预计需要 \(gigabytes(d.need))，可用 \(gigabytes(d.free))" + (d.ok ? "" : "（不足，无法执行）") + "  " + d.folder) }
        let damaged = damagedRaws(inputs)
        if !damaged.isEmpty { s.append("RAW 损坏  \(damaged.count) 张会失败: " + damaged.prefix(5).joined(separator: "; ") + (damaged.count > 5 ? "; …" : "")) }
        for (i, x) in inputs.prefix(30).enumerated() { s.append("  " + name(x) + (i < outputs.count ? "  ->  " + outputs[i] : "")) }
        if inputs.count > 30 { s.append("  …另 \(inputs.count - 30) 个，完整列表见计划文件") }
        return s.joined(separator: "\n")
    }
}
func damagedRaws(_ inputs: [String]) -> [String] { inputs.filter { ext($0) == "arw" && isFile($0) }.compactMap(rawProblem) }

private var appliedPlan: String?, newTargets: [String] = [], planJournal: String?

// Handles approve, apply, rollback, trust and --plan, and the direct --apply gate.
// Returns an exit code when finished, or nil to continue with (possibly rewritten) args.
func plans(_ args: inout [String]) throws -> Int32? {
    let command = args.first ?? ""
    let applies = args.count == 3 && args[2] == "--apply"
    switch command {
    case "trust": return try Trust.command(args)
    case "approve":
        try check(args.count == 2 || (args.count == 4 && args[2] == "--code"), "Use: iedt approve PLAN.json [--code DIGEST6]")
        let path = full(args[1]), plan = try Plan(path)
        return try Approval.approve(path, plan.summary, plan.expires, code: args.count == 4 ? args[3] : nil)
    case "rollback":
        try check(args.count == 2 || applies, "Use: iedt rollback PLAN.json [--apply]")
        return try rollback(full(args[1]), applies)
    case "apply":
        try check(args.count == 2 || applies, "Use: iedt apply PLAN.json [--apply]")
        let path = full(args[1]), plan = try Plan(path), disk = try plan.disk()
        if !applies {
            let status = try Approval.status(path)
            let ready = (status == "approved" || (status == "pending" && Trust.refusal(path, plan) == nil)) && disk?.ok != false
            printJson(["preview": true, "action": "apply", "plan": J(path), "status": J(status), "ready": J(ready), "disk": disk?.json ?? .null,
                       "inputs": J(plan.inputs.count), "outputs": J(plan.targets), "next": J(ready ? "iedt apply \(quoteArg(path)) --apply" : nil)])
            return ready ? 0 : 2
        }
        try check(fm.changeCurrentDirectoryPath(plan.cwd), "Plan folder not found: " + plan.cwd)
        try plan.checkDrift()
        // Checked before the claim, so a full disk or a missing permission does not use up the approval.
        try check(disk?.ok != false, (disk?.problem ?? "") + ". Nothing was run; the plan is still valid.")
        try requireAccess()
        try Trust.approve(path, plan)
        try Approval.claim(path, plan.expires)
        appliedPlan = path
        newTargets = plan.targets.filter { !isFile($0) }
        planJournal = plan.journal
        args = plan.argv + ["--apply"]
        return nil
    default: break
    }
    if let at = args.firstIndex(of: "--plan") {
        try check(at + 1 < args.count && args.filter { $0 == "--plan" }.count == 1, "Use --plan FILE.json once")
        let path = full(args[at + 1])
        var argv = args
        argv.removeSubrange(at...(at + 1))
        try check(plannable.contains(positionals(argv).first ?? ""), "--plan works with export, preset and batch")
        try check(!argv.contains("--apply"), "--plan records a preview; run apply after approval instead of --apply")
        try check(!argv.contains("--flow"), "--flow cannot be planned; plan the export, then run the flow")
        // Preview in this process; plan mode never starts Edit.
        captured = []
        let code = run(argv.filter { $0 != "--silent" })
        let out = captured!.joined(separator: "\n")
        captured = nil
        if code != 0 { line(out); return code }
        let preview = try J.parse(out)
        try check(preview["preview"]?.bool == true, "Preview did not return a plan")
        let cwd = fm.currentDirectoryPath
        let doc: [(String, J)] = [("kind", "iedt-plan"), ("version", 1), ("platform", "macOS"), ("created", J(iso())),
                                  ("expires", J(iso(Date().addingTimeInterval(Approval.lifetime)))), ("cwd", J(cwd)), ("argv", J(argv)), ("preview", preview)]
        let digest = try Approval.writePlan(path, J.object(doc + Plan.state(argv, cwd: cwd)).text)
        let plan = try Plan(path), trusted = Trust.refusal(path, plan) == nil, q = quoteArg(path)
        printJson(["plan": J(path), "sha256": J(digest), "code": J(String(digest.prefix(Approval.codeLength))), "status": trusted ? "trusted" : "pending",
                   "inputs": J(plan.inputs.count), "outputs": preview["outputs"] ?? .null, "disk": preview["disk"] ?? .null, "damaged": J(damagedRaws(plan.inputs)),
                   "next": J(trusted ? "Inside the trusted folder; no approval needed: iedt apply \(q) --apply"
                       : "Approve (iedt approve \(q) in a terminal, or --code after approval in chat), then: iedt apply \(q) --apply")])
        return 0
    }
    if args.contains("--apply") && plannable.contains(positionals(args).first ?? "") && !Approval.directAllowed(directApply) {
        throw Err("--apply from a non-interactive caller needs an approved plan: add --plan FILE.json instead of --apply, have a person run iedt approve FILE.json, then iedt apply FILE.json. (\(directApply)=1 bypasses this for trusted scripts.)")
    }
    return nil
}

func finishPlan(_ code: Int32) -> Int32 {
    guard let path = appliedPlan else { return code }
    do {
        // Hashes the batch has just recorded, used only for files that have not changed since.
        var known: [String: String] = [:]
        if let j = planJournal, isFile(j), let journal = try? Journal.read(j) {
            for x in journal.items where x.status == "done" && x.unchanged { known[x.output] = x.sha256 }
        }
        let created = try newTargets.filter(isFile).map { f -> J in ["path": J(f), "sha256": J(try known[f] ?? hashFile(f))] }
        try writeAtomic(path + Approval.applied, J.object([
            ("status", code == 0 ? "applied" : "failed"), ("exit_code", J(Int(code))), ("digest", J(hashFile(path))),
            ("finished", J(iso())), ("created", .array(created))]).text)
    } catch { note("iedt-plan receipt not written: " + text(error)) }
    return code
}

// Undo for an applied plan: IEDT never edits its inputs, so undo means moving the files the run created to the
// Trash. Files changed since are left alone.
private func rollback(_ path: String, _ apply: Bool) throws -> Int32 {
    _ = try Plan(path)
    try check(isFile(path + Approval.applied), "Plan has not been applied.")
    guard let created = try J.parse(String(contentsOfFile: path + Approval.applied, encoding: .utf8))["created"]?.array else {
        throw Err("Receipt has no list of created files (still running, or the run was interrupted).")
    }
    var remove: [String] = [], changed: [String] = [], missing: [String] = []
    for x in created {
        guard let f = x["path"]?.string else { continue }
        if !isFile(f) { missing.append(f) } else if try hashFile(f) == x["sha256"]?.string { remove.append(f) } else { changed.append(f) }
    }
    if !apply {
        printJson(["preview": true, "plan": J(path), "remove": J(remove), "changed": J(changed), "missing": J(missing), "next": J("iedt rollback \(quoteArg(path)) --apply")])
        return 0
    }
    try Approval.claimRollback(path)
    var done: [String] = [], failed: [String] = []
    for f in remove {
        do { try fm.trashItem(at: URL(fileURLWithPath: f), resultingItemURL: nil); done.append(f) } catch { failed.append(f + ": " + text(error)) }
    }
    let result: [(String, J)] = [("status", failed.isEmpty ? "rolled-back" : "partial"), ("finished", J(iso())), ("recycled", J(done)),
                                 ("changed", J(changed)), ("missing", J(missing)), ("failed", J(failed))]
    try writeAtomic(path + Approval.rolledBack, J.object(result).text)
    printJson(.object(result + [("plan", J(path))]))
    return failed.isEmpty ? 0 : 1
}
