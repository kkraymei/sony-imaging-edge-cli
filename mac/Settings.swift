import Foundation

// Parameters shared by all commands, and the Sony settings XML. Same keys, ranges and raw values as the Windows CLI.
let looks: [String: Int] = ["ST": 2, "PT": 8, "NT": 7, "VV": 4, "VV2": 19, "FL": 18, "IN": 20, "SH": 21, "BW": 16, "SE": 17]
let fields: [String: String] = [
    "contrast": "Contrast", "whites": "WhiteLevel", "blacks": "BlackLevel", "highlights": "HighlightLevel",
    "shadows": "ShadowLevel", "fade": "Fade", "hue": "Hue", "saturation": "Saturation",
    "tint": "ColorRendering", "temperature-adjust": "TemperatureAdjust", "sharpness": "ApConGain",
    "overshoot": "OverShoot", "undershoot": "UnderShoot", "threshold": "Threshold",
    "fineness": "Fineness", "clarity": "Clarity", "radius": "CentralRadius",
    "center": "CentralStrength", "periphery": "PeripheralStrength",
    "distortion": "DistortionCorrection", "ca": "ColorAberrationCorrection"]
let jpegKeys = ["CentralRadius", "CentralStrength", "PeripheralStrength"]
let geometry = ["rotate", "crop-width", "crop-height", "tilt"]
let displays = ["display-highlights", "display-shadows", "display-gamut"]
let channels = ["Y", "R", "G", "B"]

typealias Curve = [[Double]]
var expected: [String: Int] = [:]
var nr: [String: Int] = [:]
var curves: [String: Curve] = [:]
var look: String?
var presetFrom: String?       // --preset FILE, read as a template
var template: XMLDocument?
func option(_ key: String) -> Int { expected[key] ?? 0 }

func number(_ s: String, _ min: Int, _ max: Int) throws -> Int {
    guard let n = Int(s), n >= min, n <= max else { throw Err("Expected \(min)..\(max)") }
    return n
}
private func set(_ key: String, _ value: Int) throws {
    try check(expected[key] == nil, "Duplicate setting " + key)
    expected[key] = value
}

