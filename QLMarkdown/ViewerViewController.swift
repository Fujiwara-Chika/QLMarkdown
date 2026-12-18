//
//  ViewerViewController.swift
//  QLMarkdown
//
//  Markdown document viewer backed by the existing cmark-gfm renderer.
//

import Cocoa
@preconcurrency import WebKit
import OSLog

final class ViewerViewController: NSViewController, WKNavigationDelegate, WKUIDelegate, NSMenuItemValidation, NSSearchFieldDelegate {
    /// Viewer-only CSS: keeps the table-of-contents sidebar visible at any window width
    /// so the Contents toolbar toggle always has a visible effect.
    private static let viewerCSS = """
    .viewer-message {
        padding: 2rem;
    }
    @media (max-width: 1150px) {
        .toc-sidebar {
            display: block;
        }
        .toc-main {
            padding-left: 1.5em;
        }
    }
    """

    private(set) var fileURL: URL?
    private(set) var markdownURL: URL?

    private(set) var webView: WKWebView!
    private var emptyStateView: NSView!

    private var findBar: NSVisualEffectView!
    private var findField: NSSearchField!
    private var findStatus: NSTextField!

    private var zoomLevel: CGFloat = 1.0
    private var lastHTML: String?
    private var pendingScrollRestore: CGFloat?

    /// Viewer-only sidebar preference. Kept separate from `Settings.tableOfContentsOption`
    /// so the original Quick Look extension defaults and behavior remain unchanged.
    private var showsTOC: Bool {
        if let value = UserDefaults.standard.object(forKey: "viewer-shows-toc") as? Bool {
            return value
        }
        return true
    }

    private var fileSource: DispatchSourceFileSystemObject?
    private var pendingReload: DispatchWorkItem?

    deinit {
        pendingReload?.cancel()
        fileSource?.cancel()
        DistributedNotificationCenter.default().removeObserver(self)
    }

    // MARK: - View construction

