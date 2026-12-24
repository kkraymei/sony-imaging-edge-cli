import AppKit
import ApplicationServices

// Thin wrapper over the macOS Accessibility API, which reads and operates Edit's own controls.
struct UI: Equatable {
    let e: AXUIElement
    static func == (a: UI, b: UI) -> Bool { CFEqual(a.e, b.e) }

    static func app(_ pid: pid_t) -> UI {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, 10)
        return UI(e: e)
    }
    func raw(_ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }
    func element(_ key: String) -> UI? {
        guard let v = raw(key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return UI(e: v as! AXUIElement)
    }
    func list(_ key: String) -> [UI] { (raw(key) as? [AXUIElement] ?? []).map(UI.init) }
    func string(_ key: String) -> String { raw(key) as? String ?? "" }

    var role: String { string(kAXRoleAttribute) }
    var subrole: String { string(kAXSubroleAttribute) }
    var title: String { string(kAXTitleAttribute) }
    var about: String { string(kAXDescriptionAttribute) }
    var id: String { string(kAXIdentifierAttribute) }
    var children: [UI] { list(kAXChildrenAttribute) }
    var windows: [UI] { list(kAXWindowsAttribute) }
    var enabled: Bool { raw(kAXEnabledAttribute) as? Bool ?? false }
    var number: Double? { (raw(kAXValueAttribute) as? NSNumber)?.doubleValue }
    var value: String {
        if let s = raw(kAXValueAttribute) as? String { return s }
        return (raw(kAXValueAttribute) as? NSNumber)?.stringValue ?? ""
    }
    var frame: CGRect {
        var p = CGPoint.zero, s = CGSize.zero
        if let v = raw(kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if let v = raw(kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &s) }
        return CGRect(origin: p, size: s)
    }
    var actions: [String] {
        var a: CFArray?
        return AXUIElementCopyActionNames(e, &a) == .success ? a as? [String] ?? [] : []
    }

    @discardableResult func perform(_ action: String) -> AXError { AXUIElementPerformAction(e, action as CFString) }
    @discardableResult func set(_ key: String, _ v: CFTypeRef) -> AXError { AXUIElementSetAttributeValue(e, key as CFString, v) }

    // Depth-first search, in the order the controls appear.
    func all(_ match: (UI) -> Bool, depth: Int = 25) -> [UI] {
        var found = match(self) ? [self] : []
        if depth > 0 { for c in children { found += c.all(match, depth: depth - 1) } }
        return found
    }
    func first(_ match: (UI) -> Bool, depth: Int = 25) -> UI? {
        if match(self) { return self }
        if depth > 0 { for c in children { if let f = c.first(match, depth: depth - 1) { return f } } }
        return nil
    }
    func dump(_ indent: String = "", depth: Int = 25) {
        let f = frame
        var s = indent + role
        if !subrole.isEmpty { s += "/" + subrole }
        for (k, v) in [("title", title), ("about", about), ("id", id), ("value", String(value.prefix(80)))] where !v.isEmpty { s += " \(k)=\"\(v)\"" }
        s += " [\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))]" + (raw(kAXEnabledAttribute) as? Bool == false ? " disabled" : "")
        line(s)
        if depth > 0 { for c in children { c.dump(indent + " ", depth: depth - 1) } }
    }
}

func requireAccess() throws {
    if AXIsProcessTrusted() { return }
    throw Err("Accessibility permission missing: allow the app that runs iedt (Terminal, or the app hosting it) in System Settings > Privacy & Security > Accessibility, then run again")
}
