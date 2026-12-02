// VNC Launcher — a menu-bar front end for TigerVNC's vncviewer.
//
// Bookmarks are plain TigerVNC config files in ~/.config/tigervnc/bookmarks/
// (open them with vncviewer directly if you like). Passwords live in the
// macOS Keychain and are handed to vncviewer via the VNC_PASSWORD env var.

import AppKit
import Security
import ServiceManagement

// MARK: - Paths & constants

let bookmarksDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/tigervnc/bookmarks", isDirectory: true)
let keychainService = "VNC Launcher"
let configHeader = "TigerVNC Configuration file Version 1.0"
let viaPrefix = "# Launcher-Via="
let userPrefix = "# Launcher-User="

// MARK: - Viewer location

let viewerPathKey = "ViewerPath"

/// The viewer picked in the Viewer menu, or nil for automatic.
var customViewer: String? {
    get { UserDefaults.standard.string(forKey: viewerPathKey) }
    set { UserDefaults.standard.set(newValue, forKey: viewerPathKey) }
}

/// Every vncviewer found in the usual places, in order of preference.
func viewerCandidates() -> [String] {
    var candidates = ["/opt/homebrew/bin/vncviewer", "/usr/local/bin/vncviewer"]
    for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
        if let apps = try? FileManager.default.contentsOfDirectory(atPath: dir) {
            for app in apps.sorted() where app.lowercased().hasPrefix("tigervnc") && app.hasSuffix(".app") {
                if let exe = Bundle(path: "\(dir)/\(app)")?.executablePath { candidates.append(exe) }
            }
        }
    }
    return candidates.filter { FileManager.default.isExecutableFile(atPath: $0) }
}

func findViewer() -> String? {
    if let env = ProcessInfo.processInfo.environment["VNC_LAUNCHER_VIEWER"] { return env }
    if let custom = customViewer, FileManager.default.isExecutableFile(atPath: custom) { return custom }
    return viewerCandidates().first
}

/// A viewer inside an .app can't run from the hidden helper, so its sessions get their own Dock icons.
func canCombine(_ viewer: String) -> Bool { !viewer.contains(".app/") }

/// Runs `viewer -h` and returns its version line (e.g. "TigerVNC v1.16.2"), or nil if it isn't TigerVNC.
func viewerVersion(_ viewer: String) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: viewer)
    p.arguments = ["-h"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    guard (try? p.run()) != nil else { return nil }
    // Don't hang on something that isn't vncviewer.
    let deadline = Date().addingTimeInterval(3)
    while p.isRunning && Date() < deadline { usleep(20_000) }
    if p.isRunning { p.terminate(); return nil }
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .first { $0.hasPrefix("TigerVNC") && $0.contains(" v") }
}

func abbreviate(_ path: String) -> String {
    let home = NSHomeDirectory()
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}

// MARK: - Hidden helper bundle
//
// A bare vncviewer binary turns itself into a regular app with its own Dock icon.
// Running a copy of it from inside a bundle marked LSUIElement keeps it out of the
// Dock (and ⌘-Tab), so VNC Launcher's own Dock icon can stand in for all sessions.

let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("VNC Launcher", isDirectory: true)

/// Bundle-safe id for a session name: readable part plus a hash so different names never collide.
func sessionID(_ name: String) -> String {
    var h: UInt32 = 2166136261
    for b in name.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
    let readable = String(name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }.prefix(40))
    return "\(readable)-\(String(h, radix: 16))"
}

/// Each session gets its own helper bundle (own bundle id), so Launch Services can bring
/// exactly that session's window to the front — even when VNC Launcher isn't the active app.
func hiddenViewer(for viewer: String, session: String) -> String? {
    // A viewer inside a TigerVNC .app loads frameworks relative to that bundle; leave it alone.
    guard canCombine(viewer) else { return nil }
    let fm = FileManager.default
    let src = URL(fileURLWithPath: viewer).resolvingSymlinksInPath()
    let id = sessionID(session)
    let sessionsDir = supportDir.appendingPathComponent("Sessions", isDirectory: true)
    let app = sessionsDir.appendingPathComponent("\(id).app")
    let exe = app.appendingPathComponent("Contents/MacOS/vncviewer")
    let stamp = sessionsDir.appendingPathComponent("\(id).stamp")
    let attrs = try? fm.attributesOfItem(atPath: src.path)
    let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    let want = "\(src.path)|\(attrs?[.size] ?? 0)|\(mtime)"

    // Re-copy only when the source binary changed (e.g. after a Homebrew upgrade).
    if fm.isExecutableFile(atPath: exe.path),
       (try? String(contentsOf: stamp, encoding: .utf8)) == want { return exe.path }
    do {
        try? fm.removeItem(at: app)
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: src, to: exe)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "local.vnclauncher.session.\(id)",
            "CFBundleName": "VNC – \(session)",
            "CFBundleExecutable": "vncviewer",
            "CFBundlePackageType": "APPL",
            "LSUIElement": true,
            "NSHighResolutionCapable": true,
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let cs = Process()
        cs.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        cs.arguments = ["--force", "--sign", "-", app.path]
        cs.standardOutput = FileHandle.nullDevice
        cs.standardError = FileHandle.nullDevice
        try cs.run()
        cs.waitUntilExit()
        guard cs.terminationStatus == 0 else { return nil }
        try want.write(to: stamp, atomically: true, encoding: .utf8)
        return exe.path
    } catch {
        return nil
    }
}