    override func loadView() {
        let root = ViewerDropView(frame: NSRect(x: 0, y: 0, width: 960, height: 760))
        root.onDrop = { [weak self] urls in
            self?.handleDroppedFiles(urls)
        }
        self.view = root

        let configuration = WKWebViewConfiguration()
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.isHidden = true
        root.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.topAnchor.constraint(equalTo: root.topAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        emptyStateView = makeEmptyStateView()
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(emptyStateView)
        NSLayoutConstraint.activate([
            emptyStateView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])

        findBar = makeFindBar()
        findBar.isHidden = true
        root.addSubview(findBar)
        NSLayoutConstraint.activate([
            findBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            findBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let path = Settings.shared.getHighlightSupportPath() {
            cmark_syntax_highlight_init("\(path)/".cString(using: .utf8))
        }
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(settingsDidChangeNotification(_:)),
            name: .QLMarkdownSettingsUpdated,
            object: nil
        )
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateWindowChrome()
    }

    private func makeEmptyStateView() -> NSView {
        let container = NSView()

        let imageView = NSImageView()
        let symbol = NSImage(systemSymbolName: "doc.text", accessibilityDescription: "Markdown document")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 56, weight: .regular))
        imageView.image = symbol
        imageView.contentTintColor = .tertiaryLabelColor
        imageView.imageScaling = .scaleNone

        let title = NSTextField(labelWithString: NSLocalizedString("Open a Markdown File", comment: "Viewer empty state title"))
        title.font = NSFont.systemFont(ofSize: 24, weight: .semibold)
        title.alignment = .center

        let subtitle = NSTextField(labelWithString: NSLocalizedString("Drag a .md file here, or press ⌘O to browse.", comment: "Viewer empty state subtitle"))
        subtitle.font = NSFont.systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        subtitle.alignment = .center

        let openButton = NSButton(title: NSLocalizedString("Open…", comment: "Viewer empty state open button"), target: self, action: #selector(openFromEmptyState(_:)))
        openButton.bezelStyle = .rounded
        openButton.controlSize = .large

        let stack = NSStackView(views: [imageView, title, subtitle, openButton])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(18, after: subtitle)
        stack.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    private func makeFindBar() -> NSVisualEffectView {
        let bar = NSVisualEffectView()
        bar.material = .headerView
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 8
        bar.layer?.masksToBounds = true
        bar.translatesAutoresizingMaskIntoConstraints = false

        findField = NSSearchField()
        findField.placeholderString = NSLocalizedString("Find in document", comment: "Find bar placeholder")
        findField.delegate = self
        findField.font = NSFont.systemFont(ofSize: 13)
        findField.widthAnchor.constraint(equalToConstant: 210).isActive = true

        findStatus = NSTextField(labelWithString: "")
        findStatus.font = NSFont.systemFont(ofSize: 11)
        findStatus.textColor = .secondaryLabelColor
        findStatus.alignment = .right
        findStatus.setContentHuggingPriority(.required, for: .horizontal)

        let previousButton = NSButton(image: NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Previous Match")!, target: self, action: #selector(performFindPanelAction(_:)))
        previousButton.isBordered = false
        previousButton.tag = 3
        previousButton.toolTip = NSLocalizedString("Previous Match", comment: "")

        let nextButton = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Next Match")!, target: self, action: #selector(performFindPanelAction(_:)))
        nextButton.isBordered = false
        nextButton.tag = 2
        nextButton.toolTip = NSLocalizedString("Next Match", comment: "")

        let closeButton = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Find Bar")!, target: self, action: #selector(hideFindBar(_:)))
        closeButton.isBordered = false
        closeButton.toolTip = NSLocalizedString("Close", comment: "")

        let stack = NSStackView(views: [findField, findStatus, previousButton, nextButton, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: bar.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -6),
        ])
        return bar
    }

    // MARK: - Document loading

    /// Load and display a Markdown document.
    func load(fileURL url: URL) {
        stopWatching()
        let normalized = url.standardizedFileURL
        self.fileURL = normalized
        self.markdownURL = Settings.getMarkdownFile(from: normalized)
        emptyStateView.isHidden = true
        webView.isHidden = false
        hideFindBar(nil)
        updateWindowChrome()
        reloadDocument(preserveScroll: false)
        startWatching()
        NSDocumentController.shared.noteNewRecentDocumentURL(normalized)
    }

    private func makeRenderSettings() -> Settings {
        let settings = Settings()
        settings.update(from: Settings.shared)
        settings.tableOfContentsOption = showsTOC
        settings.about = false
        return settings
    }

    private func renderHTML(for fileURL: URL, markdownURL: URL) -> String {
        let settings = makeRenderSettings()
        var body: String

        if !FileManager.default.fileExists(atPath: markdownURL.path) {
            body = messageBody(
                title: NSLocalizedString("File Not Found", comment: "Viewer error title"),
                message: markdownURL.path
            )
        } else if let data = FileManager.default.contents(atPath: markdownURL.path), String(data: data, encoding: .utf8) == nil {
            body = messageBody(
                title: NSLocalizedString("Unsupported Text Encoding", comment: "Viewer error title"),
                message: NSLocalizedString("The file is not valid UTF-8 text.", comment: "Viewer error message")
            )
        } else {
            do {
                body = try settings.render(file: markdownURL, baseDir: markdownURL.deletingLastPathComponent().path)
            } catch {
                os_log("Unable to render %{public}@: %{public}@", log: OSLog.rendering, type: .error, markdownURL.path, error.localizedDescription)
                body = messageBody(
                    title: NSLocalizedString("Unable to Render", comment: "Viewer error title"),
                    message: error.localizedDescription
                )
            }
        }

        let html = settings.getCompleteHTML(title: fileURL.lastPathComponent, body: body, extraCSS: Self.viewerCSS)
        return html
    }

    private func messageBody(title: String, message: String) -> String {
        let escape: (String) -> String = { s in
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        return "<article class='markdown-body'><div class='viewer-message'><h1>\(escape(title))</h1><p>\(escape(message))</p></div></article>"
    }

    /// Re-render the current document, optionally keeping the scroll position.
    func reloadDocument(preserveScroll: Bool) {
        guard let fileURL, let markdownURL else { return }
        if preserveScroll {
            webView.evaluateJavaScript("window.scrollY") { [weak self] value, _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pendingScrollRestore = (value as? NSNumber).map { CGFloat($0.doubleValue) }
                    self.renderAndLoad(fileURL: fileURL, markdownURL: markdownURL)
                }
            }
        } else {
            pendingScrollRestore = nil
            renderAndLoad(fileURL: fileURL, markdownURL: markdownURL)
        }
    }

    private func renderAndLoad(fileURL: URL, markdownURL: URL) {
        let html = renderHTML(for: fileURL, markdownURL: markdownURL)
        lastHTML = html
        webView.loadHTMLString(html, baseURL: markdownURL.deletingLastPathComponent())
    }

    @objc private func settingsDidChangeNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.settingsDidChange()
        }
    }

    /// Refresh the document after settings were saved.
    func settingsDidChange() {
        updateWindowChrome()
        if fileURL != nil {
            reloadDocument(preserveScroll: true)
        }
    }

    private func updateWindowChrome() {
        guard let window = view.window else { return }
        switch Settings.shared.appearance {
        case .undefined:
            window.appearance = nil
        case .light:
            window.appearance = NSAppearance(named: .aqua)
        case .dark:
            window.appearance = NSAppearance(named: .darkAqua)
        }
        if let fileURL {
            window.title = fileURL.lastPathComponent
            window.subtitle = fileURL.deletingLastPathComponent().lastPathComponent
            window.representedURL = fileURL
        } else {
            window.title = NSLocalizedString("Markdown Viewer", comment: "Viewer window title")
            window.subtitle = ""
            window.representedURL = nil
        }
        webView.underPageBackgroundColor = window.backgroundColor
        (window.windowController as? ViewerWindowController)?.refreshToolbar()
    }

