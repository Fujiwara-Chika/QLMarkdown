//
//  ViewerWindowController.swift
//  QLMarkdown
//
//  Window hosting the Markdown document viewer.
//

import Cocoa

final class ViewerWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {

    enum ToolbarID {
        static let open = NSToolbarItem.Identifier("viewer.open")
        static let toggleSidebar = NSToolbarItem.Identifier("viewer.sidebar")
        static let reload = NSToolbarItem.Identifier("viewer.reload")
        static let appearance = NSToolbarItem.Identifier("viewer.appearance")
        static let settings = NSToolbarItem.Identifier("viewer.settings")
        static let flexibleSpace = NSToolbarItem.Identifier.flexibleSpace
    }

    private var viewerViewController: ViewerViewController!
    private var sidebarItem: NSToolbarItem?
    private var reloadItem: NSToolbarItem?

    var documentURL: URL? {
        return viewerViewController?.fileURL
    }

    override func windowDidLoad() {
        super.windowDidLoad()
        guard let window else { return }

        let vc = ViewerViewController()
        self.viewerViewController = vc
        window.contentViewController = vc
        _ = vc.view

        window.delegate = self
        window.title = NSLocalizedString("Markdown Viewer", comment: "Viewer window title")
        window.minSize = NSSize(width: 520, height: 360)
        window.titleVisibility = .visible
        window.toolbarStyle = .expanded
        window.tabbingMode = .automatic
        window.isRestorable = false
        window.setFrameAutosaveName("QLMarkdownViewerWindow")

        let toolbar = NSToolbar(identifier: "QLMarkdownViewerToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar

        (NSApp.delegate as? AppDelegate)?.registerViewer(self)
        refreshToolbar()
    }

    func open(url: URL) {
        _ = viewerViewController?.view
        viewerViewController?.load(fileURL: url)
    }

    func settingsDidChange() {
        viewerViewController?.settingsDidChange()
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return [
            ToolbarID.toggleSidebar,
            ToolbarID.open,
            ToolbarID.flexibleSpace,
            ToolbarID.reload,
            ToolbarID.appearance,
            ToolbarID.settings,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if itemIdentifier == .flexibleSpace {
            return nil
        }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.target = self
        item.isBordered = true

        func symbol(_ name: String, description: String) -> NSImage? {
            let configuration = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)
            return NSImage(systemSymbolName: name, accessibilityDescription: description)?
                .withSymbolConfiguration(configuration)
        }

        switch itemIdentifier {
        case ToolbarID.open:
            item.label = NSLocalizedString("Open", comment: "")
            item.toolTip = NSLocalizedString("Open a Markdown file", comment: "")
            item.image = symbol("folder", description: item.label)
            item.action = #selector(openDocument(_:))
        case ToolbarID.toggleSidebar:
            item.label = NSLocalizedString("Contents", comment: "")
            item.toolTip = NSLocalizedString("Show or hide the table of contents", comment: "")
            item.image = symbol("sidebar.left", description: item.label)
            item.action = #selector(toggleTOC(_:))
            sidebarItem = item
        case ToolbarID.reload:
            item.label = NSLocalizedString("Reload", comment: "")
            item.toolTip = NSLocalizedString("Reload the document", comment: "")
            item.image = symbol("arrow.clockwise", description: item.label)
            item.action = #selector(reloadMarkdown(_:))
            reloadItem = item
        case ToolbarID.appearance:
            item.label = NSLocalizedString("Appearance", comment: "")
            item.toolTip = NSLocalizedString("Toggle light/dark appearance", comment: "")
            item.image = symbol("circle.lefthalf.filled", description: item.label)
            item.action = #selector(toggleAppearance(_:))
        case ToolbarID.settings:
            item.label = NSLocalizedString("Settings", comment: "")
            item.toolTip = NSLocalizedString("Open rendering settings", comment: "")
            item.image = symbol("gearshape", description: item.label)
            item.action = #selector(showPreferences(_:))
        default:
            return nil
        }
        return item
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case ToolbarID.toggleSidebar, ToolbarID.reload:
            return documentURL != nil
        default:
            return true
        }
    }

    func refreshToolbar() {
        let hasDocument = documentURL != nil
        sidebarItem?.isEnabled = hasDocument
        reloadItem?.isEnabled = hasDocument
        window?.toolbar?.validateVisibleItems()
    }

    // MARK: - Action forwarding

    @IBAction func openDocument(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.openDocument(sender)
    }

    @IBAction func toggleTOC(_ sender: Any?) {
        viewerViewController?.toggleTOC(sender)
    }

    @IBAction func reloadMarkdown(_ sender: Any?) {
        viewerViewController?.reloadMarkdown(sender)
    }

    @IBAction func toggleAppearance(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.toggleAppearance(sender)
    }

    @IBAction func showPreferences(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.showPreferences(sender)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        (NSApp.delegate as? AppDelegate)?.unregisterViewer(self)
    }
}
