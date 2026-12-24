import Foundation

// Batches with a journal: one failed photo does not stop the rest, and an interrupted batch can be resumed.
struct Item {
    var index = 0, input = "", output = "", status = "pending", error: String?, sha256: String?
    var bytes = 0, written = 0, orientation = 1, width = 0, height = 0, depth = 0, lookSkipped = false

    var json: J {
        ["Index": J(index), "Input": J(input), "Output": J(output), "Status": J(status), "Error": J(error), "Sha256": J(sha256), "Bytes": J(bytes),
         "Written": J(written), "Orientation": J(orientation), "Width": J(width), "Height": J(height), "Depth": J(depth), "LookSkipped": J(lookSkipped)]
    }
    init(index: Int, input: String, output: String) { self.index = index; self.input = input; self.output = output }
    init(_ j: J) throws {
        guard let i = j["Index"]?.int, let a = j["Input"]?.string, let b = j["Output"]?.string, let s = j["Status"]?.string else { throw Err("Batch journal is invalid; preserve it for inspection") }
        index = i; input = a; output = b; status = s; error = j["Error"]?.string; sha256 = j["Sha256"]?.string
        bytes = j["Bytes"]?.int ?? 0; written = j["Written"]?.int ?? 0; orientation = j["Orientation"]?.int ?? 1
        width = j["Width"]?.int ?? 0; height = j["Height"]?.int ?? 0; depth = j["Depth"]?.int ?? 0; lookSkipped = j["LookSkipped"]?.bool ?? false
    }
    var view: J {
        var v: [(String, J)] = [("index", J(index)), ("input", J(input)), ("output", J(output)), ("status", J(status))]
        guard status == "done" else { return .object(v + [("error", J(error))]) }
        v += [("sha256", J(sha256)), ("bytes", J(bytes))]
        if depth > 0 {
            let f = ImageFacts(width: width, height: height, orientation: orientation)
            v.append(("image", ["width": J(width), "height": J(height), "orientation": J(orientation), "displayWidth": J(f.displayWidth), "displayHeight": J(f.displayHeight), "depth": J(depth), "bytes": J(bytes)]))
        }
        if lookSkipped { v.append(("lookSkipped", true)) }
        return .object(v)
    }
    var unchanged: Bool { written != 0 && stamp(output) == Stamp(bytes: bytes, written: written) }

    // Reads and records a new output. The time is taken first: a later write makes `unchanged` false, never true.
    // seen: facts from the check right after rendering, used only while size and time still match (a move keeps both).
    mutating func commit(_ format: String, seen: ImageFacts?) throws {
        guard let s = stamp(output) else { throw Err("Missing batch output: " + output) }
        if format != "xml" {
            let i = try seen.flatMap { Stamp(bytes: $0.bytes, written: $0.written) == s ? $0 : nil } ?? readImage(output, bits: format == "tif" ? 16 : 8)
            orientation = i.orientation; width = i.width; height = i.height; depth = i.depth
        }
        bytes = s.bytes; written = s.written; sha256 = try hashFile(output)
        verified.insert(output)
    }
    mutating func verify(_ format: String) throws {
        do {
            guard let s = stamp(output) else { throw Err("Committed batch output is missing: " + output) }
            try check(hashFile(output) == sha256, "Committed batch output changed: " + output)
            if format != "xml" {
                let i = try readImage(output, bits: format == "tif" ? 16 : 8)
                orientation = i.orientation
                try check(i.width == width && i.height == height && i.depth == depth, "Committed batch output metadata changed: " + output)
            }
            written = s.written
            verified.insert(output)
        } catch let e { status = "failed"; error = text(e); throw e }
    }
}
private var verified = Set<String>()  // outputs this process has fully checked

final class Journal {
    var fingerprint = "", format = "", source = "", output = "", completed = false, items: [Item] = []

