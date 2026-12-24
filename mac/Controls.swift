import AppKit
import ApplicationServices

// Operates the controls of Sony Edit 4.1.00 for macOS with a Chinese interface, always in the background.
//
// Only panels, pop-ups and menus are used. macOS keeps the buttons of a file dialog disabled unless Edit is the front
// app, so nothing here opens one: settings travel inside the ARW working copy (Tags.swift) and pictures leave through
// Edit's registered programs (Handover in Edit.swift).
final class Edit {
    private let session: EditSession, file: String
    private var pid: pid_t { session.pid }
    private var ui: UI { UI.app(pid) }
    private var document: String { name(file) }
    private var hasCreativeLook = false
    static var stayBehind: (() -> Void)?  // called by every wait, see EditSession

    init(_ s: EditSession, _ file: String) { session = s; self.file = file }

    func open() throws {
        try session.open(file)
        _ = try wait("load " + document) { hasDocument ? true : nil }
        _ = try menu(Edit.closeFile)
    }

    // MARK: Finding and pressing

    private static let saveFile = ["文件", "保存"], closeFile = ["文件", "关闭"], crop = ["编辑", "修剪和倾斜纠正..."], cropTitle = "修剪和倾斜纠正"

    private var main: UI? { ui.windows.first { $0.title == "Edit" && $0.children.contains { $0.role == kAXSplitGroupRole } } }
    private var hasDocument: Bool { main?.first { $0.role == kAXStaticTextRole && $0.value == document } != nil }
    private func menu(_ path: [String]) throws -> UI {
        var at = ui.element(kAXMenuBarAttribute)
        for p in path { at = at?.children.flatMap { $0.role == kAXMenuRole ? $0.children : [$0] }.first { $0.title == p } }
        guard let at else { throw Err("Unsupported Edit menu: " + path.joined(separator: " > ") + " not found. This version needs Edit with a Chinese interface") }
        return at
    }
    private func choose(_ path: [String]) throws {
        let item = try wait("menu " + path.last!, 10) { () -> UI? in let m = try menu(path); return m.enabled ? m : nil }
        try check(item.perform(kAXPressAction) == .success, "Menu refused: " + path.last!)
    }
    private func controls(_ role: String) throws -> [UI] {
        try wait("Edit window", 5, every: 60_000) { main }.all { $0.role == role }
    }
    // The items of a pop-up exist only while it is open.
    private func popup(_ p: UI, _ use: ([UI]) throws -> UI?) throws {
        try check(p.perform(kAXPressAction) == .success, "Pop-up refused to open")
        let m = try wait("pop-up list", 4, every: 40_000) { p.children.first { $0.role == kAXMenuRole && !$0.children.isEmpty } }
        do {
            if let item = try use(m.children) { try check(item.perform(kAXPressAction) == .success, "Option refused: " + item.title) } else { m.perform(kAXCancelAction) }
        } catch { m.perform(kAXCancelAction); throw error }
        usleep(150_000)
    }
    private func select(_ p: UI, _ what: String, _ match: (String) -> Bool) throws {
        if match(p.value) { return }
        try popup(p) { items in
            guard let i = items.first(where: { match($0.title) && $0.enabled }) else { throw Err("Unexpected options for \(what): " + items.map(\.title).joined(separator: ", ")) }
            return i
        }
        _ = try wait("select " + what, 5) { match(p.value) ? true : nil }
    }
    private func turnOn(_ button: UI, _ what: String) throws {
        if button.number == 1 { return }
        try check(button.enabled, "Control unavailable: " + what)
        button.perform(kAXPressAction)
        _ = try wait("switch " + what, 6) { button.number == 1 ? true : nil }
    }

    // MARK: RAW settings

