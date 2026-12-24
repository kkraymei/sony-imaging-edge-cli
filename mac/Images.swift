import Foundation
import ImageIO
import UniformTypeIdentifiers

// Reads numbers from a TIFF-structured file (ARW and TIFF). Reads past the end throw.
final class TiffReader {
    struct End: Error {}
    let file: FileHandle, size: Int
    private(set) var big = false
    init(_ path: String) throws {
        guard let f = FileHandle(forReadingAtPath: path) else { throw Err("Cannot read " + path) }
        file = f; size = fileSize(path)
    }
    deinit { try? file.close() }
    func bytes(_ at: Int, _ n: Int) throws -> [UInt8] {
        guard at >= 0, at + n <= size else { throw End() }
        try file.seek(toOffset: UInt64(at))
        guard let d = try file.read(upToCount: n), d.count == n else { throw End() }
        return [UInt8](d)
    }
    func value(_ b: ArraySlice<UInt8>) -> Int { (big ? Array(b) : b.reversed()).reduce(0) { $0 << 8 | Int($1) } }
    func read(_ at: Int, _ n: Int) throws -> Int { value(try bytes(at, n)[...]) }
    // First directory offset, or nil when this is not a TIFF.
    func header() throws -> Int? {
        let order = try bytes(0, 2)
        guard order == [0x49, 0x49] || order == [0x4D, 0x4D] else { return nil }
        big = order[0] == 0x4D
        return try read(2, 2) == 42 ? read(4, 4) : nil
    }
    struct Entry { let tag: Int, type: Int, count: Int, at: Int }  // at: where the value field starts
    func entries(_ ifd: Int) throws -> (list: [Entry], next: Int) {
        let n = try read(ifd, 2), b = try bytes(ifd + 2, n * 12 + 4)
        let list = (0..<n).map { i in
            Entry(tag: value(b[(i * 12)..<(i * 12 + 2)]), type: value(b[(i * 12 + 2)..<(i * 12 + 4)]),
                  count: value(b[(i * 12 + 4)..<(i * 12 + 8)]), at: ifd + 2 + i * 12 + 8)
        }
        return (list, value(b[(n * 12)..<(n * 12 + 4)]))
    }
    // SHORT, LONG or IFD values of an entry; nil for other types.
    func values(_ e: Entry) throws -> [Int]? {
        let size = e.type == 3 ? 2 : e.type == 4 || e.type == 13 ? 4 : 0
        guard size > 0, e.count > 0, e.count <= 1_000_000 else { return nil }
        let b = try bytes(e.count * size > 4 ? read(e.at, 4) : e.at, e.count * size)
        return (0..<e.count).map { value(b[($0 * size)..<($0 * size + size)]) }
    }
    // End of the last image block listed in the file. nil when no strip or tile is listed.
    func imageEnd() throws -> Int? {
        guard let first = try header() else { throw Err("Not a TIFF") }
        var queue = [first], seen = Set<Int>(), end = 0, image = false
        while !queue.isEmpty && seen.count < 64 {
            let at = queue.removeFirst()
            if at == 0 || !seen.insert(at).inserted { continue }
            let (list, next) = try entries(at)
            var tags: [Int: [Int]] = [:]
            for e in list where [0x14A, 0x111, 0x117, 0x144, 0x145, 0x201, 0x202].contains(e.tag) { tags[e.tag] = try values(e) }
            queue += tags[0x14A] ?? []
            for (o, l) in [(0x111, 0x117), (0x144, 0x145), (0x201, 0x202)] {
                guard let offsets = tags[o], let lengths = tags[l] else { continue }
                if o != 0x201 { image = true }
                for (x, y) in zip(offsets, lengths) { end = max(end, x + y) }
            }
            queue.append(next)
        }
        return image ? end : nil
    }
}

// Edit exports a black picture without an error when the tail of an ARW is missing, so every image block
// listed in the file must lie inside it. This finds missing data, not wrong data.
func rawProblem(_ path: String) -> String? {
    do {
        let r = try TiffReader(path)
        if r.size < 8 { return "RAW file is incomplete: \(r.size) bytes" }
        guard try r.header() != nil else { return "RAW file is not a Sony ARW: " + name(path) }
        guard let end = try r.imageEnd() else { return "RAW file has no image data: " + name(path) }
        return end > r.size ? "RAW file is incomplete: \(name(path)) needs \(end) bytes, has \(r.size)" : nil
    } catch is TiffReader.End { return "RAW file is incomplete: \(name(path)) ends inside its directory" }
    catch { return "RAW file cannot be read: \(name(path)): \(text(error))" }
}
// Camera orientation from IFD0 of an ARW; 1 when the tag is missing.
func rawOrientation(_ path: String) throws -> Int {
    let r = try TiffReader(path)
    guard let first = try r.header() else { throw Err("Not a TIFF-based RAW") }
    guard let e = try r.entries(first).list.first(where: { $0.tag == 274 }) else { return 1 }
    let o = try r.values(e)?.first ?? 1
    return (1...8).contains(o) ? o : 1
}
// Developed size, unrotated, from EXIF PixelXDimension and PixelYDimension; nil when absent.
func rawSize(_ path: String) -> (width: Int, height: Int)? {
    guard let r = try? TiffReader(path), let first = try? r.header(),
          let exif = try? r.entries(first).list.first(where: { $0.tag == 0x8769 }), let at = try? r.values(exif)?.first,
          let list = try? r.entries(at).list,
          let w = list.first(where: { $0.tag == 0xA002 }), let h = list.first(where: { $0.tag == 0xA003 }),
          let x = try? r.values(w)?.first, let y = try? r.values(h)?.first, x > 0, y > 0 else { return nil }
    return (x, y)
}