    static func read(_ path: String) throws -> Journal {
        try check(fileSize(path) < 16 << 20, "Batch journal is oversized")
        let j = try J.parse(String(contentsOfFile: path, encoding: .utf8)), r = Journal()
        guard j["Version"]?.int == 1, let f = j["Fingerprint"]?.string, let list = j["Items"]?.array, !list.isEmpty else { throw Err("Batch journal is invalid; preserve it for inspection") }
        r.fingerprint = f; r.format = j["Format"]?.string ?? ""; r.source = j["Source"]?.string ?? ""; r.output = j["Output"]?.string ?? ""
        r.completed = j["Completed"]?.bool ?? false; r.items = try list.map(Item.init)
        return r
    }
    func write() throws {
        try writeAtomic(journalPath(output), J.object([
            ("Version", 1), ("Fingerprint", J(fingerprint)), ("Format", J(format)), ("Source", J(source)), ("Output", J(output)),
            ("Completed", J(completed)), ("Updated", J(iso())), ("Items", .array(items.map(\.json)))]).text)
    }
}
func journalPath(_ output: String) -> String { join(output, ".iedt-batch.json") }

func batchInputs(_ source: String, jpeg: Bool) throws -> [String] {
    try check(isDir(source), "Batch source directory not found: " + source)
    // "._name" files are Finder's side files on exFAT and network disks, not photos.
    return try fm.contentsOfDirectory(atPath: source).filter { !$0.hasPrefix("._") }.map { join(source, $0) }
        .filter { isFile($0) && (jpeg ? isJpeg($0) : ext($0) == "arw") }
        .sorted { (name($0).uppercased(), name($0)) < (name($1).uppercased(), name($1)) }
}

private func failure(_ journal: Journal?, _ message: String) -> Int32 {
    let items = journal?.items ?? []
    printJson(["command": "batch", "preview": false, "partial": true, "error": J(message), "outputs": J(items.filter { $0.status == "done" }.map(\.output)),
               "failed": J(items.filter { $0.status == "failed" }.map { name($0.input) }), "items": .array(items.map(\.view))])
    return 2
}

// Changes to how pictures are rendered need a new first line, so old results are not mixed with new ones.
private func batchFingerprint(_ format: String, _ inputs: [String], mirrored: Bool, lookOptional: Bool) throws -> String {
    var s = ["iedt-batch-mac-v2", format]
    if mirrored { s.append("jpeg-normalize-mirrored-v1") }
    if look != nil && lookOptional { s.append("look-skip-unsupported-v1") }
    s += [editVersion ?? "", try hashFile(editBinary), template.map { hashText($0.xmlString(options: .nodeCompactEmptyElement)) } ?? "none"]
    s += expected.sorted { $0.key < $1.key }.map { "set:\($0.key)=\($0.value)" }
    s += curves.sorted { $0.key < $1.key }.map { "curve:\($0.key)=" + $0.value.map { fixed15($0[0]) + ":" + fixed15($0[1]) + "," }.joined() }
    s += nr.sorted { $0.key < $1.key }.map { "nr:\($0.key)=\($0.value)" }
    s += try inputs.map { "input:\(name($0)):\(try hashFile($0))" }
    return hashText(s.joined(separator: "\n"))
}

// Failures every remaining item would hit too. Anything else fails one item and the batch goes on, until this
// many items in a row have failed: then the cause is probably not the photos.
private let batchWide = ["Please close Sony Edit first", "Unsupported Edit", "Accessibility permission", "Busy"]
private let maxConsecutiveFailures = 3