    func adjustRaw(_ task: EditTask) throws -> (J, Bool) {
        let settings = expected.contains { !geometry.contains($0.key) } || !nr.isEmpty || !curves.isEmpty || template != nil
        let changed = settings || !expected.isEmpty
        if task.output != nil && !task.xml && !changed { return (.null, false) }
        let (skipped, base) = try startingPoint(task)
        let goal = settings ? try requested(base, skipLook: skipped) : base
        if changed {
            try closeDocument()
            try ArwSettings.write(goal, to: file)
            try open()
            // Manual noise reduction with centred sliders looks like automatic in the file, so set the mode here.
            if let mode = goal.raw["NrOption"], (0...2).contains(mode) { try turnOn(try switches()[9 + mode], "noise reduction") }
        }
        var mismatch: Error = Err("Sony settings could not be read")
        let shown = try? wait("settings to appear", 8) { () -> Bool? in
            do { try verify(Params(raw: panel()), against: goal, curves: false); return true } catch let e { mismatch = e; return nil }
        }
        if shown == nil { throw mismatch }
        // An export proves rotation and crop by the size and orientation of the picture. Tilt shows only in the crop window.
        if expected["tilt"] != nil || (task.output == nil && option("crop-width") > 0) { try checkGeometry() }
        // The curves are a drawing in the panel. Reading them back needs Edit to save the photo, which takes 4 to 10 s,
        // so exports do it only on request. read and preset always do.
        var curvesRead = !settings || (curves.isEmpty && template == nil)
        if !curvesRead && (task.output == nil || task.xml || truthy("IEDT_VERIFY")) {
            try verify(try savedSettings(), against: goal, curves: true)
            curvesRead = true
        }
        if task.xml, let output = task.output { try createNew(output, settingsXml(goal, creativeLook: hasCreativeLook)) }
        return (try settingsReport(goal, curvesRead: curvesRead), skipped)
    }

    // The photo's own settings, and whether a batch goes on without the look because the camera has only Creative Style names.
    private func startingPoint(_ task: EditTask) throws -> (Bool, Params) {
        // Edit fills its panels a moment after the photo appears.
        waitQuiet(8)
        let list = try controls(kAXPopUpButtonRole)
        try check(list.count == 3, "Unsupported Edit panel: \(list.count) pop-ups")
        var options: [String] = [], skipped = false
        try popup(list[1]) { options = $0.map(\.title); return nil }
        hasCreativeLook = options.contains { o in looks.keys.contains { o.hasPrefix($0 + " ") } }
        if let look, !options.contains(where: { $0.hasPrefix(look + " ") }) {
            guard task.lookOptional && !hasCreativeLook && !options.isEmpty else { throw Err("Look unavailable on this RAW: \(look) options=" + J(options).text) }
            note("iedt-look-skip " + J.object([("look", J(look)), ("reason", "no Creative Look on this body"), ("options", J(options))]).text)
            skipped = true
        }
        if let saved = try ArwSettings.read(file) { return (skipped, saved) }
        var base = ArwSettings.defaults
        base.raw["EffectMode"] = hasCreativeLook ? 2 : 0
        base.raw.merge(try panel()) { $1 }
        return (skipped, base)
    }

    // Titled switches of the settings panel in order; the panels without a title are only fold buttons.
    private func switches() throws -> [UI] {
        let list = try controls(kAXCheckBoxRole).filter { !$0.title.isEmpty }
        let titles = ["色温", "指定灰点", "照相机设置", "预设", "手动", "自动", "关", "高级", "标准", "关", "自动", "手动", "开", "关", "开", "关"]
        try check(list.prefix(titles.count).map(\.title) == titles, "Unsupported Edit panel: " + list.map(\.title).joined(separator: ","))
        return list
    }
    // What the panel shows, as Sony's raw values. Leaves out what has no plain reading there.
    private func panel() throws -> [String: Int] {
        let sliders = try controls(kAXSliderRole), on = try switches().map { $0.number == 1 }, look = try controls(kAXPopUpButtonRole)
        let kelvin = try controls(kAXTextFieldRole).map(\.value).filter { $0.hasSuffix("K") }.compactMap { Int($0.dropLast()) == nil ? nil : ($0, Int($0.dropLast())!) }
        try check(sliders.count == 25 && look.count == 3 && kelvin.count == 2, "Unsupported Edit panel: \(sliders.count) sliders")
        var p: [String: Int] = [:]
        let names = ["Exposure", nil, nil, "ColorRendering", "Contrast", "WhiteLevel", "BlackLevel", "HighlightLevel", "ShadowLevel", "Fade", "DROAnkle", "Hue", "Saturation",
                     "CentralRadius", "CentralStrength", "PeripheralStrength", "ApConGain", "OverShoot", "UnderShoot", "Threshold", "Fineness", "Clarity", "nrGain", "nrChroma", "nrEdge"]
        for (key, s) in zip(names, sliders) { if let key { p[key] = Int((s.number ?? -999).rounded()) } }
        for k in ["nrGain", "nrChroma", "nrEdge"] { p[k] = 2 * (p[k]! - 50) }
        for (shown, value) in kelvin { p[shown.hasPrefix("+") || shown.hasPrefix("-") ? "TemperatureAdjust" : "ColorTemperature"] = value }
        if on[2] { p["WhiteBalanceMode"] = 1 } else if on[0] { p["WhiteBalanceMode"] = 2 } else if on[3] && look[0].value == "自动" { p["WhiteBalanceMode"] = 13 }
        p["enableDRO"] = on[4] ? 2 : on[5] ? 1 : 0
        p["NrOption"] = on[11] ? 2 : on[10] ? 1 : 0
        p["DistortionCorrection"] = on[12] ? 1 : 2
        p["ColorAberrationCorrection"] = on[14] ? 1 : 2
        if look[1].value == "照相机设置" { p["ColorModeByNum"] = 1 } else if let code = looks.first(where: { look[1].value.hasPrefix($0.key + " ") }) { p["ColorModeByNum"] = code.value }
        return p
    }
    // Lets Edit write its settings into the working copy and reads them from there.
    private func savedSettings() throws -> Params {
        // Edit saves only a changed photo: switch a lens correction and switch it back.
        let s = try switches(), first = s[14].number == 1 ? 14 : 15
        try turnOn(s[29 - first], "lens correction"); waitQuiet(8)
        try turnOn(s[first], "lens correction"); waitQuiet(8)
        try saveCopy()
        guard var p = try ArwSettings.read(file) else { throw Err("Edit saved no settings") }
        p.raw["NrOption"] = nil  // not in the file; the panel has been checked for it
        return p
    }

