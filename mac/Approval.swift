import Foundation

// Plan approval gate. Same rules, file names and record format as ../Approval.cs; keep the two in step.
//
// A plan file is written once by the CLI and never edited. Its digest is the SHA-256 of its bytes.
// `approve` records <plan>.approved after a person types the digest prefix in a terminal or, with --code,
// after the person approved that plan in a conversation. `apply` re-hashes the plan, requires a matching
// approval and claims <plan>.applied, so a plan runs at most once.
//
// This is a guardrail against unapproved batch edits, not a security boundary: any program running as the
// same user can write these files.
enum Approval {
    static let approved = ".approved", applied = ".applied", rolledBack = ".rolledback"
    static let codeLength = 6
    static let lifetime: TimeInterval = 24 * 3600

    // A person at a terminal: stdin is not a pipe or file. Agents run CLIs with redirected stdin.
    static var interactive: Bool { isatty(0) == 1 }
    static func directAllowed(_ variable: String) -> Bool { interactive || env[variable] == "1" }

    // Plans are immutable: refuse to replace an existing file.
    static func writePlan(_ path: String, _ json: String) throws -> String {
        try check(ext(path) == "json", "Plan file must end with .json")
        try check(!fm.fileExists(atPath: path), "Plan file already exists: " + path)
        try check(isDir(folder(path)), "Plan directory not found: " + folder(path))
        for s in [approved, applied, rolledBack] { try check(!isFile(path + s), "Stale sidecar exists: " + path + s) }
        try createNew(path, json)
        return try hashFile(path)
    }
    private static func approvedDigest(_ plan: String) -> String? {
        guard let t = try? String(contentsOfFile: plan + approved, encoding: .utf8), let d = (try? J.parse(t))?["digest"]?.string,
              d.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { return nil }
        return d
    }
    static func status(_ plan: String) throws -> String {
        if isFile(plan + rolledBack) { return "rolled-back" }
        if isFile(plan + applied) { return "applied" }
        guard let d = approvedDigest(plan) else { return "pending" }
        return try d == hashFile(plan) ? "approved" : "approval-mismatch"
    }
    private static func checkFresh(_ plan: String, _ expires: Date) throws {
        try check(!isFile(plan + applied), "Plan was already applied. Create a new plan.")
        try check(Date() <= expires, "Plan expired at \(iso(expires)). Create a new plan.")
    }
    private static func record(_ plan: String, _ digest: String, via: String?) throws {
        var items: [(String, J)] = [("digest", J(digest)), ("approved_at", J(iso())), ("user", J(NSUserName())), ("machine", J(ProcessInfo.processInfo.hostName))]
        if let via { items.append(("via", J(via))) }
        try writeAtomic(plan + approved, J.object(items).text)
    }
    static func approve(_ plan: String, _ summary: String, _ expires: Date, code chat: String?) throws -> Int32 {
        try check(isFile(plan), "Plan not found: " + plan)
        if let chat {
            try checkFresh(plan, expires)
            let digest = try hashFile(plan)
            try check(chat.trimmingCharacters(in: .whitespaces).lowercased() == digest.prefix(codeLength), "Code does not match this plan's digest prefix. Nothing approved.")
            if approvedDigest(plan) != digest { try record(plan, digest, via: "chat") }
            printJson(["plan": J(plan), "sha256": J(digest), "status": "approved", "via": "chat"])
            return 0
        }
        try check(isatty(0) == 1 && isatty(1) == 1, "approve must be run by a person in an interactive terminal (stdin and stdout not redirected).")
        try checkFresh(plan, expires)
        let digest = try hashFile(plan)
        if approvedDigest(plan) == digest { line("Already approved: " + plan); return 0 }
        let code = String(digest.prefix(codeLength)), local = DateFormatter()
        local.dateFormat = "yyyy-MM-dd HH:mm"
        line(summary + "\n\n计划文件  \(plan)\nSHA-256   \(digest)\n有效期至  \(local.string(from: expires))")
        print("确认执行请输入摘要前 \(codeLength) 位 (\(code))，其他输入取消: ", terminator: "")
        fflush(stdout)
        guard let typed = readLine(), typed.trimmingCharacters(in: .whitespaces).lowercased() == code else { line("未批准。"); return 1 }
        // Hash again: the file must not have changed while the summary was on screen.
        try check(hashFile(plan) == digest, "Plan changed during approval. Nothing approved.")
        try record(plan, digest, via: nil)
        line("已批准。执行: iedt apply " + quoteArg(name(plan)) + " --apply")
        return 0
    }
    // Verifies the approval and claims the plan for one run.
    static func claim(_ plan: String, _ expires: Date) throws {
        try checkFresh(plan, expires)
        let digest = try hashFile(plan)
        guard let a = approvedDigest(plan) else { throw Err("Plan is not approved. A person must run approve on it in a terminal first.") }
        try check(a == digest, "Plan changed after approval. Create and approve a new plan.")
        do { try createNew(plan + applied, J.object([("status", "running"), ("digest", J(digest)), ("started", J(iso()))]).text) }
        catch { throw Err("Plan is already running or applied.") }
    }
    static func claimRollback(_ plan: String) throws {
        do { try createNew(plan + rolledBack, #"{"status":"running"}"#) } catch { throw Err("Plan is already rolled back or rolling back.") }
    }
}

// Standing approval for test material: a person registers the .test folder beside iedt in a terminal. A plan whose
// plan file, inputs, outputs and preset all lie inside it is then approved by `apply` itself.
enum Trust {
    static var file: String { join(folder(exePath), "iedt-trust.json") }
    static var trustable: String { join(folder(exePath), ".test") }

    static var dir: String? {
        guard let t = try? String(contentsOfFile: file, encoding: .utf8), let j = try? J.parse(t),
              j["kind"]?.string == "iedt-trust", let d = j["dir"]?.string, realPath(d) == realPath(trustable) else { return nil }
        return trustable
    }
    static func isLink(_ p: String) -> Bool { (try? fm.attributesOfItem(atPath: p)[.type] as? FileAttributeType) == .typeSymbolicLink }
    // True when path is the trusted folder or below it, and nothing below the folder on the way is a link.
    static func inside(_ root: String, _ path: String) -> Bool {
        guard !isLink(root) else { return false }
        // The way to the root may be spelled through a link; below it, links are refused.
        var tail: [String] = [], p = full(path)
        while p != "/" {
            if isDir(p) && realPath(p) == realPath(root) { return true }
            if isLink(p) { return false }
            tail.append(name(p)); p = folder(p)
        }
        return false
    }
    static func refusal(_ planPath: String, _ plan: Plan) -> String? {
        guard let root = dir else { return "no trusted folder registered" }
        var paths = [planPath] + plan.positionals.dropFirst().map { full($0, in: plan.cwd) } + plan.inputs + plan.outputs
        if let p = plan.json["preset"]?["path"]?.string { paths.append(p) }
        return paths.first { !inside(root, $0) }.map { "outside \(root): \($0)" }
    }
    static func approve(_ planPath: String, _ plan: Plan) throws {
        guard !isFile(planPath + Approval.approved), refusal(planPath, plan) == nil else { return }
        try createNew(planPath + Approval.approved, J.object([
            ("digest", J(hashFile(planPath))), ("approved_at", J(iso())), ("user", J(NSUserName())),
            ("machine", J(ProcessInfo.processInfo.hostName)), ("via", "trust"), ("trusted", J(dir))]).text)
        note("iedt-trust: approved by trusted folder " + trustable)
    }
    static func command(_ args: [String]) throws -> Int32 {
        let sub = args.count > 1 ? args[1] : "add"
        try check(args.count <= 2 && ["add", "status", "remove"].contains(sub), "Use: iedt trust [status|remove]")
        if sub == "status" { printJson(["trusted": J(dir), "file": J(file), "trustable": J(trustable)]); return 0 }
        if sub == "remove" {
            let had = isFile(file)
            if had { try fm.removeItem(atPath: file) }
            printJson(["trusted": nil, "removed": J(had)]); return 0
        }
        try check(isatty(0) == 1 && isatty(1) == 1, "trust must be run by a person in an interactive terminal (stdin and stdout not redirected).")
        try check(isDir(trustable), "Folder not found: " + trustable)
        try check(!isLink(trustable), "Refusing to trust a link: " + trustable)
        if dir != nil { line("Already trusted: " + trustable); return 0 }
        let code = hex((0..<3).map { _ in UInt8.random(in: 0...255) })
        line("长期授权目录  \(trustable)\n授权后，计划文件、输入、输出和模板全部位于该目录内的计划，apply 时自动批准，不再需要 approve。\n其他目录的计划仍需逐次批准。撤销: iedt trust remove")
        print("确认授权请输入 \(code)，其他输入取消: ", terminator: "")
        fflush(stdout)
        guard let typed = readLine(), typed.trimmingCharacters(in: .whitespaces).lowercased() == code else { line("未授权。"); return 1 }
        try writeAtomic(file, J.object([("kind", "iedt-trust"), ("dir", J(trustable)), ("created", J(iso())), ("user", J(NSUserName())),
                                        ("machine", J(ProcessInfo.processInfo.hostName))]).text)
        line("已授权 " + trustable)
        return 0
    }
}