func batch(_ args: [String], apply: Bool) throws -> Int32 {
    var format: String?, places: [String] = [], flags = Set<String>(), jpeg = false, i = 1
    while i < args.count {
        switch args[i] {
        case "--format":
            i += 1; try check(format == nil && i < args.count, "Use --format jpg|tif|xml once"); format = args[i].lowercased()
        case "--input":
            i += 1; try check(!jpeg && i < args.count && args[i] == "jpeg", "Use --input jpeg once"); jpeg = true
        case "--resume", "--reuse", "--strict-look": try check(flags.insert(args[i]).inserted, "Duplicate " + args[i])
        case _ where args[i].hasPrefix("--"): throw Err("Unknown batch option " + args[i])
        default: places.append(args[i])
        }
        i += 1
    }
    try check(places.count <= 2, "Too many batch arguments")
    guard places.count == 2, let format else {
        throw Err("Use: iedt batch SRC OUT --format jpg|tif|xml [--preset FILE] [--set key=value]... [--reuse] [--strict-look] [--resume] [--apply]")
    }
    let resume = flags.contains("--resume"), reuse = flags.contains("--reuse"), strictLook = flags.contains("--strict-look")
    try check(["jpg", "tif", "xml"].contains(format), "Batch format must be jpg, tif or xml")
    try check(!reuse || format != "xml", "--reuse requires --format jpg or tif")
    try check(!strictLook || look != nil, "--strict-look requires --set look=...")
    // A template carries its own ColorModeByNum, so skipping the look would load that value unverified.
    let lookOptional = !jpeg && !strictLook && template == nil
    try check(isFile(editBinary), "Missing Sony Edit")
    let source = full(places[0]), output = full(places[1])
    try check(!isFile(output), "Batch destination is a file: " + output)
    try check(!jpeg || realPath(source).lowercased() != realPath(output).lowercased(), "Choose a separate JPEG output directory")

    var job: Gate?, renderGate: Gate?, session: EditSession?
    defer { session?.close(); renderGate?.release(); job?.release() }
    if apply {
        do { job = try Gate.acquire("job-" + hashText(realPath(output).lowercased()), "another IEDT batch for this output") } catch { return failure(nil, text(error)) }
    }
    let inputs = try batchInputs(source, jpeg: jpeg)
    try check(!inputs.isEmpty, "No \(jpeg ? "JPEG" : "ARW") files in " + source)
    if jpeg {
        try check(format == "jpg", "JPEG input requires --format jpg")
        for x in inputs { try validateJpeg(x) }
    } else { try validateGeometry(xml: format == "xml") }
    let outputs = inputs.map { join(output, stem($0) + "." + format) }
    let collisions = Dictionary(grouping: outputs) { $0.lowercased() }.values.filter { $0.count > 1 }.map { name($0[0]) }.sorted()
    try check(collisions.isEmpty, "Batch output names collide: " + collisions.joined(separator: ", "))
    let fingerprint = try batchFingerprint(jpeg ? "jpeg-to-jpg-v1" : format, inputs, mirrored: jpeg && inputs.contains { try isMirrored($0) }, lookOptional: lookOptional)

    var journal: Journal?
    if isFile(journalPath(output)) {
        do { journal = try Journal.read(journalPath(output)) } catch { return failure(nil, "Cannot read batch journal: " + text(error)) }
        guard journal!.fingerprint == fingerprint else { return failure(journal, "Batch destination belongs to a different source, format, preset or setting. Use a fresh output directory.") }
        guard journal!.items.count == inputs.count else { return failure(journal, "Batch journal item count differs from its fingerprint") }
        // The fingerprint binds file names and contents, not folders: a renamed project folder keeps its journal.
        for i in inputs.indices {
            guard name(journal!.items[i].input) == name(inputs[i]), name(journal!.items[i].output) == name(outputs[i]) else { return failure(journal, "Batch journal file names do not match its fingerprint") }
            journal!.items[i].input = inputs[i]; journal!.items[i].output = outputs[i]
        }
        journal!.source = source; journal!.output = output
    } else {
        if resume { return failure(nil, "No batch journal to resume in " + output) }
        let occupied = outputs.filter { fm.fileExists(atPath: $0) }
        if !occupied.isEmpty { return failure(nil, "Batch output already exists without a matching journal: " + occupied.joined(separator: ", ")) }
    }
    let planned = zip(inputs, outputs).enumerated().map { Item(index: $0.offset, input: $0.element.0, output: $0.element.1) }
    let pending = journal.map { $0.completed ? [] : $0.items.filter { $0.status != "done" }.map(\.input) } ?? inputs
    let disk = try diskFor(pending, output, format)
    if !apply {
        let state = journal == nil ? "planned" : journal!.completed ? "completed" : "in-progress"
        printJson(["command": "batch", "preview": true, "format": J(format), "state": J(state), "outputs": J(outputs), "disk": disk.json,
                   "damaged": J(damagedRaws(pending)), "items": .array((journal?.items ?? planned).map(\.view))])
        return 0
    }
    if let journal, !journal.completed, !resume { return failure(journal, "Batch was interrupted. Inspect outputs and rerun the same command with --resume.") }
    if !disk.ok { return failure(journal, disk.problem + ". Nothing was run.") }
    let j = journal ?? Journal()
    do {
        if journal == nil {
            try fm.createDirectory(atPath: output, withIntermediateDirectories: true)
            j.fingerprint = fingerprint; j.format = format; j.source = source; j.output = output; j.items = planned
            try j.write()
        }
        if j.completed {
            for i in j.items.indices { try j.items[i].verify(format) }
        } else {
            if reuse {
                session = EditSession()
                // Reuse keeps the export gate for the whole render pass; other batches let single exports in between items.
                if j.items.contains(where: { $0.status != "done" }) { renderGate = try Gate.acquire("export", "another IEDT export") }
            }
            var row = 0
            for i in j.items.indices {
                if j.items[i].status == "done" { try j.items[i].verify(format); continue }
                let item = j.items[i]
                // Other programs may have used the space since the batch started.
                let room = try diskFor([item.input], output, format)
                if !room.ok { return failure(j, "Batch stopped before \(name(item.input)): " + room.problem) }
                j.items[i].status = "running"; j.items[i].error = nil
                try j.write()
                do {
                    try check(!fm.fileExists(atPath: item.output), "Output appeared outside the batch journal; inspect or move it before resuming: " + item.output)
                    var task = EditTask(input: item.input, output: item.output, xml: format == "xml", lookOptional: lookOptional)
                    task.session = session
                    let r = try reuse ? runEdit(task) : export(task)
                    try j.items[i].commit(format, seen: r.rendered)
                    j.items[i].lookSkipped = r.lookSkipped; j.items[i].status = "done"; row = 0
                } catch {
                    let why = text(error)
                    j.items[i].status = "failed"; j.items[i].error = why; row += 1
                    try? j.write()
                    let stop = batchWide.contains(where: why.hasPrefix) || (strictLook && why.hasPrefix("Look unavailable on this RAW"))
                    if stop || row >= maxConsecutiveFailures {
                        return failure(j, "Batch stopped at \(name(item.input))" + (stop ? "" : " after \(row) failures in a row") + ": " + why)
                    }
                    note("iedt-batch " + J.object([("failed", J(name(item.input))), ("error", J(why)), ("next", "continuing")]).text)
                    continue
                }
                try j.write()
            }
            // Files checked earlier in this run are read again only if their size or time changed since.
            for i in j.items.indices where j.items[i].status == "done" && !(verified.contains(j.items[i].output) && j.items[i].unchanged) { try j.items[i].verify(format) }
            let bad = j.items.filter { $0.status != "done" }
            if !bad.isEmpty {
                return failure(j, "\(bad.count) of \(j.items.count) items failed, the others are done: " + bad.prefix(10).map { name($0.input) }.joined(separator: ", ")
                    + (bad.count > 10 ? ", ..." : "") + ". Fix the cause and rerun with --resume. First error: " + (bad[0].error ?? ""))
            }
            j.completed = true
            try j.write()
        }
    } catch { return failure(j, text(error)) }
    printJson(["command": "batch", "preview": false, "format": J(format), "state": "completed", "outputs": J(j.items.map(\.output)),
               "lookSkipped": J(j.items.filter(\.lookSkipped).map { name($0.input) }), "items": .array(j.items.map(\.view))])
    return 0
}