struct ImageFacts {
    var path = "", width = 0, height = 0, orientation = 1, depth = 0, bytes = 0, written = 0
    var turned: Bool { orientation >= 5 && orientation <= 8 }
    var displayWidth: Int { turned ? height : width }
    var displayHeight: Int { turned ? width : height }
}
// Reads size, depth and orientation, and refuses files whose image data is cut short.
func readImage(_ path: String, bits: Int = 0) throws -> ImageFacts {
    guard let s = stamp(path) else { throw Err("Missing image " + path) }
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options), let type = CGImageSourceGetType(src) as String?,
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, options) as? [CFString: Any],
          let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { throw Err("Cannot read image " + path) }
    let tif = type == UTType.tiff.identifier, jpeg = type == UTType.jpeg.identifier
    let depth = p[kCGImagePropertyDepth] as? Int ?? 8
    try check(bits == 0 || (depth == bits && (bits == 16 ? tif : jpeg)), "Unexpected image format or depth")
    if tif {
        guard let end = try? TiffReader(path).imageEnd(), end <= s.bytes else { throw Err("Incomplete TIFF " + path) }
    } else if jpeg {
        try check(CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete && jpegEnds(path, s.bytes), "Incomplete JPEG " + path)
    }
    return ImageFacts(path: path, width: w, height: h, orientation: p[kCGImagePropertyOrientation] as? Int ?? 1, depth: depth, bytes: s.bytes, written: s.written)
}
// An end-of-image marker near the end; cameras may pad the file after it.
private func jpegEnds(_ path: String, _ size: Int) -> Bool {
    guard let f = FileHandle(forReadingAtPath: path) else { return false }
    defer { try? f.close() }
    try? f.seek(toOffset: UInt64(max(0, size - 65536)))
    guard let tail = try? f.readToEnd() else { return false }
    return tail.range(of: Data([0xFF, 0xD9]), options: .backwards) != nil
}
func inspect(_ path: String) throws -> J {
    let i = try readImage(path)
    return ["path": J(path), "Width": J(i.width), "Height": J(i.height), "orientation": J(i.orientation),
            "displayWidth": J(i.displayWidth), "displayHeight": J(i.displayHeight), "depth": J(i.depth), "bytes": J(i.bytes)]
}

// Edit ignores mirrored EXIF orientations. The working copy is turned upright and saved with orientation 1.
func isMirrored(_ path: String) throws -> Bool { [2, 4, 5, 7].contains(try readImage(path).orientation) }
func normalizeMirroredJpeg(_ path: String) throws {
    guard try isMirrored(path) else { return }
    let url = URL(fileURLWithPath: path), part = path + ".normalized"
    defer { try? fm.removeItem(atPath: part) }
    let facts = try readImage(path)
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                   kCGImageSourceThumbnailMaxPixelSize: max(facts.width, facts.height)] as [CFString: Any] as CFDictionary
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options),
          image.width == facts.displayWidth, image.height == facts.displayHeight,
          var p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: part) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw Err("Mirrored JPEG normalization failed") }
    p[kCGImagePropertyOrientation] = 1
    if var t = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { t[kCGImagePropertyTIFFOrientation] = 1; p[kCGImagePropertyTIFFDictionary] = t }
    p[kCGImageDestinationLossyCompressionQuality] = 1.0
    CGImageDestinationAddImage(out, image, p as CFDictionary)
    try check(CGImageDestinationFinalize(out), "Mirrored JPEG normalization failed")
    try check(rename(part, path) == 0 && readImage(path).orientation == 1, "Mirrored JPEG normalization failed")
}

// Free-space estimate for batches. TIFF16 is uncompressed: width x height x 6 is close to exact.
// JPEG size depends on content; 0.75 byte per pixel is above every sample measured on Windows (0.53).
struct DiskState {
    var ok = true, need = 0, free = 0, folder = ""
    var json: J { ["ok": J(ok), "needBytes": J(need), "freeBytes": J(free), "folder": J(folder)] }
    var problem: String { "Not enough disk space in \(folder): about \(gigabytes(need)) needed, \(gigabytes(free)) free" }
}
func gigabytes(_ n: Int) -> String { String(format: "%.1f GB", Double(n) / 1_073_741_824) }
func freeBytes(_ path: String) throws -> Int {
    var dir = path
    while !isDir(dir) && dir != "/" { dir = folder(dir) }
    var s = statfs()
    try check(statfs(dir, &s) == 0, "Cannot read free space for " + path)
    return Int(s.f_bavail) * Int(s.f_bsize)
}
func estimateOutput(_ input: String, _ format: String) -> Int {
    if format == "xml" { return 64 << 10 }
    var pixels = isJpeg(input) ? (try? readImage(input)).map { $0.width * $0.height } ?? 0 : rawSize(input).map { $0.width * $0.height } ?? 0
    if pixels <= 0 { pixels = fileSize(input) }  // Sony RAW files hold at least one byte per pixel
    return format == "tif" ? pixels * 6 + (1 << 20) : pixels * 3 / 4
}
// Every pending output, one working copy of the largest input, and a reserve.
func diskFor(_ pending: [String], _ output: String, _ format: String) throws -> DiskState {
    var s = DiskState(free: try freeBytes(output), folder: output)
    if pending.isEmpty { return s }
    s.need = pending.map { estimateOutput($0, format) }.reduce(0, +) + pending.map(fileSize).max()! + (512 << 20)
    s.ok = s.free >= s.need
    return s
}
