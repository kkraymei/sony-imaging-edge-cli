import Foundation

// Sony's development settings: raw integers by XML field name, plus the four tone curves.
struct Params {
    var raw: [String: Int] = [:]
    var curves: [String: Curve] = [:]
    static let identity: Curve = [[0, 0], [1, 1]]

    init(raw: [String: Int] = [:]) { self.raw = raw; for c in channels { curves[c] = Params.identity } }
    init(_ doc: XMLDocument) throws { raw = try xmlValues(doc); curves = try xmlCurves(doc) }
}

// Edit keeps its settings inside the ARW as a small tag table at the end of the file. The table holds two versions,
// "as shot" and "current". IEDT writes the table into its working copy, so Edit opens the photo with the requested
// settings and no file dialog is needed. Every field of Sony's settings XML has its place here; the mapping was
// read from files saved by Edit 4.1.00.03062 and checked against the XML exported by the same Edit.
enum ArwSettings {
    struct Tag { let id: Int, type: Int; var values: [Int]; var text = Data() }  // text: ASCII tags only

    // XML field, tag, TIFF type (3 SHORT, 4 LONG, 9 signed LONG), index in the tag.
    private static let map: [(name: String, tag: Int, at: Int)] = [
        ("ColorModeByNum", 0x8000, 0), ("EffectMode", 0x8001, 0), ("WhiteBalanceMode", 0x8002, 0), ("ColorTemperature", 0x8013, 0),
        ("TemperatureAdjust", 0x8014, 0), ("ColorRendering", 0x8015, 0), ("Saturation", 0x8016, 0), ("Contrast", 0x8017, 0),
        ("Exposure", 0x8018, 0), ("Hue", 0x8019, 0), ("ApConGain", 0x801a, 0), ("OverShoot", 0x801b, 0), ("UnderShoot", 0x801c, 0),
        ("Threshold", 0x801d, 0), ("enableNR", 0x801e, 0), ("GrayPointX0", 0x8021, 0), ("GrayPointY0", 0x8021, 1), ("GrayPointX1", 0x8021, 2),
        ("GrayPointY1", 0x8021, 3), ("enableDRO", 0x8022, 0), ("DROAnkle", 0x8023, 0), ("DROShoulder", 0x8024, 0), ("FlagHueTurnBlock", 0x8026, 0),
        ("nrGain", 0x8027, 0), ("nrEdge", 0x8028, 0), ("nrChroma", 0x8029, 0), ("DROShadowDetail", 0x802d, 0), ("CentralRadius", 0x8030, 0),
        ("CentralStrength", 0x8031, 0), ("PeripheralStrength", 0x8032, 0), ("DistortionCorrection", 0x8040, 0), ("ColorAberrationCorrection", 0x900d, 0),
        ("GrayPointUseBR", 0x9015, 0), ("GrayPointWbR", 0x9016, 0), ("GrayPointWbB", 0x9016, 1), ("WhiteLevel", 0x9017, 0), ("BlackLevel", 0x9018, 0),
        ("HighlightLevel", 0x9019, 0), ("ShadowLevel", 0x901a, 0), ("Fade", 0x901b, 0), ("Clarity", 0x901c, 0), ("Fineness", 0x901d, 0),
        ("ToneCurveVersion", 0x9100, 0)]
    private static let curveTags: [String: (x: Int, y: Int)] = ["R": (0x9000, 0x9004), "G": (0x9001, 0x9005), "B": (0x9002, 0x9006), "Y": (0x9003, 0x9007)]
    static let curveScale = 511.0