// MARK: - Icon

func makeAppIcon(size: CGFloat = 512) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
        let box = r.insetBy(dx: size * 0.1, dy: size * 0.1)
        let shape = NSBezierPath(roundedRect: box, xRadius: size * 0.18, yRadius: size * 0.18)
        NSGradient(starting: NSColor(srgbRed: 0.25, green: 0.52, blue: 0.92, alpha: 1),
                   ending: NSColor(srgbRed: 0.10, green: 0.27, blue: 0.62, alpha: 1))?
            .draw(in: shape, angle: -90)
        let config = NSImage.SymbolConfiguration(pointSize: size * 0.36, weight: .medium)
            .applying(.init(paletteColors: [.white]))
        if let sym = NSImage(systemSymbolName: "display.2", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let s = sym.size
            sym.draw(in: NSRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2,
                                width: s.width, height: s.height))
        }
        return true
    }
}

/// Writes an .iconset folder (used by build.sh to make the bundle's .icns).
func exportIconset(to dir: String) {
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = CGFloat(base * scale)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            makeAppIcon(size: px).draw(in: NSRect(x: 0, y: 0, width: px, height: px))
            NSGraphicsContext.restoreGraphicsState()
            let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
    }
}

// MARK: - Keychain

enum Keychain {
    static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: account]
    }

    static func get(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ account: String, _ password: String) {
        delete(account)
        guard !password.isEmpty else { return }
        var q = query(account)
        q[kSecValueData as String] = Data(password.utf8)
        q[kSecAttrLabel as String] = "VNC Launcher: \(account)"
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

// MARK: - Bookmark model

struct Bookmark {
    var name: String
    var server: String = ""
    var via: String = ""          // optional SSH gateway (vncviewer -via)
    var user: String = ""         // optional username (VNC_USERNAME)
    var otherSettings: String = "" // any other TigerVNC Key=Value lines, kept verbatim

    var fileURL: URL { bookmarksDir.appendingPathComponent("\(name).tigervnc") }

    static func load(_ url: URL) -> Bookmark? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var b = Bookmark(name: url.deletingPathExtension().lastPathComponent)
        var others: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line == configHeader { continue }
            if line.hasPrefix(viaPrefix) { b.via = String(line.dropFirst(viaPrefix.count)); continue }
            if line.hasPrefix(userPrefix) { b.user = String(line.dropFirst(userPrefix.count)); continue }
            if line.lowercased().hasPrefix("servername=") {
                b.server = String(line.dropFirst("servername=".count)); continue
            }
            others.append(line)
        }
        b.otherSettings = others.joined(separator: "\n")
        return b
    }

    func save() throws {
        try FileManager.default.createDirectory(at: bookmarksDir, withIntermediateDirectories: true)
        var lines = [configHeader, ""]
        if !via.isEmpty { lines.append(viaPrefix + via) }
        if !user.isEmpty { lines.append(userPrefix + user) }
        lines.append("ServerName=\(server)")
        let extra = otherSettings.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { lines.append(extra) }
        try (lines.joined(separator: "\n") + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
    }

    static func all() -> [Bookmark] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: bookmarksDir, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "tigervnc" }
            .compactMap(load)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Edit dialog

final class BookmarkForm {
    let name = NSTextField()
    let server = NSTextField()
    let via = NSTextField()
    let user = NSTextField()
    let password = NSSecureTextField()
    let other = NSTextView()
    let forget = NSButton(checkboxWithTitle: "Forget saved password", target: nil, action: nil)