func parseSettings(_ args: [String]) throws -> [String] {
    var rest: [String] = [], i = 0
    while i < args.count {
        defer { i += 1 }
        if args[i] == "--preset" {
            i += 1
            try check(presetFrom == nil && i < args.count, "Use --preset FILE once")
            presetFrom = full(args[i])
            template = try loadXml(presetFrom!)
            continue
        }
        if args[i] != "--set" { rest.append(args[i]); continue }
        i += 1
        try check(i < args.count, "Missing setting")
        let kv = args[i].split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        try check(kv.count == 2, "Use --set key=value")
        try parseSetting(kv[0].lowercased(), kv[1].uppercased())
    }
    try check(nr["nr"] == nil || nr["nr"] == 2 || nr.count == 1, "NR sliders require manual")
    let any = template != nil || !expected.isEmpty || !nr.isEmpty || !curves.isEmpty
    try check(!any || ["batch", "preset", "read", "export"].contains(rest.first ?? ""), "Settings require read, preset or export")
    return rest
}
private func parseSetting(_ key: String, _ v: String) throws {
    switch key {
    case "look", "creative-look":
        guard let n = looks[v] else { throw Err("Unknown Creative Look") }
        try set("ColorModeByNum", n); look = v
    case "exposure":
        let plain = v.range(of: #"^[+-]?(\d+(\.\d*)?|\.\d+)$"#, options: .regularExpression) != nil
        guard plain, let ev = Decimal(string: v, locale: Locale(identifier: "en_US_POSIX")), abs(ev) <= 2,
              case let raw = NSDecimalNumber(decimal: ev * 300), raw.decimalValue == Decimal(raw.intValue) else {
            throw Err("Exposure -2..2 EV (0.01 EV steps)")
        }
        try set("Exposure", raw.intValue)
    case "wb", "white-balance":
        try set("WhiteBalanceMode", v == "AUTO" ? 13 : 2)
        if v != "AUTO" { try set("ColorTemperature", number(v, 2100, 9900)) }
    case "dro":
        try set("enableDRO", v == "OFF" ? 0 : v == "AUTO" ? 1 : 2)
        if v != "OFF" && v != "AUTO" { try set("DROAnkle", number(v, 0, 150)) }
    case "display-highlights", "display-shadows", "display-gamut":
        try check(v == "ON" || v == "OFF", "Display toggle requires on or off")
        try set(key, v == "ON" ? 1 : 0)
    case "rotate": try set(key, number(v, 0, 270))
    case "crop-width", "crop-height": try set(key, number(v, 1, 65535))
    case "tilt": try set(key, number(v, -100, 100))
    case "nr":
        guard let mode = ["OFF": 0, "AUTO": 1, "MANUAL": 2][v] else { throw Err("nr=off|auto|manual") }
        try check(nr[key] == nil, "Duplicate setting nr"); nr[key] = mode
    case "nr-gain", "nr-edge", "nr-chroma":
        try check(nr[key] == nil, "Duplicate setting " + key)
        nr[key] = try number(v, 0, key == "nr-chroma" ? 10 : 100)
    case _ where key.hasPrefix("curve-"):
        let c = String(key.dropFirst(6)).uppercased()
        try check(channels.contains(c), "Curve channel Y R G B")
        try check(curves[c] == nil, "Duplicate setting " + key)
        let points = try v.split(separator: ",", omittingEmptySubsequences: false).map {
            try $0.split(separator: ":", omittingEmptySubsequences: false).map { try coord(String($0)) }
        }
        try validatePoints(points); curves[c] = points
    default:
        guard let field = fields[key] else { throw Err("Unknown setting " + key) }
        if key == "distortion" || key == "ca" {
            try check(v == "ON" || v == "OFF", key + "=on|off")
            try set(field, v == "ON" ? 1 : 2); return
        }
        let limit = key == "temperature-adjust" ? 500 : 100
        let positive = ["fade", "clarity", "fineness", "radius", "center", "periphery"].contains(key)
        try set(field, number(v, positive ? 0 : -limit, limit))
    }
}
private func coord(_ s: String) throws -> Double {
    guard let v = Double(s), v >= 0, v <= 1 else { throw Err("Curve coordinates must be 0..1") }
    return v
}
private func validatePoints(_ points: Curve) throws {
    try check((2...16).contains(points.count), "Use 2..16 curve points")
    var last = -1.0
    for p in points { try check(p.count == 2 && p[0] > last, "Use increasing x:y pairs"); last = p[0] }
}
func validateGeometry(xml: Bool = false) throws {
    try check(!xml || !geometry.contains { expected[$0] != nil }, "Sony settings XML does not store rotate, crop or tilt; use export or batch --format jpg|tif")
    try check(option("rotate") % 90 == 0, "rotate requires 0, 90, 180 or 270")
    try check((option("crop-width") == 0) == (option("crop-height") == 0), "Specify both crop-width and crop-height")
}
func validateJpeg(_ path: String) throws {
    try check(template == nil && nr.isEmpty && expected.keys.allSatisfy { jpegKeys.contains($0) || geometry.contains($0) || displays.contains($0) },
              "Unsupported JPEG setting. Creative Look, NR, sharpening and XML require ARW.")
    try validateGeometry()
    try check(curves.isEmpty, "Tone curves for JPEG input are not available on macOS; they work with ARW input")
    _ = try readImage(path, bits: 8)
}

// MARK: Sony settings XML

func field(_ node: XMLElement, _ key: String) throws -> XMLElement {
    let kids = (node.children ?? []).compactMap { $0 as? XMLElement }
    for i in kids.indices.dropLast() where kids[i].name == "key" && kids[i].stringValue == key { return kids[i + 1] }
    throw Err("Missing Sony field " + key)
}
func xmlRoot(_ doc: XMLDocument) throws -> XMLElement {
    guard let plist = doc.rootElement(), plist.name == "plist", let dict = plist.elements(forName: "dict").first else { throw Err("Invalid Sony plist") }
    return try field(dict, "DevelopmentParameters")
}
func xmlValues(_ doc: XMLDocument) throws -> [String: Int] {
    var map: [String: Int] = [:]
    for group in ["Adjuster", "PeripheralIllumination", "CustomParameters"] {
        let kids = (try field(xmlRoot(doc), group).children ?? []).compactMap { $0 as? XMLElement }
        for i in kids.indices.dropLast() where kids[i].name == "key" && kids[i + 1].name == "integer" {
            guard let n = Int(kids[i + 1].stringValue ?? "") else { throw Err("Invalid Sony integer " + (kids[i].stringValue ?? "")) }
            map[kids[i].stringValue ?? ""] = n
        }
    }
    return map
}
func xmlCurves(_ doc: XMLDocument) throws -> [String: Curve] {
    var result: [String: Curve] = [:]
    for c in channels {
        let line = try field(field(xmlRoot(doc), "ToneCurve_" + c), "ToneCurve")
        let count = try number(field(line, "ControlPointCount").stringValue ?? "", 2, 16)
        let points: Curve = try (0..<count).map {
            let p = try field(line, "ControlPoint\($0)")
            return [try coord(field(p, "X").stringValue ?? ""), try coord(field(p, "Y").stringValue ?? "")]
        }
        try validatePoints(points); result[c] = points
    }
    return result
}
func loadXml(_ path: String) throws -> XMLDocument {
    try check(isFile(path) && fileSize(path) < 1_048_576, "Missing or oversized Sony XML")
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    // Entities are never needed in these files. The standard property-list DOCTYPE is only a name.
    try check(data.range(of: Data("<!ENTITY".utf8)) == nil, "Sony XML with entities is not accepted")
    let doc: XMLDocument
    do { doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) } catch { throw Err("Invalid Sony XML: " + path) }
    let map = try xmlValues(doc)
    try check(map["Exposure"] != nil && map["ColorModeByNum"] != nil, "Invalid Sony settings")
    _ = try xmlCurves(doc)
    return doc
}
// The settings a photo should get: its own values or the template's, changed by --set.
func requested(_ base: Params, skipLook: Bool) throws -> Params {
    var p = try template.map(Params.init) ?? base
    for (key, value) in expected where !geometry.contains(key) && !(skipLook && key == "ColorModeByNum") { p.raw[key] = value }
    for (c, points) in curves { p.curves[c] = points }
    // Edit clears this mode itself when a look or a settings file is applied.
    if template != nil || (look != nil && !skipLook) { p.raw["EffectMode"] = 0 }
    if !nr.isEmpty {
        let mode = nr["nr"] ?? 2
        // Off and auto store centred sliders, as Edit does itself.
        if mode != 2 { for k in ["nrGain", "nrEdge", "nrChroma"] { p.raw[k] = 0 } }
        p.raw["enableNR"] = mode == 0 ? 0 : 1
        p.raw["NrOption"] = mode
        p.raw.merge(nrRaw()) { $1 }
    }
    return p
}
func fixed15(_ v: Double) -> String { String(format: "%.15f", locale: Locale(identifier: "en_US_POSIX"), v) }
func curveJson(_ map: [String: Curve]) -> J {
    .object(channels.compactMap { c in map[c].map { (c, .array($0.map { .array($0.map { .double($0) }) })) } })
}
private func checkCurve(_ c: String, _ a: Curve, _ b: Curve) throws {
    // Edit stores curve points in steps of 1/511 inside the photo.
    let near = 0.51 / ArwSettings.curveScale
    let same = a.count == b.count && zip(a, b).allSatisfy { abs($0[0] - $1[0]) < near && abs($0[1] - $1[1]) < near }
    let show = { (p: Curve) in p.map { "\($0[0]):\($0[1])" }.joined(separator: ",") }
    try check(same, "Sony curve mismatch \(c) expected=\(show(a)) actual=\(show(b))")
}
// Compares settings read back from Edit with the requested ones. Fields missing in `actual` were not readable.
func verify(_ actual: Params, against wanted: Params, curves: Bool) throws {
    let wrong = actual.raw.filter { wanted.raw[$0.key] != $0.value }.sorted { $0.key < $1.key }
        .map { "\($0.key) expected \(wanted.raw[$0.key].map(String.init) ?? "none") actual \($0.value)" }
    try check(wrong.isEmpty, "Sony verification failed: " + wrong.joined(separator: ", "))
    if curves { for c in channels { try checkCurve(c, wanted.curves[c]!, actual.curves[c]!) } }
}
func settingsReport(_ p: Params, curvesRead: Bool) throws -> J {
    let raw = p.raw
    var changed: [String: Int] = [:]
    if let template { for (key, value) in try xmlValues(template) where expected[key] == nil && raw[key] != value && (nr.isEmpty || !(key.lowercased().hasPrefix("nr") || key == "enableNR")) { changed[key] = raw[key] } }
    let mode = raw["WhiteBalanceMode"] ?? -1, dro = raw["enableDRO"] ?? -1, color = raw["ColorModeByNum"] ?? -1
    let wb = mode == 2 ? String(raw["ColorTemperature"] ?? 0) : mode == 13 ? "auto" : mode == 1 ? "camera" : "mode-\(mode)"
    let droText = dro == 2 ? String(raw["DROAnkle"] ?? 0) : dro == 1 ? "auto" : dro == 0 ? "off" : "mode-\(dro)"
    let noise: J = ["mode": J(raw["NrOption"] ?? -1), "gain": J(50 + (raw["nrGain"] ?? 0) / 2),
                    "edge": J(50 + (raw["nrEdge"] ?? 0) / 2), "chroma": J(5 + (raw["nrChroma"] ?? 0) / 20)]
    return ["extra": ["curves": curveJson(p.curves), "curvesReadBack": J(curvesRead), "normalized": J(changed), "noise": noise],
            "look": J(looks.first { $0.value == color }?.key ?? (color == 1 || color == 22 ? "camera" : "unknown")),
            "exposure": .double(Double(raw["Exposure"] ?? 0) / 300), "wb": J(wb), "dro": J(droText), "raw": J(raw)]
}
// NR slider positions as Sony stores them.
func nrRaw() -> [String: Int] {
    var map: [String: Int] = [:]
    if let v = nr["nr-gain"] { map["nrGain"] = 2 * (v - 50) }
    if let v = nr["nr-edge"] { map["nrEdge"] = 2 * (v - 50) }
    if let v = nr["nr-chroma"] { map["nrChroma"] = 20 * (v - 5) }
    return map
}