    // The table Edit writes for an untouched photo.
    private static let untouched: [Tag] = {
        func t(_ id: Int, _ type: Int, _ v: Int...) -> Tag { Tag(id: id, type: type, values: v) }
        var list = [t(0x201, 4, 0), t(0x202, 4, 0), t(0x8000, 4, 1), t(0x8001, 4, 2), t(0x8002, 4, 1), t(0x8013, 3, 6000)]
        list += (0x8014...0x801d).map { t($0, 9, 0) }
        list += [t(0x801e, 3, 1), t(0x8021, 3, 0, 0, 0, 0, 65535, 65535, 65535, 65535), t(0x8022, 3, 1), t(0x8023, 9, 0), t(0x8024, 9, 50), t(0x8026, 3, 0),
                 t(0x8027, 9, 0), t(0x8028, 9, 0), t(0x8029, 9, 0), t(0x802d, 9, 50), t(0x8030, 3, 80), t(0x8031, 3, 0), t(0x8032, 3, 0), t(0x8040, 9, 1)]
        list += (0x9000...0x9007).map { t($0, 3, 0, 511) }
        list += [t(0x900d, 9, 1), t(0x900e, 4, 0), t(0x900f, 9, 0), t(0x9010, 4, 0), t(0x9011, 4, 0, 0, 0, 0), t(0x9012, 4, 1616, 1080), t(0x9013, 9, 1),
                 t(0x9014, 9, 5), t(0x9015, 9, 0), t(0x9016, 9, 0, 0), t(0x9017, 9, 0), t(0x9018, 9, 0), t(0x9019, 9, 0), t(0x901a, 9, 0), t(0x901b, 4, 0),
                 t(0x901c, 4, 10), t(0x901d, 4, 50), t(0x9100, 4, 65536)]
        return list
    }()
    static var defaults: Params { params(untouched) }

    private static func params(_ tags: [Tag]) -> Params {
        var p = Params()
        for m in map { if let t = tags.first(where: { $0.id == m.tag }), t.values.count > m.at { p.raw[m.name] = t.values[m.at] } }
        // The mode itself is not in the table: Edit shows manual as soon as one of the sliders is off centre.
        p.raw["NrOption"] = p.raw["enableNR"] == 0 ? 0 : ["nrGain", "nrEdge", "nrChroma"].contains { p.raw[$0] ?? 0 != 0 } ? 2 : 1
        for (c, id) in curveTags {
            guard let x = tags.first(where: { $0.id == id.x })?.values, let y = tags.first(where: { $0.id == id.y })?.values, x.count == y.count, x.count >= 2 else { continue }
            p.curves[c] = zip(x, y).map { [Double($0) / curveScale, Double($1) / curveScale] }
        }
        return p
    }
    private static func apply(_ p: Params, to tags: inout [Tag]) throws {
        for m in map {
            guard let v = p.raw[m.name], let i = tags.firstIndex(where: { $0.id == m.tag }), tags[i].values.count > m.at else { continue }
            let range = tags[i].type == 3 ? 0...65535 : tags[i].type == 4 ? 0...Int(UInt32.max) : Int(Int32.min)...Int(Int32.max)
            try check(range.contains(v), "Setting out of range: \(m.name)=\(v)")
            tags[i].values[m.at] = v
        }
        for (c, id) in curveTags {
            guard let points = p.curves[c] else { continue }
            let grid = points.map { $0.map { Int(($0 * curveScale).rounded()) } }
            for i in 1..<grid.count { try check(grid[i][0] > grid[i - 1][0], "Curve \(c) points are closer than 1/511") }
            for (tag, axis) in [(id.x, 0), (id.y, 1)] {
                guard let i = tags.firstIndex(where: { $0.id == tag }) else { continue }
                tags[i].values = grid.map { $0[axis] }
            }
        }
    }

    // MARK: File layout

