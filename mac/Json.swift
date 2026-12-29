import Foundation

// JSON values that keep the key order they were written in, so output reads like the Windows CLI's.
indirect enum J: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByNilLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    case null, bool(Bool), int(Int), double(Double), string(String), array([J]), object([(String, J)])

    init(stringLiteral v: String) { self = .string(v) }
    init(integerLiteral v: Int) { self = .int(v) }
    init(floatLiteral v: Double) { self = .double(v) }
    init(booleanLiteral v: Bool) { self = .bool(v) }
    init(nilLiteral: ()) { self = .null }
    init(arrayLiteral v: J...) { self = .array(v) }
    init(dictionaryLiteral v: (String, J)...) { self = .object(v) }
    init(_ v: String?) { self = v.map { .string($0) } ?? .null }
    init(_ v: Int) { self = .int(v) }
    init(_ v: Bool) { self = .bool(v) }
    init(_ v: [String]) { self = .array(v.map { .string($0) }) }
    init(_ v: [String: Int]) { self = .object(v.sorted { $0.key < $1.key }.map { ($0.key, .int($0.value)) }) }

    static func parse(_ text: String) throws -> J {
        guard let data = text.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { throw Err("Invalid JSON") }
        return convert(any)
    }
    private static func convert(_ any: Any) -> J {
        switch any {
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return CFNumberIsFloatType(n) ? .double(n.doubleValue) : .int(n.intValue)
        case let s as String: return .string(s)
        case let a as [Any]: return .array(a.map(convert))
        case let d as [String: Any]: return .object(d.sorted { $0.key < $1.key }.map { ($0.key, convert($0.value)) })
        default: return .null
        }
    }

    subscript(_ key: String) -> J? {
        if case .object(let items) = self { return items.first { $0.0 == key }?.1 }
        return nil
    }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var int: Int? {
        if case .int(let n) = self { return n }
        if case .double(let d) = self, d == d.rounded(), abs(d) < 1e15 { return Int(d) }
        return nil
    }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var array: [J]? { if case .array(let a) = self { return a }; return nil }
    var strings: [String] { array?.compactMap(\.string) ?? [] }

    var text: String { write(sorted: false) }
    // For comparing two values regardless of the order their keys were stored in.
    var canonical: String { write(sorted: true) }

    private func write(sorted: Bool) -> String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int(let n): return String(n)
        case .double(let d):
            if !d.isFinite { return "null" }
            return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : "\(d)"
        case .string(let s): return J.quote(s)
        case .array(let a): return "[" + a.map { $0.write(sorted: sorted) }.joined(separator: ",") + "]"
        case .object(let o):
            let items = sorted ? o.sorted { $0.0 < $1.0 } : o
            return "{" + items.map { J.quote($0.0) + ":" + $0.1.write(sorted: sorted) }.joined(separator: ",") + "}"
        }
    }
    private static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}
