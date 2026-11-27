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

func findViewer() -> String? {
    if let custom = ProcessInfo.processInfo.environment["VNC_LAUNCHER_VIEWER"] { return custom }
    var candidates = ["/opt/homebrew/bin/vncviewer", "/usr/local/bin/vncviewer"]
    for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
        if let apps = try? FileManager.default.contentsOfDirectory(atPath: dir) {
            for app in apps where app.lowercased().hasPrefix("tigervnc") && app.hasSuffix(".app") {
                let macos = "\(dir)/\(app)/Contents/MacOS"
                if let bins = try? FileManager.default.contentsOfDirectory(atPath: macos) {
                    candidates += bins.map { "\(macos)/\($0)" }
                }
            }
        }
    }
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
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

    /// Returns (bookmark, password-or-nil-if-unchanged) or nil if cancelled.
    func run(title: String, bookmark: Bookmark?, hasPassword: Bool) -> (Bookmark, String?)? {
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
            [label("Other settings:"), scroll],
            [NSGridCell.emptyContentView, hint],
        ])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.row(at: 5).yPlacement = .top
        grid.frame.size = grid.fittingSize

        let alert = NSAlert()
        alert.messageText = title
        alert.accessoryView = grid
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = bookmark == nil ? name : server
        NSApp.activate(ignoringOtherApps: true)

        while true {
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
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
            return (out, pw.isEmpty ? nil : pw)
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

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    var running: [String: Process] = [:]
    var output: [String: Pipe] = [:]

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.createDirectory(at: bookmarksDir, withIntermediateDirectories: true)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let img = NSImage(systemSymbolName: "display.2", accessibilityDescription: "VNC Launcher")
        img?.isTemplate = true
        statusItem.button?.image = img
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    // Rebuild the menu every time it opens so it reflects files on disk.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let bookmarks = Bookmark.all()

        if bookmarks.isEmpty {
            let empty = NSMenuItem(title: "No connections yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for (i, b) in bookmarks.enumerated() {
            let item = NSMenuItem(title: b.name, action: #selector(connect(_:)),
                                  keyEquivalent: i < 9 ? "\(i + 1)" : "")
            item.target = self
            item.representedObject = b.name
            item.toolTip = b.via.isEmpty ? b.server : "\(b.server) via \(b.via)"
            item.state = running[b.name]?.isRunning == true ? .on : .off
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

        menu.addItem(.separator())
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

    func bookmark(_ sender: NSMenuItem) -> Bookmark? {
        guard let name = sender.representedObject as? String else { return nil }
        return Bookmark.load(bookmarksDir.appendingPathComponent("\(name).tigervnc"))
    }

    // MARK: Connecting

    @objc func connect(_ sender: NSMenuItem) {
        guard let b = bookmark(sender) else { return }
        // Already open? Bring that viewer window to the front instead of opening another.
        if let p = running[b.name], p.isRunning,
           let app = NSRunningApplication(processIdentifier: p.processIdentifier) {
            app.activate()
            return
        }
        launch(name: b.name, args: (b.via.isEmpty ? [] : ["-via", b.via]) + [b.fileURL.path],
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
        launch(name: "quick:\(host)", args: [host], user: "", password: nil)
    }

    func launch(name: String, args: [String], user: String, password: String?) {
        guard let viewer = findViewer() else {
            showError("Couldn’t find vncviewer.",
                      info: "Install it with “brew install tiger-vnc” or put TigerVNC Viewer in /Applications.")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: viewer)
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
        let started = Date()
        p.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            lock.lock(); let text = String(decoding: log, as: UTF8.self); lock.unlock()
            DispatchQueue.main.async {
                if self?.running[name] === proc { self?.running[name] = nil }
                // vncviewer shows its own error dialog for most failures; only report
                // crashes / early exits where the user may not have seen anything.
                if proc.terminationReason == .uncaughtSignal
                    || (proc.terminationStatus != 0 && Date().timeIntervalSince(started) < 3) {
                    let tail = text.split(separator: "\n").suffix(8).joined(separator: "\n")
                    showError("vncviewer exited (\(proc.terminationStatus)) for “\(name)”.", info: tail)
                }
            }
        }
        do {
            try p.run()
            running[name] = p
        } catch {
            showError("Couldn’t start vncviewer.", info: error.localizedDescription)
        }
    }

    // MARK: Managing bookmarks

    @objc func newBookmark() {
        guard let (b, pw) = BookmarkForm().run(title: "New Connection", bookmark: nil, hasPassword: false)
        else { return }
        if FileManager.default.fileExists(atPath: b.fileURL.path) {
            showError("A connection named “\(b.name)” already exists."); return
        }
        persist(b, password: pw, oldName: nil)
    }

    @objc func edit(_ sender: NSMenuItem) {
        guard let old = bookmark(sender) else { return }
        guard let (b, pw) = BookmarkForm().run(title: "Edit “\(old.name)”", bookmark: old,
                                               hasPassword: Keychain.get(old.name) != nil)
        else { return }
        if b.name != old.name && FileManager.default.fileExists(atPath: b.fileURL.path) {
            showError("A connection named “\(b.name)” already exists."); return
        }
        persist(b, password: pw, oldName: old.name)
    }

    func persist(_ b: Bookmark, password: String?, oldName: String?) {
        do { try b.save() } catch { showError("Couldn’t save.", info: error.localizedDescription); return }
        if let oldName, oldName != b.name {
            let kept = password ?? Keychain.get(oldName)
            try? FileManager.default.removeItem(at: bookmarksDir.appendingPathComponent("\(oldName).tigervnc"))
            Keychain.delete(oldName)
            if let kept { Keychain.set(b.name, kept) }
        } else if let password {
            Keychain.set(b.name, password)
        }
    }

    @objc func duplicate(_ sender: NSMenuItem) {
        guard var b = bookmark(sender) else { return }
        let original = b.name
        var n = 2
        repeat { b.name = "\(original) \(n)"; n += 1 }
            while FileManager.default.fileExists(atPath: b.fileURL.path)
        persist(b, password: Keychain.get(original), oldName: nil)
    }

    @objc func reveal(_ sender: NSMenuItem) {
        guard let b = bookmark(sender) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([b.fileURL])
    }

    @objc func remove(_ sender: NSMenuItem) {
        guard let b = bookmark(sender) else { return }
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

#if !TESTING
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
#endif