    // MARK: Rotation, crop and tilt

    // Sets rotation, tilt and crop of a JPEG with Edit's own commands; a RAW gets them with its settings (Tags.swift).
    // Edit crashes when it has to change the preview while it is still rendering one, hence the pause after every step.
    private func adjustGeometry() throws {
        let angle = option("rotate"), size = [option("crop-width"), option("crop-height")], tilt = expected["tilt"]
        for _ in 0..<(angle == 270 ? 1 : angle / 90) {
            try choose(["编辑", angle == 270 ? "逆时针旋转" : "顺时针旋转"])
            waitQuiet(12)
        }
        if size[0] == 0 && tilt == nil { return }
        try cropWindow { w, tiltField, boxes in
            if let tilt { try enter(tiltField(), String(format: "%.1f", Double(tilt) / 10)) { [self] in tenths($0) == tilt }; waitQuiet(12) }
            if size[0] > 0 {
                guard let ratio = w.first({ $0.role == kAXPopUpButtonRole }) else { throw Err("Crop controls not found") }
                try select(ratio, "aspect ratio") { $0 == "自定义" }
                // Edit computes a default frame for the new ratio and would overwrite sizes entered before that.
                waitQuiet(12)
                for (i, n) in size.enumerated() { try enter(boxes()[i], String(n)) { Int($0) == n }; waitQuiet(12) }
            }
        }
        try checkGeometry()
    }
    // A newly opened crop window shows what Edit has really taken.
    private func checkGeometry() throws {
        let size = [option("crop-width"), option("crop-height")]
        try cropWindow { _, tiltField, boxes in
            if let tilt = expected["tilt"] { let v = try tiltField().value; try check(tenths(v) == tilt, "Tilt rejected: \(v)") }
            if size[0] > 0 { let v = try boxes().map(\.value); try check(v == size.map(String.init), "Crop size rejected: \(v.joined(separator: "x"))") }
        }
    }
    private func tenths(_ s: String) -> Int? { Double(s).map { Int(($0 * 10).rounded()) } }
    private var cropPanel: UI? { ui.windows.first { $0.title == Edit.cropTitle } }
    private func cropWindow(_ use: (_ window: UI, _ tilt: () throws -> UI, _ sizes: () throws -> [UI]) throws -> Void) throws {
        try choose(Edit.crop)
        let w = try wait("crop window", 15) { cropPanel?.first({ $0.role == kAXSliderRole })?.enabled == true ? cropPanel : nil }
        waitQuiet(8)
        // Edit rebuilds parts of this window while it computes, so controls are looked up again for every use.
        try use(w, { try wait("tilt control", 6) { [self] in
            guard let w = cropPanel, let slider = w.first({ $0.role == kAXSliderRole }) else { return nil }
            return w.all { $0.role == kAXTextFieldRole }.min { abs($0.frame.midY - slider.frame.midY) < abs($1.frame.midY - slider.frame.midY) }
        } }, { try wait("crop size fields", 6) { [self] in
            guard let w = cropPanel, let label = w.first({ $0.value == "影像尺寸" }), let end = w.first({ $0.value.hasPrefix("倾斜纠正") }) else { return nil }
            let boxes = w.all { $0.role == kAXTextFieldRole && $0.frame.minY > label.frame.minY && $0.frame.minY < end.frame.minY }.sorted { $0.frame.minX < $1.frame.minX }
            return boxes.count == 2 ? boxes : nil
        } })
        w.first { $0.role == kAXButtonRole && $0.title == "关闭" }?.perform(kAXPressAction)
        _ = try wait("close crop window", 10) { () -> Bool? in wakeEdit(pid); return ui.windows.contains { $0.title == Edit.cropTitle } ? nil : true }
        waitQuiet(8)
    }
    private func enter(_ f: UI, _ text: String, _ ok: @escaping (String) -> Bool) throws {
        f.set(kAXFocusedAttribute, kCFBooleanTrue)
        f.set(kAXValueAttribute, text as CFString)
        f.perform(kAXConfirmAction)
        _ = try wait("enter " + text, 5) { ok(f.value) ? true : nil }
    }

