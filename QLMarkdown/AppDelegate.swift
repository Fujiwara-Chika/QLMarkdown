//
//  AppDelegate.swift
//  QLMarkdown
//
//  Created by Sbarex on 09/12/20.
//

import Cocoa

@main
class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    
    @IBOutlet weak var exampleMenu: NSMenuItem!
    
    /// List of markdown test files.
    var markdownFiles: [URL] = []
    
    private var viewers: [ViewerWindowController] = []
    private var preferencesWindowController: PreferencesWindowController?
    private var recentMenu: NSMenu?
    private var settingsReloadWork: DispatchWorkItem?
    private var lastLocalSettingsSave = Date.distantPast
    
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return true
    }
    
    // MARK: - Opening documents
    
    @discardableResult
    func open(urls: [URL]) -> Int {
        var opened = 0
        for raw in urls {
            let url = raw.standardizedFileURL
            guard Settings.isMarkdownFile(url), FileManager.default.fileExists(atPath: url.path) else {
                continue
            }
            if let existing = viewers.first(where: { $0.documentURL?.standardizedFileURL == url }) {
                existing.window?.makeKeyAndOrderFront(nil)
                opened += 1
                continue
            }
            let wc: ViewerWindowController
            if let empty = viewers.first(where: { $0.documentURL == nil && ($0.window?.isVisible ?? false) }) {
                wc = empty
            } else {
                guard let created = NSStoryboard(name: "Main", bundle: nil)
                    .instantiateController(withIdentifier: "ViewerWindowController") as? ViewerWindowController else {
                    continue
                }
                wc = created
            }
            wc.showWindow(nil)
            wc.open(url: url)
            wc.window?.makeKeyAndOrderFront(nil)
            opened += 1
        }
        if opened == 0 && !urls.isEmpty {
            NSSound.beep()
        }
        return opened
    }
    
    @discardableResult
    func open(url: URL) -> Int {
        return open(urls: [url])
    }
    
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }
        _ = open(urls: urls)
        sender.reply(toOpenOrPrint: .success)
    }
    
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        return open(urls: [URL(fileURLWithPath: filename)]) > 0
    }
    
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            newViewerWindow(sender)
        }
        return true
    }
    
    // MARK: - Viewer registration
    
    func registerViewer(_ controller: ViewerWindowController) {
        if !viewers.contains(where: { $0 === controller }) {
            viewers.append(controller)
        }
    }
    
    func unregisterViewer(_ controller: ViewerWindowController) {
        viewers.removeAll { $0 === controller }
    }
    
    @IBAction func newViewerWindow(_ sender: Any?) {
        guard let wc = NSStoryboard(name: "Main", bundle: nil)
            .instantiateController(withIdentifier: "ViewerWindowController") as? ViewerWindowController else {
            return
        }
        wc.showWindow(sender)
        wc.window?.makeKeyAndOrderFront(sender)
    }
    
    @IBAction func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Settings.markdownContentTypes
        panel.message = NSLocalizedString("Select one or more Markdown files to view", comment: "")
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            self?.open(urls: panel.urls)
        }
    }
    
    @IBAction func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("The file no longer exists.", comment: "")
            alert.informativeText = url.path
            alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
            alert.runModal()
            return
        }
        _ = open(urls: [url])
    }
    
    @IBAction func clearRecentDocuments(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(sender)
    }
    
    // MARK: - Preferences & appearance
    
    @IBAction func showPreferences(_ sender: Any?) {
        if preferencesWindowController == nil {
            preferencesWindowController = NSStoryboard(name: "Main", bundle: nil)
                .instantiateController(withIdentifier: "PreferencesWindowController") as? PreferencesWindowController
            preferencesWindowController?.window?.setFrameAutosaveName("QLMarkdownPreferencesWindow")
        }
        preferencesWindowController?.showWindow(sender)
        preferencesWindowController?.window?.makeKeyAndOrderFront(sender)
        NSApp.activate(ignoringOtherApps: true)
    }
    
    private func effectiveDarkAppearance() -> Bool {
        switch Settings.shared.appearance {
        case .dark:
            return true
        case .light:
            return false
        case .undefined:
            let appearance = NSApp.keyWindow?.effectiveAppearance ?? NSApp.effectiveAppearance
            return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }
    
    @IBAction func toggleAppearance(_ sender: Any?) {
        Settings.shared.appearance = effectiveDarkAppearance() ? .light : .dark
        saveSettingsAndNotify()
    }
    
    @IBAction func setAppearance(_ sender: Any?) {
        let raw = (sender as? NSMenuItem)?.tag ?? 0
        guard let appearance = Appearance(rawValue: raw) else { return }
        Settings.shared.appearance = appearance
        saveSettingsAndNotify()
    }
    
    func saveSettingsAndNotify() {
        lastLocalSettingsSave = Date()
        if !Settings.shared.save() {
            NSSound.beep()
            return
        }
        scheduleSettingsReload()
    }
    
    @objc private func settingsSavedLocallyNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lastLocalSettingsSave = Date()
            self.scheduleSettingsReload(after: 0.02)
        }
    }
    
    @objc private func settingsDidChangeNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(self.lastLocalSettingsSave) < 0.5 {
                return
            }
            self.scheduleSettingsReload(after: 0.05)
        }
    }
    
    private func scheduleSettingsReload(after delay: TimeInterval = 0) {
        settingsReloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.processSettingsChange()
        }
        settingsReloadWork = work
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
    
    private func processSettingsChange() {
        Settings.shared.initFromDefaults()
        for viewer in viewers {
            viewer.settingsDidChange()
        }
        for window in NSApp.windows {
            if window.windowController is PreferencesWindowController,
               let controller = window.contentViewController as? ViewController {
                controller.initFromSettings(Settings.shared)
            }
        }
    }
    
    // MARK: - Application lifecycle
    
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for window in sender.windows {
            if let wc = window.windowController as? PreferencesWindowController, !wc.windowShouldClose(window) {
                return .terminateCancel
            }
        }
        return .terminateNow
    }
    
    func applicationWillTerminate(_ aNotification: Notification) {
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }
    
    func applicationDidFinishLaunching(_ aNotification: Notification) {
        configureMenus()
        if let lang = Bundle.main.preferredLocalizations.first, lang != "en" {
            localizeMainMenu()
        }
        
        Settings.shared.installDependencies(override: .onlyOlder)
        if let path = Settings.shared.getHighlightSupportPath() {
            cmark_syntax_highlight_init("\(path)/".cString(using: .utf8))
        }
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsSavedLocallyNotification(_:)),
            name: Notification.Name("org.sbarex.qlmarkdown-settings-saved-locally"),
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(settingsDidChangeNotification(_:)),
            name: .QLMarkdownSettingsUpdated,
            object: nil
        )
        
        // Build the Examples menu
        let mnu = NSMenuItem(title: "README.md", action: #selector(self.handleExample(_:)), keyEquivalent: "")
        mnu.tag = -1
        self.exampleMenu.submenu?.addItem(mnu)
        self.exampleMenu.submenu?.addItem(NSMenuItem.separator())
        
        if let exampleURL = Bundle.main.url(forResource: "examples", withExtension: nil) {
            buildExampleMenu(base: exampleURL, menu: self.exampleMenu.submenu!, validExtensions: ["md", "rmd"])
        }
        
        if viewers.isEmpty {
            newViewerWindow(nil)
        }
    }
    
    // MARK: - Menus
    
    private func makeMenuItem(_ title: String, _ action: Selector?, key: String = "", modifiers: NSEvent.ModifierFlags = [.command], tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        return item
    }
    
    private func configureMenus() {
        guard let mainMenu = NSApp.mainMenu else { return }
        
        // Application menu
        if let appMenu = mainMenu.items.first?.submenu {
            if let idx = appMenu.items.firstIndex(where: { item in
                item.action == #selector(checkForUpdates(_:))
                    || item.title == "Check for Updates"
                    || (item.submenu?.items.contains(where: { $0.action == #selector(checkForUpdates(_:)) }) ?? false)
            }) {
                appMenu.removeItem(at: idx)
            }
            if !appMenu.items.contains(where: { $0.action == #selector(showPreferences(_:)) }) {
                let settings = NSMenuItem(title: NSLocalizedString("Settings…", comment: ""), action: #selector(showPreferences(_:)), keyEquivalent: ",")
                settings.target = self
                appMenu.insertItem(settings, at: min(1, appMenu.items.count))
            }
        }
        
        // File menu
        if let fileItem = mainMenu.items.first(where: { $0.submenu?.title == "File" || $0.title == "File" }),
           let fileMenu = fileItem.submenu {
            configureFileMenu(fileMenu)
        }
        
        // View menu
        if let viewItem = mainMenu.items.first(where: { $0.submenu?.title == "View" || $0.title == "View" }),
           let viewMenu = viewItem.submenu {
            configureViewMenu(viewMenu)
        }
    }
    
    private func configureFileMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        
        menu.addItem(makeMenuItem(NSLocalizedString("New Window", comment: ""), #selector(newViewerWindow(_:)), key: "n"))
        menu.addItem(makeMenuItem(NSLocalizedString("Open…", comment: ""), #selector(openDocument(_:)), key: "o"))
        
        let recentItem = NSMenuItem(title: NSLocalizedString("Open Recent", comment: ""), action: nil, keyEquivalent: "")
        let recent = NSMenu(title: NSLocalizedString("Open Recent", comment: ""))
        recent.delegate = self
        recent.autoenablesItems = false
        recentItem.submenu = recent
        recentMenu = recent
        menu.addItem(recentItem)
        
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(NSLocalizedString("Close", comment: ""), #selector(NSWindow.performClose(_:)), key: "w"))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(NSLocalizedString("Export as HTML…", comment: ""), Selector(("exportPreview:")), key: "e"))
        menu.addItem(makeMenuItem(NSLocalizedString("Export Markdown Source…", comment: ""), Selector(("exportMarkdown:")), key: "E"))
        menu.addItem(makeMenuItem(NSLocalizedString("Reveal in Finder", comment: ""), Selector(("revealInFinder:"))))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(NSLocalizedString("Print…", comment: ""), #selector(printPreview(_:)), key: "p"))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(NSLocalizedString("Save Settings", comment: ""), Selector(("saveDocument:")), key: "s"))
        menu.addItem(makeMenuItem(NSLocalizedString("Revert to Saved Settings", comment: ""), Selector(("revertDocumentToSaved:")), key: "r", modifiers: [.command, .option]))
        menu.addItem(makeMenuItem(NSLocalizedString("Reset Settings to Factory Default…", comment: ""), Selector(("resetToFactory:"))))
        menu.addItem(makeMenuItem(NSLocalizedString("Import Custom Theme…", comment: ""), Selector(("handleImportStyle:")), key: "i"))
    }
    
    private func configureViewMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        
        menu.addItem(makeMenuItem(NSLocalizedString("Reload", comment: ""), Selector(("reloadMarkdown:")), key: "r"))
        menu.addItem(makeMenuItem(NSLocalizedString("Show Contents Sidebar", comment: ""), Selector(("toggleTOC:")), key: "t", modifiers: [.command, .shift]))
        
        let appearanceItem = NSMenuItem(title: NSLocalizedString("Appearance", comment: ""), action: nil, keyEquivalent: "")
        let appearanceMenu = NSMenu(title: NSLocalizedString("Appearance", comment: ""))
        for (title, tag) in [("Automatic", Appearance.undefined), ("Light", Appearance.light), ("Dark", Appearance.dark)] {
            let item = makeMenuItem(NSLocalizedString(title, comment: ""), #selector(setAppearance(_:)), tag: tag.rawValue)
            item.target = self
            appearanceMenu.addItem(item)
        }
        appearanceItem.submenu = appearanceMenu
        menu.addItem(appearanceItem)
        
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(NSLocalizedString("Zoom In", comment: ""), Selector(("zoomIn:")), key: "="))
        menu.addItem(makeMenuItem(NSLocalizedString("Zoom Out", comment: ""), Selector(("zoomOut:")), key: "-"))
        menu.addItem(makeMenuItem(NSLocalizedString("Actual Size", comment: ""), Selector(("zoomActualSize:")), key: "0"))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(NSLocalizedString("Enter Full Screen", comment: ""), #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: [.control, .command]))
    }
    
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        let urls = NSDocumentController.shared.recentDocumentURLs.filter { Settings.isMarkdownFile($0) }
        if urls.isEmpty {
            let item = NSMenuItem(title: NSLocalizedString("No Recent Documents", comment: ""), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return
        }
        for url in urls.prefix(15) {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.path
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let clear = NSMenuItem(title: NSLocalizedString("Clear Menu", comment: ""), action: #selector(clearRecentDocuments(_:)), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }
    
    func localizeMainMenu() {
        let appKitBundle = Bundle(for: NSMenuItem.self)
        guard let mainMenu = NSApp.mainMenu else {
            return
        }
        
        let tables = ["MenuCommands", "InputManager"]
        
        func localize(key: String) -> String? {
            for table in tables {
                let localized = appKitBundle.localizedString(
                    forKey: key,
                    value: nil,
                    table: table)
                if localized != key {
                    return localized
                }
            }
            return nil
        }
        
        func localize(menu: NSMenu, indent: String = "") {
            let title = menu.title
            if !title.isEmpty, let localized = localize(key: title) {
                menu.title = localized
            }
            for item in menu.items {
                guard !item.isSeparatorItem else { continue }
                let title = item.title
                if let localized = localize(key: title) {
                    item.title = localized
                }
                if let submenu = item.submenu, !submenu.items.isEmpty {
                    localize(menu: submenu, indent: indent + " ")
                }
            }
        }
        
        localize(menu: mainMenu)
    }
    
    @discardableResult
    func buildExampleMenu(base: URL, menu: NSMenu, validExtensions: [String]) -> Int {
        guard var files = try? FileManager.default.contentsOfDirectory(
                at: base,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        
        files.sort { a, b in
            a.lastPathComponent < b.lastPathComponent
        }
        
        var n = 0
        let format_name: ((String)->String) = { name in
            var s = name
            if s.hasPrefix("test-") {
                s.removeFirst(5)
            }
            s = s.replacingOccurrences(of: "-", with: " ")
            return s.prefix(1).uppercased() + s.dropFirst()
        }
        
        for file in files {
            let resourceValues = try? file.resourceValues(forKeys: [.isDirectoryKey])
            if let resourceValues, let isDirectory = resourceValues.isDirectory, isDirectory {
                let mnu = NSMenuItem(title: format_name(file.lastPathComponent), action: nil, keyEquivalent: "")
                mnu.submenu = NSMenu()
                if buildExampleMenu(base: file, menu: mnu.submenu!, validExtensions: validExtensions) > 0 {
                    menu.addItem(mnu)
                }
            } else if validExtensions.contains(file.pathExtension.lowercased()) {
                self.markdownFiles.append(file)
                let mnu = NSMenuItem(title: format_name(file.deletingPathExtension().lastPathComponent), action: #selector(self.handleExample(_:)), keyEquivalent: "")
                mnu.tag = self.markdownFiles.count - 1
                menu.addItem(mnu)
                n += 1
            }
        }
        return n
    }
    
    /// Open an example file.
    @IBAction func handleExample(_ sender: NSMenuItem) {
        if sender.tag == -1 {
            if let file = Bundle.main.url(forResource: "README", withExtension: "md") {
                _ = self.open(url: file)
            }
            return
        }
        guard sender.tag >= 0 && sender.tag < markdownFiles.count else { return }
        _ = self.open(url: markdownFiles[sender.tag])
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
    
    @IBAction func checkForUpdates(_ sender: Any) {
        // Upstream Sparkle updates would replace the viewer with the Quick Look preferences app.
    }
    
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(setAppearance(_:)) {
            menuItem.state = Settings.shared.appearance.rawValue == menuItem.tag ? .on : .off
            return true
        }
        switch menuItem.action {
        case #selector(newViewerWindow(_:)),
             #selector(openDocument(_:)),
             #selector(openRecent(_:)),
             #selector(clearRecentDocuments(_:)),
             #selector(showPreferences(_:)),
             #selector(toggleAppearance(_:)):
            return true
        default:
            return true
        }
    }
    
    // MARK: - Command line tool and links
    
    @IBAction func installCLITool(_ sender: Any) {
        guard let srcApp = Bundle.main.url(forResource: "qlmarkdown_cli", withExtension: nil) else {
            return
        }
        let dstApp = URL(fileURLWithPath: "/usr/local/bin/qlmarkdown_cli")
        
        let alert1 = NSAlert()
        alert1.messageText = String.localizedStringWithFormat(NSLocalizedString("The tool will be installed in %@ \nDo you want to continue?", comment: ""), dstApp.path)
        alert1.informativeText = String.localizedStringWithFormat(NSLocalizedString("You can call the tool directly from this path: \n%@) \n\nManually install from a Terminal shell with this command: \nln -sfv \"%@\" \"%@\"", comment: ""), srcApp.path, srcApp.path, dstApp.path)
        alert1.alertStyle = .informational
        alert1.addButton(withTitle: NSLocalizedString("OK", comment: "OK button")).keyEquivalent = "\r"
        alert1.addButton(withTitle: NSLocalizedString("Cancel", comment: "Cancel button")).keyEquivalent = "\u{1b}"
        guard alert1.runModal() == .alertFirstButtonReturn else {
            return
        }
        guard access(dstApp.deletingLastPathComponent().path, W_OK) == 0 else {
            let alert = NSAlert()
            alert.messageText = String.localizedStringWithFormat(NSLocalizedString("Unable to install the tool: %@ is not writable", comment: ""), dstApp.deletingLastPathComponent().path)
            alert.informativeText = String.localizedStringWithFormat(NSLocalizedString("You can call the tool directly from this path: \n%@) \n\nManually install from a Terminal shell with this command: \nln -sfv \"%@\" \"%@\"", comment: ""), srcApp.path, srcApp.path, dstApp.path)
            alert.alertStyle = .warning
            alert.addButton(withTitle: NSLocalizedString("Close", comment: "Close button")).keyEquivalent = "\u{1b}"
            alert.runModal()
            return
        }
        
        let alert = NSAlert()
        do {
            try FileManager.default.createSymbolicLink(at: dstApp, withDestinationURL: srcApp)
            alert.messageText = NSLocalizedString("Command line tool installed", comment: "")
            alert.informativeText = String.localizedStringWithFormat(NSLocalizedString("You can call it from this path: %@", comment: ""), dstApp.path)
            alert.alertStyle = .informational
        } catch {
            alert.messageText = NSLocalizedString("Unable to install the command line tool", comment: "")
            alert.informativeText = String.localizedStringWithFormat(NSLocalizedString("(%@)\n\nYou can manually install the tool from a Terminal shell with this command: \nln -sfv \"%@\" \"%@\"", comment: ""), error.localizedDescription, srcApp.path, dstApp.path)
            alert.alertStyle = .critical
        }
        alert.runModal()
    }
    
    @IBAction func revealCLITool(_ sender: Any) {
        let u = URL(fileURLWithPath: "/usr/local/bin/qlmarkdown_cli")
        if FileManager.default.fileExists(atPath: u.path) {
            NSWorkspace.shared.activateFileViewerSelecting([u])
        } else {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("The command line tool is not installed.", comment: "")
            alert.alertStyle = .warning
            alert.runModal()
        }
    }
    
    @IBAction func buyMeACoffee(_ sender: Any?) {
        let url = URL(string: "https://www.buymeacoffee.com/sbarex")!
        NSWorkspace.shared.open(url)
    }
    
    @IBAction func printPreview(_ sender: Any?) {
        guard let controller = NSApplication.shared.windows.first(where: {$0.windowController?.contentViewController is ViewController })?.windowController?.contentViewController as? ViewController else {
            return
        }
        
        guard let webView = controller.webView, let _ = webView.window else {
            return
        }
        
        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
        printInfo.jobDisposition = .spool
        printInfo.orientation = .portrait
        
        let operation = webView.printOperation(with: printInfo)
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.view?.frame = webView.bounds
        operation.jobTitle = webView.title ?? "Markdown"
        operation.canSpawnSeparateThread = true
        operation.runModal(for: webView.window!, delegate: nil, didRun: nil, contextInfo: nil)
    }
}