    enum Result {
        /// password: nil = keep as is, "" = remove, otherwise the new password
        case save(Bookmark, password: String?)
        case delete
        case cancel
    }

    func run(title: String, bookmark: Bookmark?, hasPassword: Bool) -> Result {
        let b = bookmark ?? Bookmark(name: "")
        name.stringValue = b.name
        server.stringValue = b.server
        via.stringValue = b.via
        user.stringValue = b.user
        other.string = b.otherSettings
        name.placeholderString = "Build server"
        server.placeholderString = "host:display  e.g. build01:1 or localhost:5905"
        via.placeholderString = "optional, e.g. me@gateway.example.com"
        user.placeholderString = "only for Plain / VeNCrypt auth"
        password.placeholderString = hasPassword ? "•••••• (saved — leave empty to keep)" : "saved in Keychain"
        for f in [name, server, via, user, password] as [NSTextField] {
            f.widthAnchor.constraint(equalToConstant: 340).isActive = true
        }

        other.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        other.isAutomaticQuoteSubstitutionEnabled = false
        other.isAutomaticDashSubstitutionEnabled = false
        other.isAutomaticTextReplacementEnabled = false
        let scroll = NSScrollView()
        scroll.documentView = other
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        other.autoresizingMask = [.width]
        other.isVerticallyResizable = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalToConstant: 340).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 90).isActive = true

        func label(_ s: String) -> NSTextField {
            let l = NSTextField(labelWithString: s); l.alignment = .right; return l
        }
        let hint = NSTextField(labelWithString:
            "One Key=Value per line, e.g. FullScreen=1, QualityLevel=8, RemoteResize=1")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor

        let grid = NSGridView(views: [
            [label("Name:"), name],
            [label("Server:"), server],
            [label("SSH via:"), via],
            [label("Username:"), user],
            [label("Password:"), password],
            [NSGridCell.emptyContentView, forget],
            [label("Other settings:"), scroll],
            [NSGridCell.emptyContentView, hint],
        ])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.row(at: 6).yPlacement = .top
        forget.state = .off
        grid.row(at: 5).isHidden = !hasPassword
        grid.frame.size = grid.fittingSize

        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = title
        alert.accessoryView = grid
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        if bookmark != nil {
            let del = alert.addButton(withTitle: "Delete…")
            del.hasDestructiveAction = true
        }
        alert.window.initialFirstResponder = bookmark == nil ? name : server
        NSApp.activate(ignoringOtherApps: true)

        while true {
            switch alert.runModal() {
            case .alertFirstButtonReturn: break
            case .alertThirdButtonReturn: return .delete
            default: return .cancel
            }
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            let s = server.stringValue.trimmingCharacters(in: .whitespaces)
            if n.isEmpty || s.isEmpty || n.contains("/") || n.hasPrefix(".") {
                showError("Name and Server are required (name may not contain “/” or start with “.”).")
                continue
            }
            var out = b
            out.name = n
            out.server = s
            out.via = via.stringValue.trimmingCharacters(in: .whitespaces)
            out.user = user.stringValue.trimmingCharacters(in: .whitespaces)
            out.otherSettings = other.string
            let pw = password.stringValue
            return .save(out, password: !pw.isEmpty ? pw : forget.state == .on ? "" : nil)
        }
    }
}

func showError(_ text: String, info: String = "") {
    let a = NSAlert()
    a.alertStyle = .warning
    a.messageText = text
    a.informativeText = info
    NSApp.activate(ignoringOtherApps: true)
    a.runModal()
}

// MARK: - Sessions

final class Session {
    var name: String
    let server: String
    let process: Process
    let started = Date()
    var stoppedByUser = false
    init(name: String, server: String, process: Process) {
        self.name = name; self.server = server; self.process = process
    }
    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: process.processIdentifier) }

    func bringToFront() {
        guard let app, process.isRunning else { return }
        app.unhide()
        // Hidden per-session helper: ask Launch Services to activate it. Unlike
        // NSRunningApplication.activate, this also works when VNC Launcher isn't the
        // active app (e.g. when picked from the Dock menu).
        if let url = app.bundleURL, url.path.hasPrefix(supportDir.path) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            cfg.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            return
        }
        if #available(macOS 14, *) {
            NSApp.yieldActivation(to: app)
            app.activate(from: .current, options: [.activateAllWindows])
        } else {
            app.activate(options: [.activateAllWindows])
        }
    }
}