    // MARK: JPEG input

    // Edit offers only vignetting, rotation, crop, tilt, clipping warnings and tone curves for JPEG. The curve is a
    // drawing the Accessibility API cannot read or set, so validateJpeg refuses curves on macOS.
    func adjustJpeg() throws -> J {
        try dismissNotice()
        let sliders = try wait("vignetting sliders", 10) { () -> [UI]? in let s = try controls(kAXSliderRole).filter(\.enabled); return s.count == 3 ? s : nil }
        let fields = try controls(kAXTextFieldRole)
        for (key, slider) in zip(jpegKeys, sliders) {
            guard let value = expected[key], slider.number != Double(value) else { continue }
            // Typing into the field beside the slider moves the slider only if Edit has taken the value.
            guard let f = fields.first(where: { $0.enabled && abs($0.frame.midY - slider.frame.midY) < 8 && $0.frame.minX > slider.frame.maxX }) else { throw Err("Vignetting field not found") }
            try enter(f, String(value)) { _ in slider.number == Double(value) }
        }
        let raw = Dictionary(uniqueKeysWithValues: zip(jpegKeys, sliders.map { Int($0.number ?? -1) }))
        for key in jpegKeys { try check(expected[key] == nil || expected[key] == raw[key], "JPEG slider mismatch " + key) }
        waitQuiet()
        try adjustGeometry()
        let shown = try showWarnings()
        return ["source": "JPEG", "raw": J(raw), "rotation": J(option("rotate")), "tiltTenths": J(option("tilt")), "width": J(option("crop-width")), "height": J(option("crop-height")),
                "display": ["highlights": J(shown[0]), "shadows": J(shown[1]), "gamut": J(shown[2])]]
    }
    // Edit lists the JPEG limits in a notice after loading, unless the user has turned the notice off.
    private func dismissNotice() throws {
        let notice = { self.ui.windows.first { $0.subrole == kAXDialogSubrole && $0.first { $0.value.contains("仅以下功能可用于") } != nil } }
        guard let w = try? wait("notice", 4, { notice() }) else { return }
        w.first { $0.role == kAXButtonRole && $0.title == "确定" }?.perform(kAXPressAction)
        _ = try wait("close JPEG notice", 8) { notice() == nil ? true : nil }
    }
    // Clipping warnings are shown for five seconds and then put back. They never reach the saved picture.
    private func showWarnings() throws -> [Int] {
        let boxes = try ["显示被修剪的高光", "显示被修剪的阴影", "显示超出光谱之外的颜色"].map { title -> UI in
            guard let b = try controls(kAXCheckBoxRole).first(where: { $0.title == title }) else { throw Err("Display switch not found: " + title) }
            return b
        }
        let read = { boxes.map { Int($0.number ?? -1) } }, before = read()
        let wanted = zip(displays, before).map { expected[$0] ?? $1 }
        func set(_ to: [Int]) throws {
            for (b, v) in zip(boxes, to) where b.number != Double(v) { b.perform(kAXPressAction) }
            _ = try wait("display switches", 5) { read() == to ? true : nil }
        }
        if !displays.contains(where: { expected[$0] != nil }) { return before }
        do { try set(wanted); sleep(5) } catch { try? set(before); throw error }
        try set(before)
        return wanted
    }

    // MARK: Exporting the picture