    private struct Place { let pointer: Int, block: Int }  // pointer: where the file stores the table's position
    private static func place(_ r: TiffReader) throws -> Place {
        do {
            guard let first = try r.header(), !r.big, let link = try r.entries(first).list.first(where: { $0.tag == 0xC634 }) else { throw Err("") }
            guard let t = try r.entries(r.read(link.at, 4)).list.first(where: { $0.tag == 0x7241 }), t.type == 4, t.count == 1 else { throw Err("") }
            return Place(pointer: t.at, block: try r.read(t.at, 4))
        } catch { throw Err("Unsupported RAW layout: no place for Sony settings") }
    }
    private static func versions(_ r: TiffReader, _ block: Int) throws -> (list: [[Tag]], current: Int) {
        let root = try r.entries(block).list
        guard let now = root.first(where: { $0.tag == 0xD000 }), let table = root.first(where: { $0.tag == 0xD001 }), (1...64).contains(table.count) else { throw Err("Unknown Sony settings table") }
        // Positions in the root count from the start of the block, those in a version from the start of the version.
        let at = table.count == 1 ? table.at : block + (try r.read(table.at, 4))
        let list = try (0..<table.count).map { i -> [Tag] in
            let start = block + (try r.read(at + 4 * i, 4))
            return try r.entries(start).list.map { e in
                let size = [2: 1, 3: 2, 4: 4, 9: 4][e.type] ?? 0
                try check(size > 0 && e.count > 0 && e.count < 4096, "Unknown Sony settings table")
                let b = try r.bytes(e.count * size > 4 ? start + r.read(e.at, 4) : e.at, e.count * size)
                if e.type == 2 { return Tag(id: e.tag, type: 2, values: [], text: Data(b)) }
                let v = (0..<e.count).map { r.value(b[($0 * size)..<($0 * size + size)]) }
                return Tag(id: e.tag, type: e.type, values: e.type == 9 ? v.map { Int(Int32(truncatingIfNeeded: $0)) } : v)
            }
        }
        let current = try r.read(now.at, 4)
        try check(list.indices.contains(current), "Unknown Sony settings table")
        return (list, current)
    }
    // Settings stored by an earlier editing session, or nil for a photo Edit has never saved.
    static func read(_ path: String) throws -> Params? {
        let r = try TiffReader(path), p = try place(r)
        if p.block == 0 { return nil }
        let v = try versions(r, p.block)
        return params(v.list[v.current])
    }
    // Rotation is the orientation tag at the start of the file, tilt is stored in 1/1000 degree, and the crop is a
    // rectangle on the unrotated picture. IEDT centres the crop, as Edit does.
    private static func applyGeometry(_ r: TiffReader, _ path: String, to tags: inout [Tag]) throws -> (at: Int, orientation: Int)? {
        func set(_ id: Int, _ v: [Int]) { if let i = tags.firstIndex(where: { $0.id == id }) { tags[i].values = v } }
        let now = try rawOrientation(path), turns = [1, 6, 3, 8]
        var turned = now, place: (at: Int, orientation: Int)?
        if option("rotate") != 0 {
            guard let start = turns.firstIndex(of: now), let first = try r.header(), let e = try r.entries(first).list.first(where: { $0.tag == 274 && $0.type == 3 }) else { throw Err("Cannot rotate this RAW: orientation \(now)") }
            turned = turns[(start + option("rotate") / 90) % 4]
            place = (e.at, turned)
        }
        if let tilt = expected["tilt"] { set(0x900E, [1]); set(0x900F, [tilt * 100]) }
        if option("crop-width") > 0 {
            guard let full = rawSize(path) else { throw Err("Cannot crop this RAW: picture size not found") }
            let sideways = turned == 6 || turned == 8
            let w = option(sideways ? "crop-height" : "crop-width"), h = option(sideways ? "crop-width" : "crop-height")
            let angle = abs(Double(tags.first { $0.id == 0x900F }?.values.first ?? 0)) / 1000 * .pi / 180
            // A tilted frame must stay inside the picture; Edit would otherwise shrink it.
            try check(Double(w) * cos(angle) + Double(h) * sin(angle) <= Double(full.width) + 0.5 && Double(w) * sin(angle) + Double(h) * cos(angle) <= Double(full.height) + 0.5,
                      "Crop \(option("crop-width"))x\(option("crop-height")) does not fit this photo at this rotation and tilt")
            let x = (full.width - w) / 2, y = (full.height - h) / 2
            set(0x900E, [1]); set(0x9010, [1]); set(0x9011, [x, y, x + w, y + h])
        }
        return place
    }
    // Appends a new table to a working copy and points the file at it. Image data is not touched.
    static func write(_ params: Params, to path: String) throws {
        let r = try TiffReader(path), p = try place(r)
        var shot = untouched, now = untouched
        if p.block != 0 { let v = try versions(r, p.block); shot = v.list[0]; now = v.list[v.current] }
        try apply(params, to: &now)
        let turn = try applyGeometry(r, path, to: &now)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let date = Data((f.string(from: Date()) + "\0").utf8)
        func dated(_ tags: [Tag]) -> Data {
            encode(tags.filter { $0.id != 0xD100 && $0.id != 0xD101 } + [0xD100, 0xD101].map { Tag(id: $0, type: 2, values: [], text: date) })
        }
        let parts = [dated(shot), dated(now)], head = 2 + 12 * 3 + 4
        var block = Data()
        block.add(3, 2)
        for (tag, count, value) in [(0xD000, 1, 1), (0xD001, 2, head), (0xD002, 1, 259)] { block.add(tag, 2); block.add(4, 2); block.add(count, 4); block.add(value, 4) }
        block.add(0, 4); block.add(head + 8, 4); block.add(head + 8 + parts[0].count, 4)
        block += parts[0] + parts[1]
        let h = try FileHandle(forUpdating: URL(fileURLWithPath: path))
        defer { try? h.close() }
        let end = Int(try h.seekToEnd())
        try check(end + block.count < Int(UInt32.max), "RAW file is too large")
        try h.write(contentsOf: block)
        var where_ = Data(); where_.add(end, 4)
        try h.seek(toOffset: UInt64(p.pointer))
        try h.write(contentsOf: where_)
        if let turn {
            var o = Data(); o.add(turn.orientation, 2)
            try h.seek(toOffset: UInt64(turn.at)); try h.write(contentsOf: o)
        }
    }
    private static func encode(_ tags: [Tag]) -> Data {
        let sorted = tags.sorted { $0.id < $1.id }, start = 2 + 12 * sorted.count + 4
        var entries = Data(), body = Data()
        entries.add(sorted.count, 2)
        for t in sorted {
            var raw = t.text
            for v in t.values { raw.add(v, t.type == 3 ? 2 : 4) }
            entries.add(t.id, 2); entries.add(t.type, 2); entries.add(t.type == 2 ? raw.count : t.values.count, 4)
            if raw.count <= 4 { entries += raw + Data(count: 4 - raw.count) } else {
                entries.add(start + body.count, 4)
                body += raw + Data(count: raw.count % 2)
            }
        }
        entries.add(0, 4)
        return entries + body
    }
}
private extension Data {
    mutating func add(_ v: Int, _ size: Int) { for i in 0..<size { append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
}

// Sony settings XML as Edit writes it.
func settingsXml(_ p: Params, creativeLook: Bool) -> String {
    let adjuster = ["ApConGain", "BlackLevel", "Clarity", "ColorAberrationCorrection", "ColorModeByNum", "ColorRendering", "ColorTemperature", "Contrast", "DROAnkle",
                    "DROShadowDetail", "DROShoulder", "DistortionCorrection", "EffectMode", "Exposure", "Fade", "Fineness", "FlagHueTurnBlock", "GrayPointUseBR", "GrayPointWbB",
                    "GrayPointWbR", "GrayPointX0", "GrayPointX1", "GrayPointY0", "GrayPointY1", "HighlightLevel", "Hue", "OverShoot", "Saturation", "ShadowLevel",
                    "TemperatureAdjust", "Threshold", "ToneCurveVersion", "UnderShoot", "WhiteBalanceMode", "WhiteLevel", "enableDRO", "enableNR", "nrChroma", "nrEdge", "nrGain"]
    var out = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
               "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">", "<plist version=\"1.0\">", "<dict>"]
    func dict(_ key: String, _ depth: Int, _ body: () -> Void) {
        let tab = String(repeating: "\t", count: depth)
        out += ["\(tab)<key>\(key)</key>", "\(tab)<dict>"]; body(); out.append("\(tab)</dict>")
    }
    func value(_ key: String, _ depth: Int, _ type: String, _ v: String) { let tab = String(repeating: "\t", count: depth); out += ["\(tab)<key>\(key)</key>", "\(tab)<\(type)>\(v)</\(type)>"] }
    dict("DevelopmentParameters", 1) {
        dict("Adjuster", 2) { for k in adjuster { value(k, 3, "integer", String(p.raw[k] ?? 0)) } }
        if creativeLook { value("CreativeLook", 2, "integer", "1") }  // Edit leaves the key out for older cameras
        dict("CustomParameters", 2) { value("NrOption", 3, "integer", String(p.raw["NrOption"] ?? 1)) }
        value("Name", 2, "string", "")
        dict("PeripheralIllumination", 2) { for k in jpegKeys { value(k, 3, "integer", String(p.raw[k] ?? 0)) } }
        for c in ["B", "G", "R", "Y"] {
            dict("ToneCurve_" + c, 2) {
                dict("ToneCurve", 3) {
                    let points = p.curves[c] ?? Params.identity
                    for (i, pt) in points.enumerated() { dict("ControlPoint\(i)", 4) { value("X", 5, "real", fixed15(pt[0])); value("Y", 5, "real", fixed15(pt[1])) } }
                    value("ControlPointCount", 4, "integer", String(points.count))
                }
            }
        }
    }
    return (out + ["</dict>", "</plist>", ""]).joined(separator: "\n")
}