let combineKey = "CombineSessionsInDock"
var combineInDock: Bool {
    get { UserDefaults.standard.object(forKey: combineKey) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: combineKey) }
}

// MARK: - Overview window

final class OverviewController: NSObject, NSWindowDelegate {
    weak var delegate: AppDelegate?
    var window: NSWindow?
    let stack = NSStackView()
    var timer: Timer?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 360),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "VNC Sessions"
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.minSize = NSSize(width: 380, height: 200)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
            let clip = FlippedView()
            clip.translatesAutoresizingMaskIntoConstraints = false
            clip.addSubview(stack)
            stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: clip.topAnchor),
                stack.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            ])
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            scroll.documentView = clip
            NSLayoutConstraint.activate([
                clip.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                clip.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                clip.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            ])
            w.contentView = scroll
            w.center()
            w.setFrameAutosaveName("VNCSessionsOverview")
            window = w
        }
        refresh()
        // Keep the “connected for” times current while the window is open.
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) { timer?.invalidate(); timer = nil }

    func refresh() {
        guard let window, let delegate else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let sessions = delegate.openSessions

        stack.addArrangedSubview(header("Open Sessions"))
        if sessions.isEmpty {
            stack.addArrangedSubview(note("No open sessions."))
        }
        for s in sessions {
            stack.addArrangedSubview(row(
                symbol: "circle.fill", tint: .systemGreen, title: s.name,
                detail: "\(s.server) · \(age(s.started))",
                buttons: [("Show", #selector(AppDelegate.showSession(_:)))]
                    + (s.name.hasPrefix("quick:") ? [] : [("Edit…", #selector(AppDelegate.edit(_:)))])
                    + [("Disconnect", #selector(AppDelegate.disconnectSession(_:)))],
                key: s.name))
        }

        let open = Set(sessions.map(\.name))
        let rest = Bookmark.all().filter { !open.contains($0.name) }
        stack.addArrangedSubview(spacer(10))
        stack.addArrangedSubview(header("Connections"))
        if rest.isEmpty {
            stack.addArrangedSubview(note(open.isEmpty ? "No saved connections yet." : "All saved connections are open."))
        }
        for b in rest {
            stack.addArrangedSubview(row(
                symbol: "circle", tint: .tertiaryLabelColor, title: b.name,
                detail: b.via.isEmpty ? b.server : "\(b.server) via \(b.via)",
                buttons: [("Connect", #selector(AppDelegate.connect(_:))),
                          ("Edit…", #selector(AppDelegate.edit(_:)))], key: b.name))
        }
        stack.addArrangedSubview(spacer(10))
        let bar = NSStackView(views: [
            button("New Connection…", #selector(AppDelegate.newBookmark), nil),
            button("Quick Connect…", #selector(AppDelegate.quickConnect), nil),
        ])
        stack.addArrangedSubview(bar)
        // Stretch rows to the full width (constraints need the rows to be in the stack first).
        for v in stack.arrangedSubviews where v is NSStackView {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }
        window.title = sessions.isEmpty ? "VNC Sessions" : "VNC Sessions (\(sessions.count) open)"
    }

    func age(_ d: Date) -> String {
        let m = Int(Date().timeIntervalSince(d) / 60)
        return m < 1 ? "just connected" : m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }

    func header(_ s: String) -> NSView {
        let l = NSTextField(labelWithString: s.uppercased())
        l.font = .systemFont(ofSize: 11, weight: .semibold)
        l.textColor = .secondaryLabelColor
        return l
    }

    func note(_ s: String) -> NSView {
        let l = NSTextField(labelWithString: s)
        l.textColor = .tertiaryLabelColor
        return l
    }

    func spacer(_ h: CGFloat) -> NSView {
        let v = NSView(); v.heightAnchor.constraint(equalToConstant: h).isActive = true; return v
    }

    func button(_ title: String, _ sel: Selector, _ key: String?) -> NSButton {
        let b = NSButton(title: title, target: delegate, action: sel)
        b.bezelStyle = .rounded
        b.controlSize = .small
        if let key { b.identifier = NSUserInterfaceItemIdentifier(key) }
        return b
    }

    func row(symbol: String, tint: NSColor, title: String, detail: String,
             buttons: [(String, Selector)], key: String) -> NSView {
        let dot = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
        dot.symbolConfiguration = .init(pointSize: 8, weight: .regular)
        dot.contentTintColor = tint
        let name = NSTextField(labelWithString: title)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        let sub = NSTextField(labelWithString: detail)
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = .secondaryLabelColor
        sub.lineBreakMode = .byTruncatingMiddle
        let text = NSStackView(views: [name, sub])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let views: [NSView] = [dot, text, NSView()] + buttons.map { button($0.0, $0.1, key) }
        let row = NSStackView(views: views)
        row.spacing = 8
        return row
    }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    var sessions: [String: Session] = [:]
    let overview = OverviewController()

    override init() {
        super.init()
        overview.delegate = self
    }

    var openSessions: [Session] {
        sessions.values.filter { $0.process.isRunning }.sorted { $0.started < $1.started }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.createDirectory(at: bookmarksDir, withIntermediateDirectories: true)
        removeOldSharedHelper()
        NSApp.mainMenu = makeMainMenu()
        NSApp.applicationIconImage = makeAppIcon()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let img = NSImage(systemSymbolName: "display.2", accessibilityDescription: "VNC Launcher")
        img?.isTemplate = true
        statusItem.button?.image = img
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        applyDockMode()
    }

    /// Versions before per-session helpers used one shared “VNC Session.app”; drop it once unused.
    func removeOldSharedHelper() {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "local.vnclauncher.session").isEmpty
        else { return }
        try? FileManager.default.removeItem(at: supportDir.appendingPathComponent("VNC Session.app"))
        try? FileManager.default.removeItem(at: supportDir.appendingPathComponent("viewer-source.txt"))
    }

    func applyDockMode() {
        NSApp.setActivationPolicy(combineInDock ? .regular : .accessory)
        sessionsChanged()
    }

    /// Called whenever a session starts or ends.
    func sessionsChanged() {
        let n = openSessions.count
        NSApp.dockTile.badgeLabel = combineInDock && n > 0 ? "\(n)" : nil
        if overview.window?.isVisible == true { overview.refresh() }
    }

    // Clicking the Dock icon opens the overview.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        overview.show()
        return false
    }

    // Right-clicking the Dock icon: open sessions first, then saved connections.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let open = openSessions
        if !open.isEmpty {
            menu.addItem(disabled("Open Sessions"))
            for s in open {
                let item = NSMenuItem(title: s.name, action: #selector(showSession(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = s.name
                item.state = .on
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        let names = Set(open.map(\.name))
        let rest = Bookmark.all().filter { !names.contains($0.name) }
        if !rest.isEmpty {
            menu.addItem(disabled("Connect"))
            for b in rest {
                let item = NSMenuItem(title: b.name, action: #selector(connect(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = b.name
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        let all = Bookmark.all()
        if !all.isEmpty {
            let editItem = NSMenuItem(title: "Edit Connection", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for b in all {
                let i = NSMenuItem(title: b.name, action: #selector(edit(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = b.name
                sub.addItem(i)
            }
            editItem.submenu = sub
            menu.addItem(editItem)
        }
        add(menu, "New Connection…", #selector(newBookmark), "")
        menu.addItem(.separator())
        menu.addItem(viewerMenuItem())
        add(menu, "Show Overview", #selector(showOverview), "")
        return menu
    }

    func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func top(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = m
            main.addItem(holder)
        }
        func item(_ t: String, _ a: Selector?, _ k: String, _ mods: NSEvent.ModifierFlags = .command,
                  target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        top("VNC Launcher", [
            item("About VNC Launcher", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Hide VNC Launcher", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item("Quit VNC Launcher", #selector(NSApplication.terminate(_:)), "q"),
        ])
        top("File", [
            item("Show Overview", #selector(showOverview), "0", target: self),
            item("New Connection…", #selector(newBookmark), "n", target: self),
            item("Quick Connect…", #selector(quickConnect), "k", target: self),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        top("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        top("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        return main
    }

    // Rebuild the menu every time it opens so it reflects files on disk.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let bookmarks = Bookmark.all()

        if bookmarks.isEmpty {
            menu.addItem(disabled("No connections yet"))
        }
        for (i, b) in bookmarks.enumerated() {
            let item = NSMenuItem(title: b.name, action: #selector(connect(_:)),
                                  keyEquivalent: i < 9 ? "\(i + 1)" : "")
            item.target = self
            item.representedObject = b.name
            item.toolTip = b.via.isEmpty ? b.server : "\(b.server) via \(b.via)"
            item.state = sessions[b.name]?.process.isRunning == true ? .on : .off
            menu.addItem(item)

            // Hold ⌥ to turn each entry into “Edit…”
            let alt = NSMenuItem(title: "Edit “\(b.name)”…", action: #selector(edit(_:)),
                                 keyEquivalent: i < 9 ? "\(i + 1)" : "")
            alt.target = self
            alt.representedObject = b.name
            alt.keyEquivalentModifierMask = [.command, .option]
            alt.isAlternate = true
            menu.addItem(alt)
        }
        // Open quick-connect sessions aren't bookmarks; list them so they can be found.
        for s in openSessions where s.name.hasPrefix("quick:") {
            let item = NSMenuItem(title: s.server, action: #selector(showSession(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = s.name
            item.state = .on
            menu.addItem(item)
        }

        menu.addItem(.separator())
        add(menu, "Show Overview", #selector(showOverview), "0")
        add(menu, "New Connection…", #selector(newBookmark), "n")
        add(menu, "Quick Connect…", #selector(quickConnect), "k")

        if !bookmarks.isEmpty {
            let manage = NSMenuItem(title: "Manage", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for b in bookmarks {
                let entry = NSMenuItem(title: b.name, action: nil, keyEquivalent: "")
                let actions = NSMenu()
                for (title, sel) in [("Edit…", #selector(edit(_:))),
                                     ("Duplicate", #selector(duplicate(_:))),
                                     ("Show in Finder", #selector(reveal(_:))),
                                     ("Delete…", #selector(remove(_:)))] {
                    let a = NSMenuItem(title: title, action: sel, keyEquivalent: "")
                    a.target = self
                    a.representedObject = b.name
                    actions.addItem(a)
                }
                entry.submenu = actions
                sub.addItem(entry)
            }
            manage.submenu = sub
            menu.addItem(manage)
        }

        menu.addItem(.separator())
        add(menu, "Open Bookmarks Folder", #selector(openFolder), "")
        menu.addItem(viewerMenuItem())
        let combine = add(menu, "Combine Sessions in Dock", #selector(toggleCombine), "")
        combine.state = combineInDock ? .on : .off
        combine.toolTip = "One VNC Launcher icon in the Dock instead of one icon per session. Applies to new sessions."
        let login = add(menu, "Launch at Login", #selector(toggleLogin), "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        add(menu, "Quit VNC Launcher", #selector(NSApplication.terminate(_:)), "q").target = NSApp
    }

    @discardableResult
    func add(_ menu: NSMenu, _ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    /// Menu items carry the name in representedObject, overview buttons in their identifier.
    func key(_ sender: Any?) -> String? {
        if let m = sender as? NSMenuItem { return m.representedObject as? String }
        if let v = sender as? NSView { return v.identifier?.rawValue }
        return nil
    }

    func bookmark(_ sender: Any?) -> Bookmark? {
        guard let name = key(sender) else { return nil }
        return Bookmark.load(bookmarksDir.appendingPathComponent("\(name).tigervnc"))
    }

    @objc func showOverview() { overview.show() }

    // MARK: Viewer selection

    func viewerMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Viewer", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let current = findViewer()
        let usingEnv = ProcessInfo.processInfo.environment["VNC_LAUNCHER_VIEWER"] != nil
        let missing = customViewer.map { !FileManager.default.isExecutableFile(atPath: $0) } ?? false

        sub.addItem(disabled("Using: " + (current.map(abbreviate) ?? "none found")))
        if usingEnv { sub.addItem(disabled("(set by VNC_LAUNCHER_VIEWER)")) }
        if missing, let c = customViewer { sub.addItem(disabled("Chosen viewer is missing: \(abbreviate(c))")) }
        if let current, combineInDock, !canCombine(current) {
            sub.addItem(disabled("⚠︎ Sessions from this viewer get their own Dock icons"))
        }
        sub.addItem(.separator())

        let auto = NSMenuItem(title: "Automatic", action: #selector(chooseAutomaticViewer), keyEquivalent: "")
        auto.target = self
        auto.state = customViewer == nil ? .on : .off
        auto.toolTip = "Homebrew first, then a TigerVNC app in Applications"
        sub.addItem(auto)

        var shown = viewerCandidates()
        if let c = customViewer, !shown.contains(c) { shown.append(c) }
        for path in shown {
            let i = NSMenuItem(title: abbreviate(path), action: #selector(chooseListedViewer(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = path
            i.state = customViewer == path ? .on : .off
            if !canCombine(path) { i.toolTip = "Sessions from this viewer get their own Dock icons." }
            sub.addItem(i)
        }
        sub.addItem(.separator())
        add(sub, "Choose…", #selector(chooseViewerFile), "")
        if let current {
            let reveal = add(sub, "Show in Finder", #selector(revealViewer), "")
            reveal.representedObject = current
        }
        item.submenu = sub
        return item
    }

    @objc func chooseAutomaticViewer() { customViewer = nil }

    @objc func chooseListedViewer(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        setViewer(path)
    }

    @objc func revealViewer(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    @objc func chooseViewerFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose vncviewer"
        panel.message = "Choose the vncviewer program, or a TigerVNC app."
        panel.prompt = "Use This Viewer"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.showsHiddenFiles = true
        if let current = findViewer() {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // An app was picked: use the program inside it.
        let path = url.pathExtension == "app" ? (Bundle(url: url)?.executablePath ?? url.path) : url.path
        setViewer(path)
    }

    func setViewer(_ path: String) {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            showError("That file can’t be run.", info: abbreviate(path)); return
        }
        guard let version = viewerVersion(path) else {
            showError("That doesn’t look like TigerVNC’s vncviewer.",
                      info: "\(abbreviate(path)) didn’t identify itself as TigerVNC when asked for its version.")
            return
        }
        if combineInDock && !canCombine(path) {
            let a = NSAlert()
            a.messageText = "Use \(version) from this app?"
            a.informativeText = "A viewer inside an app can’t be run hidden, so sessions started with it get their own Dock icons, like before. Choose a plain vncviewer program (such as Homebrew’s) to keep one Dock icon for all sessions."
            a.addButton(withTitle: "Use Anyway")
            a.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        customViewer = path
    }

    @objc func toggleCombine() {
        combineInDock.toggle()
        applyDockMode()
    }

    @objc func showSession(_ sender: Any?) {
        guard let k = key(sender), let s = sessions[k], s.process.isRunning else { return }
        s.bringToFront()
    }

    @objc func disconnectSession(_ sender: Any?) {
        guard let k = key(sender), let s = sessions[k], s.process.isRunning else { return }
        s.stoppedByUser = true
        s.process.terminate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let open = openSessions
        guard !open.isEmpty else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Quit VNC Launcher with \(open.count) open session\(open.count == 1 ? "" : "s")?"
        a.informativeText = combineInDock
            ? "Sessions you keep open won’t have a Dock icon until you start VNC Launcher again—and even then it won’t list them."
            : "Open sessions keep running on their own."
        a.addButton(withTitle: "Disconnect All & Quit")
        a.addButton(withTitle: "Keep Sessions & Quit")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        switch a.runModal() {
        case .alertFirstButtonReturn:
            open.forEach { $0.stoppedByUser = true; $0.process.terminate() }
            return .terminateNow
        case .alertSecondButtonReturn:
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    // MARK: Connecting

    @objc func connect(_ sender: Any?) {
        guard let b = bookmark(sender) else { return }
        // Already open? Bring that viewer window to the front instead of opening another.
        if let s = sessions[b.name], s.process.isRunning {
            s.bringToFront()
            return
        }
        launch(name: b.name, server: b.server,
               args: (b.via.isEmpty ? [] : ["-via", b.via]) + [b.fileURL.path],
               user: b.user, password: Keychain.get(b.name))
    }

    @objc func quickConnect() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "host:display"
        let a = NSAlert()
        a.messageText = "Quick Connect"
        a.informativeText = "vncviewer will ask for the password. Use “New Connection…” to save one."
        a.accessoryView = field
        a.addButton(withTitle: "Connect")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let host = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }
        if let s = sessions["quick:\(host)"], s.process.isRunning { s.bringToFront(); return }
        launch(name: "quick:\(host)", server: host, args: [host], user: "", password: nil)
    }

    func launch(name: String, server: String, args: [String], user: String, password: String?) {
        guard let viewer = findViewer() else {
            showError("Couldn’t find vncviewer.",
                      info: "Install it with “brew install tiger-vnc” or put TigerVNC Viewer in /Applications.")
            return
        }
        let p = Process()
        // With “Combine Sessions in Dock”, run the hidden copy so the session gets no Dock icon.
        let exe = combineInDock ? (hiddenViewer(for: viewer, session: name) ?? viewer) : viewer
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "VNC_PASSWORD")
        env.removeValue(forKey: "VNC_USERNAME")
        if let password { env["VNC_PASSWORD"] = password }
        if !user.isEmpty { env["VNC_USERNAME"] = user }
        // GUI apps get a minimal PATH; -via needs to find ssh.
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env

        // Keep the tail of vncviewer's log so failures can be shown.
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        var log = Data()
        let lock = NSLock()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.lock(); log.append(d); if log.count > 16_000 { log = log.suffix(8_000) }; lock.unlock()
        }
        let session = Session(name: name, server: server, process: p)
        p.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            lock.lock(); let text = String(decoding: log, as: UTF8.self); lock.unlock()
            DispatchQueue.main.async {
                if self?.sessions[name] === session { self?.sessions[name] = nil }
                self?.sessionsChanged()
                // vncviewer shows its own error dialog for most failures; only report
                // crashes / early exits where the user may not have seen anything.
                guard !session.stoppedByUser else { return }
                if proc.terminationReason == .uncaughtSignal
                    || (proc.terminationStatus != 0 && Date().timeIntervalSince(session.started) < 3) {
                    let tail = text.split(separator: "\n").suffix(8).joined(separator: "\n")
                    showError("vncviewer exited (\(proc.terminationStatus)) for “\(name)”.", info: tail)
                }
            }
        }
        do {
            try p.run()
            sessions[name] = session
            sessionsChanged()
        } catch {
            showError("Couldn’t start vncviewer.", info: error.localizedDescription)
        }
    }

    // MARK: Managing bookmarks

    @objc func newBookmark() {
        guard case let .save(b, pw) = BookmarkForm().run(title: "New Connection", bookmark: nil,
                                                          hasPassword: false) else { return }
        if FileManager.default.fileExists(atPath: b.fileURL.path) {
            showError("A connection named “\(b.name)” already exists."); return
        }
        persist(b, password: pw, oldName: nil)
    }

    @objc func edit(_ sender: Any?) {
        guard let old = bookmark(sender) else { return }
        let form = BookmarkForm()
        var title = "Edit “\(old.name)”"
        if sessions[old.name]?.process.isRunning == true {
            title += " (changes apply the next time you connect)"
        }
        switch form.run(title: title, bookmark: old, hasPassword: Keychain.get(old.name) != nil) {
        case .cancel:
            return
        case .delete:
            confirmDelete(old)
        case let .save(b, pw):
            if b.name != old.name && FileManager.default.fileExists(atPath: b.fileURL.path) {
                showError("A connection named “\(b.name)” already exists."); return
            }
            persist(b, password: pw, oldName: old.name)
        }
    }

    func persist(_ b: Bookmark, password: String?, oldName: String?) {
        do { try b.save() } catch { showError("Couldn’t save.", info: error.localizedDescription); return }
        if let oldName, oldName != b.name {
            let kept = password ?? Keychain.get(oldName)
            try? FileManager.default.removeItem(at: bookmarksDir.appendingPathComponent("\(oldName).tigervnc"))
            Keychain.delete(oldName)
            if let kept { Keychain.set(b.name, kept) }
            // Keep tracking an open session under its new name.
            if let s = sessions.removeValue(forKey: oldName) {
                s.name = b.name
                sessions[b.name] = s
            }
        } else if let password {
            Keychain.set(b.name, password)
        }
        sessionsChanged()
    }

    @objc func duplicate(_ sender: Any?) {
        guard var b = bookmark(sender) else { return }
        let original = b.name
        var n = 2
        repeat { b.name = "\(original) \(n)"; n += 1 }
            while FileManager.default.fileExists(atPath: b.fileURL.path)
        persist(b, password: Keychain.get(original), oldName: nil)
    }

    @objc func reveal(_ sender: Any?) {
        guard let b = bookmark(sender) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([b.fileURL])
    }

    @objc func remove(_ sender: Any?) {
        guard let b = bookmark(sender) else { return }
        confirmDelete(b)
    }

    func confirmDelete(_ b: Bookmark) {
        let a = NSAlert()
        a.messageText = "Delete “\(b.name)”?"
        a.informativeText = "The bookmark file goes to the Trash and its saved password is removed from the Keychain."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        a.buttons[0].hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        try? FileManager.default.trashItem(at: b.fileURL, resultingItemURL: nil)
        Keychain.delete(b.name)
        sessionsChanged()
    }

    @objc func openFolder() { NSWorkspace.shared.open(bookmarksDir) }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            showError("Couldn’t change the login item.", info: error.localizedDescription)
        }
    }
}

let args = CommandLine.arguments
if args.count == 3 && args[1] == "--export-iconset" {
    exportIconset(to: args[2])
    exit(0)
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory) // switched to .regular in applyDockMode() if combining sessions
app.run()