    func export(tif: Bool) throws -> String {
        waitQuiet()
        try choose(["工具", "将数据发送至 " + Handover.title(tif: tif)])
        // Edit names the picture after the photo and puts it in its export folder.
        let made = join(session.dir, stem(file) + (tif ? ".TIF" : ".JPG"))
        var last: Stamp?
        _ = try wait("render", 180, every: 150_000) { () -> Bool? in
            try check(session.alive, "Edit exited during render")
            wakeEdit(pid)
            guard let s = stamp(made), s.bytes > 1024, !busy, !holdsOpen(pid, made) else { last = nil; return nil }
            defer { last = s }
            return s == last ? true : nil
        }
        return made
    }
    // JPEG photos: Edit would hand over the original file, without the changes. Its Save command writes them into the
    // working copy instead, which then is the picture. Without changes the copy stays as it is.
    func saveJpeg() throws -> String {
        waitQuiet()
        if try menu(Edit.saveFile).enabled { try saveCopy() }
        return file
    }
    private func saveCopy() throws {
        let before = stamp(file)
        try choose(Edit.saveFile)
        var last: Stamp?
        _ = try wait("save", 90) { () -> Bool? in
            try check(session.alive, "Edit exited while saving")
            wakeEdit(pid)
            if let w = ui.windows.first(where: { $0.subrole == kAXDialogSubrole && $0.title != "保存图像" && $0.first { $0.role == kAXButtonRole && $0.title == "是" && $0.enabled } != nil }) {
                throw Err("Edit asks a question while saving: " + w.all { $0.role == kAXStaticTextRole }.map(\.value).joined(separator: " "))
            }
            guard let s = stamp(file), s != before, !busy, !holdsOpen(pid, file) else { last = nil; return nil }
            defer { last = s }
            return s == last ? true : nil
        }
    }
    // The progress window of a save or export.
    private var busy: Bool { ui.windows.contains { $0.title == "保存图像" } }

    // MARK: Waiting and closing

    // Waits until Edit's CPU use has been near zero for 0.8 s, which means the preview is finished.
    private func waitQuiet(_ limit: Double = 15) {
        let clock = Clock()
        var window: [Double] = [], last = cpuMs(pid)
        while clock.seconds < limit {
            usleep(100_000)
            Edit.stayBehind?()
            let now = cpuMs(pid)
            window.append(now - last); last = now
            if window.count > 8 { window.removeFirst() }
            if window.count == 8 && window.reduce(0, +) < 30 { break }
        }
        if timing || clock.seconds >= limit { note("iedt-quiet " + J.object([("quiet", J(clock.seconds < limit)), ("waitedMs", J(Int(clock.ms)))]).text) }
    }
    // Closes the working copy without saving changes into it.
    func closeDocument() throws {
        try choose(Edit.closeFile)
        _ = try wait("close document", 15, every: 60_000) { () -> Bool? in
            wakeEdit(pid)
            for w in ui.windows where w.subrole == kAXDialogSubrole && w.first({ $0.value.contains("是否要保存对") }) != nil {
                w.first { $0.role == kAXButtonRole && ["否", "不保存"].contains($0.title) }?.perform(kAXPressAction)
            }
            return hasDocument ? nil : true
        }
    }
    func close() throws { if session.alive && hasDocument { try closeDocument() } }
}

// In the background Edit's progress windows stay until its next event, because no mouse or key event arrives there.
// This sends Edit, and only Edit, a mouse-moved event outside every window. The real pointer does not move.
func wakeEdit(_ pid: pid_t) {
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: -10, y: -10), mouseButton: .left)?.postToPid(pid)
}

private func cpuMs(_ pid: pid_t) -> Double {
    var r = rusage_info_v2(), t = mach_timebase_info()
    mach_timebase_info(&t)
    let ok = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) } }
    return ok == 0 ? Double(r.ri_user_time + r.ri_system_time) * Double(t.numer) / Double(t.denom) / 1e6 : 0
}
// True while the process still has the file open, so a picture is not taken before Edit has finished writing it.
private func holdsOpen(_ pid: pid_t, _ path: String) -> Bool {
    var target = stat()
    guard stat(path, &target) == 0 else { return false }
    let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard size > 0 else { return false }
    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 16)
    let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.stride))
    for f in fds.prefix(max(0, Int(used)) / MemoryLayout<proc_fdinfo>.stride) where f.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
        var v = vnode_fdinfo()
        if proc_pidfdinfo(pid, f.proc_fd, PROC_PIDFDVNODEINFO, &v, Int32(MemoryLayout<vnode_fdinfo>.size)) > 0,
           v.pvi.vi_stat.vst_ino == target.st_ino, v.pvi.vi_stat.vst_dev == UInt32(bitPattern: target.st_dev) { return true }
    }
    return false
}