    // MARK: - File watching

    private func startWatching() {
        stopWatching()
        guard let url = markdownURL else { return }
        let fd = open(FileManager.default.fileSystemRepresentation(withPath: url.path), O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .all, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.fileSource?.cancel()
            self.fileSource = nil
            self.scheduleReloadFromDisk(retriesLeft: 12)
        }
        source.setCancelHandler {
            close(fd)
        }
        fileSource = source
        source.resume()
    }

    private func stopWatching() {
        pendingReload?.cancel()
        pendingReload = nil
        fileSource?.cancel()
        fileSource = nil
    }

    private func scheduleReloadFromDisk(retriesLeft: Int) {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let markdownURL = self.markdownURL else { return }
            if FileManager.default.fileExists(atPath: markdownURL.path) {
                self.reloadDocument(preserveScroll: true)
                self.startWatching()
            } else if retriesLeft > 0 {
                self.scheduleReloadFromDisk(retriesLeft: retriesLeft - 1)
            } else {
                self.reloadDocument(preserveScroll: false)
                self.startWatching()
            }
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func handleDroppedFiles(_ urls: [URL]) {
        guard let appDelegate = NSApp.delegate as? AppDelegate else { return }
        if fileURL == nil, let first = urls.first {
            load(fileURL: first)
            _ = appDelegate.open(urls: Array(urls.dropFirst()))
        } else {
            _ = appDelegate.open(urls: urls)
        }
    }

    // MARK: - Actions

    @objc private func openFromEmptyState(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.openDocument(sender)
    }

    @IBAction func reloadMarkdown(_ sender: Any?) {
        guard fileURL != nil else { return }
        startWatching()
        reloadDocument(preserveScroll: true)
    }

    @IBAction func toggleTOC(_ sender: Any?) {
        guard fileURL != nil else { return }
        UserDefaults.standard.set(!showsTOC, forKey: "viewer-shows-toc")
        reloadDocument(preserveScroll: true)
    }

    @IBAction func revealInFinder(_ sender: Any?) {
        guard let fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    @IBAction func exportPreview(_ sender: Any?) {
        guard let fileURL else { return }
        let html = lastHTML ?? renderHTML(for: fileURL, markdownURL: markdownURL ?? fileURL)
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.showsTagField = false
        panel.allowedContentTypes = [.html]
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = fileURL.deletingPathExtension().lastPathComponent + ".html"
        panel.begin { [weak self] response in
            guard response == .OK, let dst = panel.url else { return }
            do {
                try html.write(to: dst, atomically: true, encoding: .utf8)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = NSLocalizedString("Unable to export the HTML preview!", comment: "")
                alert.addButton(withTitle: NSLocalizedString("Close", comment: "Close button")).keyEquivalent = "\u{1b}"
                if let window = self?.view.window {
                    alert.beginSheetModal(for: window, completionHandler: nil)
                } else {
                    alert.runModal()
                }
            }
        }
    }

    @IBAction func printPreview(_ sender: Any?) {
        guard fileURL != nil, let window = view.window else { return }
        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.orientation = .portrait

        let operation = webView.printOperation(with: printInfo)
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.view?.frame = webView.bounds
        operation.jobTitle = window.title
        operation.canSpawnSeparateThread = true
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    // MARK: - Zoom

    @IBAction func zoomIn(_ sender: Any?) {
        setZoom(zoomLevel + 0.1)
    }

    @IBAction func zoomOut(_ sender: Any?) {
        setZoom(zoomLevel - 0.1)
    }

    @IBAction func zoomActualSize(_ sender: Any?) {
        setZoom(1.0)
    }

    private func setZoom(_ value: CGFloat) {
        let clamped = min(3.0, max(0.5, value))
        zoomLevel = (clamped * 10).rounded() / 10
        webView.pageZoom = zoomLevel
    }

    // MARK: - Find bar

    @IBAction func performFindPanelAction(_ sender: Any?) {
        let tag: Int
        if let item = sender as? NSMenuItem {
            tag = item.tag
        } else if let control = sender as? NSControl {
            tag = control.tag
        } else {
            tag = 0
        }
        switch tag {
        case 1:
            showFindBar()
        case 2:
            runFind(query: findField.stringValue, backwards: false)
        case 3:
            runFind(query: findField.stringValue, backwards: true)
        default:
            showFindBar()
        }
    }

    private func showFindBar() {
        guard fileURL != nil else { return }
        findBar.isHidden = false
        view.window?.makeFirstResponder(findField)
        if !findField.stringValue.isEmpty {
            findField.selectText(nil)
        }
    }

    @objc func hideFindBar(_ sender: Any?) {
        findBar.isHidden = true
        view.window?.makeFirstResponder(webView)
    }

    private func runFind(query: String, backwards: Bool, resetSelection: Bool = false) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, fileURL != nil else {
            findStatus.stringValue = ""
            return
        }
        if resetSelection {
            webView.evaluateJavaScript("window.getSelection().removeAllRanges();") { [weak self] _, _ in
                self?.runFind(query: trimmed, backwards: false, resetSelection: false)
            }
            return
        }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = false
        configuration.wraps = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await self.webView.find(trimmed, configuration: configuration)
                self.findStatus.stringValue = result.matchFound ? "" : NSLocalizedString("Not Found", comment: "Find bar status")
                if !result.matchFound {
                    NSSound.beep()
                }
            } catch {
                self.findStatus.stringValue = NSLocalizedString("Not Found", comment: "Find bar status")
                NSSound.beep()
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        runFind(query: findField.stringValue, backwards: false, resetSelection: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            hideFindBar(nil)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            runFind(query: findField.stringValue, backwards: false)
            return true
        }
        if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
            runFind(query: findField.stringValue, backwards: true)
            return true
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            runFind(query: findField.stringValue, backwards: false)
            return true
        }
        return false
    }

    override func cancelOperation(_ sender: Any?) {
        if findBar?.isHidden == false {
            hideFindBar(sender)
        } else {
            super.cancelOperation(sender)
        }
    }

    // MARK: - Menu validation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(reloadMarkdown(_:)), #selector(exportPreview(_:)), #selector(printPreview(_:)), #selector(revealInFinder(_:)):
            return fileURL != nil
        case #selector(toggleTOC(_:)):
            menuItem.title = showsTOC
                ? NSLocalizedString("Hide Contents Sidebar", comment: "View menu item")
                : NSLocalizedString("Show Contents Sidebar", comment: "View menu item")
            menuItem.state = showsTOC ? .on : .off
            return fileURL != nil
        case #selector(zoomIn(_:)):
            return fileURL != nil && zoomLevel < 3.0
        case #selector(zoomOut(_:)):
            return fileURL != nil && zoomLevel > 0.5
        case #selector(zoomActualSize(_:)):
            return fileURL != nil
        case #selector(performFindPanelAction(_:)):
            return fileURL != nil
        default:
            return true
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let y = pendingScrollRestore {
            pendingScrollRestore = nil
            if y > 0.5 {
                webView.evaluateJavaScript("window.scrollTo(0, \(y));", completionHandler: nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        os_log("Viewer navigation failed: %{public}@", log: OSLog.quickLookExtension, type: .error, error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        os_log("Viewer provisional navigation failed: %{public}@", log: OSLog.quickLookExtension, type: .error, error.localizedDescription)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        if let scheme = url.scheme?.lowercased(), scheme == "file" || scheme == "about" {
            if isSameDocumentAnchor(url) {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            let target = URL(fileURLWithPath: url.path).standardizedFileURL
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue && Settings.isMarkdownFile(target) {
                    _ = (NSApp.delegate as? AppDelegate)?.open(urls: [target])
                } else {
                    NSWorkspace.shared.open(target)
                }
            }
            return
        }

        decisionHandler(.cancel)
        openExternalURL(url)
    }

    private func isSameDocumentAnchor(_ url: URL) -> Bool {
        guard url.fragment != nil else { return false }
        let path = url.standardizedFileURL.path
        guard let markdownURL else { return true }
        let base = markdownURL.deletingLastPathComponent().standardizedFileURL.path
        return path.isEmpty || path == base || path == markdownURL.standardizedFileURL.path
    }

    private func openExternalURL(_ url: URL) {
        if Settings.isExternalSchemeAllowed(url) {
            NSWorkspace.shared.open(url)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("Open this link in another application?", comment: "")
        alert.informativeText = url.absoluteString
        alert.addButton(withTitle: NSLocalizedString("Open", comment: ""))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: ""))
        if let window = view.window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(url)
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            if let scheme = url.scheme?.lowercased(), scheme == "file" {
                let target = URL(fileURLWithPath: url.path).standardizedFileURL
                if Settings.isMarkdownFile(target) {
                    _ = (NSApp.delegate as? AppDelegate)?.open(urls: [target])
                } else {
                    NSWorkspace.shared.open(target)
                }
            } else {
                openExternalURL(url)
            }
        }
        return nil
    }
}

/// Root view accepting Markdown files dragged from Finder.
final class ViewerDropView: NSView {
    var onDrop: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    private func acceptedURLs(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
        return urls.filter { Settings.isMarkdownFile($0) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return acceptedURLs(from: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = acceptedURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}
