import AppKit
import WebKit
import UniformTypeIdentifiers

// MARK: - Document model

enum DocKind: String {
    case diff, markdown, text

    static let diffExtensions: Set<String> = ["diff", "patch"]
    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdx"]

    static func detect(url: URL?, text: String) -> DocKind {
        if let ext = url?.pathExtension.lowercased() {
            if diffExtensions.contains(ext) { return .diff }
            if markdownExtensions.contains(ext) { return .markdown }
        }
        let head = String(text.prefix(20_000))
        if head.hasPrefix("diff --git ") || head.contains("\ndiff --git ")
            || head.range(of: #"(^|\n)--- [^\n]*\n\+\+\+ [^\n]*\n@@ "#, options: .regularExpression) != nil {
            return .diff
        }
        return .text
    }
}

enum DiffMode: String {
    case sideBySide = "side-by-side"
    case inline = "line-by-line"

    static var preferred: DiffMode {
        get { DiffMode(rawValue: UserDefaults.standard.string(forKey: "diffMode") ?? "") ?? .sideBySide }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "diffMode") }
    }
}

enum Appearance: Int {
    case system = 0, light, dark

    static var preferred: Appearance {
        get { Appearance(rawValue: UserDefaults.standard.integer(forKey: "appearance")) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "appearance"); apply() }
    }

    static func apply() {
        switch preferred {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

enum Zoom {
    static let steps: [CGFloat] = [0.75, 0.85, 1.0, 1.1, 1.25, 1.4, 1.6, 1.8, 2.0]
    static var level: CGFloat {
        get { let v = UserDefaults.standard.double(forKey: "zoom"); return v > 0 ? CGFloat(v) : 1.0 }
        set { UserDefaults.standard.set(Double(newValue), forKey: "zoom")
              NotificationCenter.default.post(name: changed, object: nil) }
    }
    static let changed = Notification.Name("DiffMarkZoomChanged")
}

func readText(_ url: URL) throws -> (String, String.Encoding) {
    let data = try Data(contentsOf: url)
    if let s = String(data: data, encoding: .utf8) { return (s, .utf8) }
    if let s = String(data: data, encoding: .utf16) { return (s, .utf16) }
    return (String(decoding: data, as: UTF8.self), .isoLatin1)
}

// MARK: - File watcher (survives atomic saves by editors)

final class FileWatcher {
    private var source: DispatchSourceFileSystemObject?
    private let url: URL
    private let onChange: () -> Void

    init(url: URL, onChange: @escaping () -> Void) {
        self.url = url
        self.onChange = onChange
        start()
    }

    private func start() {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start() }
            return
        }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self, let s = self.source else { return }
            let flags = s.data
            if flags.contains(.delete) || flags.contains(.rename) {
                s.cancel()
                self.source = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.start()
                    self?.onChange()
                }
            } else {
                self.onChange()
            }
        }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }

    func stop() {
        source?.cancel()
        source = nil
    }

    deinit { stop() }
}

/// WKUserContentController keeps its handler alive; this breaks the cycle.
final class MessageProxy: NSObject, WKScriptMessageHandler {
    weak var owner: ViewerController?
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        owner?.received(body)
    }
}

// MARK: - Viewer window (one tab = one window)

enum MailSubject {
    static let maxURLLength = 7500

    static func from(text: String, kind: DocKind, fallback: String) -> String {
        if kind == .diff, let s = patchSubject(text) { return s }
        if kind == .markdown, let h = firstHeading(text) { return h }
        return fallback
    }

    static func patchSubject(_ text: String) -> String? {
        var lines = text.components(separatedBy: "\n").prefix(60).map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        guard let i = lines.firstIndex(where: { $0.hasPrefix("Subject:") }) else { return nil }
        var value = String(lines[i].dropFirst("Subject:".count))
        lines = Array(lines[(i + 1)...])
        for l in lines {
            guard let c = l.first, c == " " || c == "\t" else { break }
            value += l
        }
        var s = decodeEncodedWords(value).trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("["), let close = s.firstIndex(of: "]"), s[s.startIndex...close].uppercased().contains("PATCH") {
            s = String(s[s.index(after: close)...]).trimmingCharacters(in: .whitespaces)
        }
        return s.isEmpty ? nil : s
    }

    static func firstHeading(_ text: String) -> String? {
        for l in text.components(separatedBy: "\n").prefix(80) where l.hasPrefix("# ") {
            let h = l.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if !h.isEmpty { return h }
        }
        return nil
    }

    // RFC 2047 encoded words, as git format-patch writes them for non-ASCII subjects.
    static func decodeEncodedWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        let re = try! NSRegularExpression(pattern: "=\\?([^?]+)\\?([QqBb])\\?([^?]*)\\?=(\\s+(?==\\?))?")
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let charset = ns.substring(with: m.range(at: 1))
            let mode = ns.substring(with: m.range(at: 2)).uppercased()
            let payload = ns.substring(with: m.range(at: 3))
            var data: Data?
            if mode == "B" {
                data = Data(base64Encoded: payload)
            } else {
                var bytes: [UInt8] = []
                var it = Array(payload.utf8)[...]
                while let b = it.popFirst() {
                    if b == UInt8(ascii: "_") { bytes.append(0x20) }
                    else if b == UInt8(ascii: "="), it.count >= 2,
                            let v = UInt8(String(decoding: it.prefix(2), as: UTF8.self), radix: 16) {
                        bytes.append(v); it = it.dropFirst(2)
                    } else { bytes.append(b) }
                }
                data = Data(bytes)
            }
            let cfEnc = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            let enc = cfEnc == kCFStringEncodingInvalidId ? String.Encoding.utf8
                : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEnc))
            out += data.flatMap { String(data: $0, encoding: enc) } ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}

final class ViewerController: NSWindowController, NSWindowDelegate, WKNavigationDelegate, NSToolbarDelegate, NSTextViewDelegate, NSSearchFieldDelegate {
    private(set) var url: URL?
    private var titleOverride: String?
    private var text: String
    private var encoding: String.Encoding = .utf8
    private var kind: DocKind
    private var mode: DiffMode = DiffMode.preferred
    private var pageLoaded = false
    private var watcher: FileWatcher?
    private var reloadPending = false
    private var previewWork: DispatchWorkItem?
    private var didPlaceDivider = false
    private(set) var series: PatchSeries?
    private var folderWatcher: FileWatcher?
    private var ignoreWhitespace = false
    private var applyResult: [String: Any]?
    private var applyRun = 0
    private let split = NSSplitView()

    private let webView: WKWebView
    private let editorScroll: NSScrollView
    private let editorPane = NSStackView()
    private let formatBar = NSStackView()
    private let editor: NSTextView
    private(set) var isEditing = false

    private weak var modeControl: NSSegmentedControl?
    private weak var editButton: NSButton?
    private weak var searchField: NSSearchField?
    private weak var whitespaceButton: NSButton?
    private weak var applyButton: NSButton?

    private static let modeID = NSToolbarItem.Identifier("mode")
    private static let editID = NSToolbarItem.Identifier("edit")
    private static let searchID = NSToolbarItem.Identifier("search")
    private static let copyID = NSToolbarItem.Identifier("copy")
    private static let mailID = NSToolbarItem.Identifier("mail")
    private static let sidebarID = NSToolbarItem.Identifier("sidebar")
    private static let whitespaceID = NSToolbarItem.Identifier("whitespace")
    private static let applyID = NSToolbarItem.Identifier("apply")

    static var sidebarVisible: Bool {
        get { UserDefaults.standard.object(forKey: "sidebar") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sidebar") }
    }

    init(url: URL?, text: String, encoding: String.Encoding, title: String? = nil, series: PatchSeries? = nil) {
        self.url = url
        self.text = text
        self.encoding = encoding
        self.titleOverride = title
        self.series = series
        self.kind = DocKind.detect(url: url, text: text)

        let config = WKWebViewConfiguration()
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        let proxy = MessageProxy()
        config.userContentController.add(proxy, name: "dm")
        webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")

        editorScroll = NSTextView.scrollableTextView()
        editor = editorScroll.documentView as! NSTextView

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1300, height: 850),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "DiffMark"
        window.minSize = NSSize(width: 500, height: 300)
        window.titlebarSeparatorStyle = .automatic
        super.init(window: window)
        proxy.owner = self
        window.delegate = self

        setUpContent()
        setUpToolbar()
        updateTitle()
        applyZoom()
        NotificationCenter.default.addObserver(self, selector: #selector(zoomChanged), name: Zoom.changed, object: nil)
        loadPage()
        startWatching()
        watchFolder()
    }

    @objc private func zoomChanged() { applyZoom() }

    private func applyZoom() {
        webView.pageZoom = Zoom.level
        editor.font = NSFont.monospacedSystemFont(ofSize: 12.5 * Zoom.level, weight: .regular)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Setup

    private func setUpContent() {
        guard let window else { return }
        webView.navigationDelegate = self
        split.isVertical = true
        split.dividerStyle = .thin
        buildFormatBar()
        editorPane.orientation = .vertical
        editorPane.spacing = 0
        editorPane.alignment = .leading
        editorPane.addArrangedSubview(formatBar)
        editorPane.addArrangedSubview(editorScroll)
        formatBar.widthAnchor.constraint(equalTo: editorPane.widthAnchor).isActive = true
        editorScroll.widthAnchor.constraint(equalTo: editorPane.widthAnchor).isActive = true
        editorPane.isHidden = true
        split.addArrangedSubview(editorPane)
        split.addArrangedSubview(webView)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        editorScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(editorScrolled),
                                               name: NSView.boundsDidChangeNotification, object: editorScroll.contentView)

        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.textContainerInset = NSSize(width: 14, height: 12)
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.smartInsertDeleteEnabled = false
        editor.delegate = self
        setLineWrap(false)

        window.contentView = split
    }

    private func setUpToolbar() {
        let toolbar = NSToolbar(identifier: "DiffMarkToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window?.toolbar = toolbar
        window?.toolbarStyle = .unified
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.sidebarID, Self.modeID, Self.whitespaceID, .flexibleSpace, Self.applyID, Self.copyID, Self.mailID, Self.editID, Self.searchID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Self.modeID:
            let seg = NSSegmentedControl(images: [
                NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Side by Side")!,
                NSImage(systemSymbolName: "rectangle", accessibilityDescription: "Inline")!,
            ], trackingMode: .selectOne, target: self, action: #selector(modeChanged(_:)))
            seg.setLabel("Side by Side", forSegment: 0)
            seg.setLabel("Inline", forSegment: 1)
            seg.setImageScaling(.scaleProportionallyDown, forSegment: 0)
            seg.setImageScaling(.scaleProportionallyDown, forSegment: 1)
            seg.segmentStyle = .automatic
            seg.setToolTip("Side by side (⌘1)", forSegment: 0)
            seg.setToolTip("Inline, one column (⌘2)", forSegment: 1)
            modeControl = seg
            item.view = seg
            item.label = "Diff Mode"
        case Self.editID:
            let b = NSButton(title: "Edit", image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Edit")!,
                             target: self, action: #selector(toggleEditing(_:)))
            b.setButtonType(.pushOnPushOff)
            b.bezelStyle = .toolbar
            b.imagePosition = .imageLeading
            b.toolTip = "Turn editing on or off (⌘E). Off by default."
            editButton = b
            item.view = b
            item.label = "Edit"
        case Self.sidebarID:
            setUp(item, "sidebar.left", "Sidebar", "Show or hide the sidebar (⌥⌘S)", #selector(toggleSidebar(_:)))
        case Self.whitespaceID:
            let b = setUp(item, "space", "Ignore Whitespace", "Hide changes that are only spaces and indents (⌘3)", #selector(toggleWhitespace(_:)))
            b.setButtonType(.pushOnPushOff)
            whitespaceButton = b
        case Self.applyID:
            applyButton = setUp(item, "checkmark.seal", "Check If It Applies",
                                "Check if this patch applies to a folder (⌥⌘A)", #selector(checkApply(_:)))
        case Self.copyID:
            setUp(item, "doc.on.doc", "Copy All", "Copy the whole file to the clipboard (⌥⌘C)", #selector(copyAll(_:)))
        case Self.mailID:
            setUp(item, "envelope", "Gmail", "Open a Gmail draft with this file (⇧⌘M)", #selector(sendWithGmail(_:)))
        case Self.searchID:
            let s = NSSearchField()
            s.placeholderString = "Find"
            s.sendsWholeSearchString = true
            s.target = self
            s.action = #selector(searchSubmitted(_:))
            s.delegate = self
            s.widthAnchor.constraint(equalToConstant: 220).isActive = true
            searchField = s
            item.view = s
            item.label = "Find"
        default:
            return nil
        }
        refreshControls()
        return item
    }

    @discardableResult
    private func setUp(_ item: NSToolbarItem, _ symbol: String, _ label: String, _ tip: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!, target: self, action: action)
        b.bezelStyle = .toolbar
        b.toolTip = tip
        item.view = b
        item.label = label
        let menu = NSMenuItem(title: label, action: action, keyEquivalent: "")
        menu.target = self
        item.menuFormRepresentation = menu
        return b
    }

    private func refreshControls() {
        whitespaceButton?.state = ignoreWhitespace ? .on : .off
        whitespaceButton?.isEnabled = kind == .diff && !isEditing
        applyButton?.isEnabled = kind == .diff && !isEditing
        modeControl?.selectedSegment = (mode == .sideBySide) ? 0 : 1
        modeControl?.isEnabled = (kind == .diff) && !isEditing
        editButton?.state = isEditing ? .on : .off
        editButton?.image = NSImage(systemSymbolName: isEditing ? "pencil" : "lock.fill", accessibilityDescription: "Edit")
        editButton?.contentTintColor = isEditing ? .systemOrange : nil
    }

    private func updateTitle() {
        let name = titleOverride ?? url?.lastPathComponent ?? "Untitled"
        window?.title = isEditing ? "\(name) — editing" : name
        window?.representedURL = url
        window?.tab.title = series?.folder.lastPathComponent ?? name
    }

    // MARK: Page

    private func loadPage() {
        guard let page = Bundle.main.url(forResource: "viewer", withExtension: "html", subdirectory: "web") else {
            NSLog("DiffMark: viewer.html is missing from the bundle")
            return
        }
        webView.loadFileURL(page, allowingReadAccessTo: URL(fileURLWithPath: "/"))
    }

    private func render() {
        guard pageLoaded else { return }
        var payload: [String: Any] = [
            "kind": kind.rawValue,
            "text": text,
            "mode": mode.rawValue,
            "key": url?.path ?? (titleOverride ?? "untitled"),
            "sidebar": Self.sidebarVisible && !isEditing,
            "ignoreWhitespace": ignoreWhitespace,
        ]
        if let series { payload["series"] = series.payload(selected: url) }
        if let applyResult { payload["apply"] = applyResult }
        if let dir = url?.deletingLastPathComponent() {
            payload["baseHref"] = dir.absoluteString
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.DM.render(\(json))") { _, error in
            if let error { NSLog("DiffMark render: \(error)") }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageLoaded = true
        render()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let target = action.request.url else { return decisionHandler(.cancel) }
        let page = Bundle.main.url(forResource: "viewer", withExtension: "html", subdirectory: "web")
        if !pageLoaded || (target.isFileURL && target.path == page?.path) {
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)
        guard action.navigationType == .linkActivated else { return }
        if target.isFileURL {
            let ext = target.pathExtension.lowercased()
            if DocKind.diffExtensions.contains(ext) || DocKind.markdownExtensions.contains(ext) {
                AppDelegate.shared.open(urls: [target])
            } else {
                NSWorkspace.shared.open(target)
            }
        } else if let scheme = target.scheme, ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(target)
        }
    }

    // MARK: Actions

    @objc func modeChanged(_ sender: NSSegmentedControl) {
        setMode(sender.selectedSegment == 0 ? .sideBySide : .inline)
    }

    @objc func zoomIn(_ sender: Any?) { stepZoom(+1) }
    @objc func zoomOut(_ sender: Any?) { stepZoom(-1) }
    @objc func actualSize(_ sender: Any?) { Zoom.level = 1.0 }

    private func stepZoom(_ d: Int) {
        let i = Zoom.steps.firstIndex { $0 >= Zoom.level - 0.001 } ?? 2
        Zoom.level = Zoom.steps[max(0, min(Zoom.steps.count - 1, i + d))]
    }

    @objc func showSideBySide(_ sender: Any?) { setMode(.sideBySide) }
    @objc func showInline(_ sender: Any?) { setMode(.inline) }

    private func setMode(_ m: DiffMode) {
        mode = m
        DiffMode.preferred = m
        refreshControls()
        guard kind == .diff, pageLoaded else { return }
        webView.evaluateJavaScript("window.DM.setMode('\(m.rawValue)')", completionHandler: nil)
    }

    private func js(_ call: String) {
        guard pageLoaded else { return }
        webView.evaluateJavaScript("window.DM." + call, completionHandler: nil)
    }

    @objc func toggleSidebar(_ sender: Any?) {
        Self.sidebarVisible.toggle()
        for c in AppDelegate.shared.controllers where !c.isEditing { c.js("setSidebar(\(Self.sidebarVisible))") }
    }

    @objc func toggleWhitespace(_ sender: Any?) {
        ignoreWhitespace.toggle()
        refreshControls()
        js("setIgnoreWhitespace(\(ignoreWhitespace))")
    }

    func received(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "selectPatch": if let i = message["index"] as? Int { selectPatch(i) }
        case "chooseRepo": chooseRepo()
        case "closeApply": setApplyResult(nil)
        default: break
        }
    }

    // MARK: Patch series

    @discardableResult
    private func selectPatch(_ i: Int) -> Bool {
        guard let series, series.items.indices.contains(i), series.items[i].url != url else { return true }
        guard confirmDiscard() else { return false }
        do {
            let target = series.items[i].url
            let (t, enc) = try readText(target)
            if isEditing { window?.isDocumentEdited = false; setEditing(false) }
            text = t
            encoding = enc
            url = target
            window?.isDocumentEdited = false
            applyRun += 1
            applyResult = nil
            watcher?.stop()
            startWatching()
            updateTitle()
            render()
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    private func stepPatch(_ d: Int) {
        guard let series, let i = series.items.firstIndex(where: { $0.url == url }) else { return }
        selectPatch(i + d)
    }

    @objc func nextPatch(_ sender: Any?) { stepPatch(1) }
    @objc func previousPatch(_ sender: Any?) { stepPatch(-1) }

    private func watchFolder() {
        guard let folder = series?.folder else { return }
        folderWatcher = FileWatcher(url: folder) { [weak self] in self?.rescanSeries() }
    }

    private func rescanSeries() {
        guard let folder = series?.folder else { return }
        let fresh = PatchSeries(folder: folder)
        guard !fresh.items.isEmpty else { return }
        series = fresh
        if !fresh.items.contains(where: { $0.url == url }) && window?.isDocumentEdited != true { selectPatch(0) }
        else if !isEditing { render() }
    }

    // MARK: Apply check

    private static var lastRepo: URL? {
        get { UserDefaults.standard.string(forKey: "applyFolder").map { URL(fileURLWithPath: $0) } }
        set { UserDefaults.standard.set(newValue?.path, forKey: "applyFolder") }
    }

    private func setApplyResult(_ r: [String: Any]?) {
        applyResult = r
        guard let r, let data = try? JSONSerialization.data(withJSONObject: r) else { return js("setApply(null)") }
        js("setApply(\(String(decoding: data, as: UTF8.self)))")
    }

    @objc func checkApply(_ sender: Any?) {
        guard kind == .diff, !isEditing else { return }
        var isDir: ObjCBool = false
        if let repo = Self.lastRepo, FileManager.default.fileExists(atPath: repo.path, isDirectory: &isDir), isDir.boolValue {
            runApplyCheck(repo)
        } else {
            chooseRepo()
        }
    }

    @objc func chooseApplyFolder(_ sender: Any?) { chooseRepo() }

    private func chooseRepo() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = Self.lastRepo
        panel.prompt = "Check"
        panel.message = "Select the repository folder. DiffMark only reads it."
        panel.beginSheetModal(for: window) { [weak self] r in
            guard r == .OK, let u = panel.url else { return }
            Self.lastRepo = u
            self?.runApplyCheck(u)
        }
    }

    private func runApplyCheck(_ repo: URL) {
        var patches = [ApplyCheck.Patch(name: url?.lastPathComponent ?? "This patch", text: text)]
        if let series {
            patches = series.items.compactMap { item in
                if item.url == url { return .init(name: item.url.lastPathComponent, text: text) }
                return (try? readText(item.url)).map { .init(name: item.url.lastPathComponent, text: $0.0) }
            }
        }
        applyRun += 1
        let run = applyRun
        setApplyResult(["status": "running", "title": "Checking…", "detail": repo.path])
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (failed, result) = ApplyCheck.check(patches, folder: repo)
            DispatchQueue.main.async {
                guard let self, self.applyRun == run else { return }
                if let failed, let i = self.series?.items.firstIndex(where: { $0.url.lastPathComponent == patches[failed].name }) {
                    self.selectPatch(i)
                }
                self.setApplyResult(result)
            }
        }
    }

    // MARK: PDF

    @objc func exportPDF(_ sender: Any?) {
        guard kind == .markdown, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (url?.deletingPathExtension().lastPathComponent ?? "Untitled") + ".pdf"
        panel.beginSheetModal(for: window) { [weak self] r in
            guard let self, r == .OK, let target = panel.url else { return }
            PDFExport.start(text: self.currentText, source: self.url, to: target) { ok in
                if ok { return NSWorkspace.shared.activateFileViewerSelecting([target]) }
                let a = NSAlert()
                a.messageText = "DiffMark could not make the PDF."
                a.runModal()
            }
        }
    }

    // MARK: Editing

    @objc func toggleEditing(_ sender: Any?) {
        setEditing(!isEditing)
    }

    /// Patches keep one line per line; Markdown wraps like prose.
    private func setLineWrap(_ wrap: Bool) {
        editor.isHorizontallyResizable = !wrap
        editorScroll.hasHorizontalScroller = !wrap
        editor.textContainer?.widthTracksTextView = wrap
        if wrap {
            editor.textContainer?.containerSize = NSSize(width: editorScroll.contentSize.width, height: .greatestFiniteMagnitude)
            editor.frame.size.width = editorScroll.contentSize.width
        } else {
            editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        }
    }

    private var livePreview: Bool { kind == .markdown }

    private func setEditing(_ on: Bool) {
        if on == isEditing { refreshControls(); return }
        isEditing = on
        if on {
            applyRun += 1
            applyResult = nil
            editor.string = text
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            editor.undoManager?.removeAllActions()
            setLineWrap(livePreview)
            formatBar.isHidden = kind != .markdown
            editorPane.isHidden = false
            webView.isHidden = !livePreview
            split.adjustSubviews()
            if livePreview && !split.isSubviewCollapsed(webView) {
                let w = split.bounds.width
                let pos = split.subviews[0].frame.width
                if !didPlaceDivider || pos < w * 0.2 || pos > w * 0.8 {
                    split.setPosition(w / 2, ofDividerAt: 0)
                    didPlaceDivider = true
                }
            }
            window?.makeFirstResponder(editor)
        } else {
            previewWork?.cancel()
            text = editor.string
            if url == nil || kind == .text { kind = DocKind.detect(url: url, text: text) }
            editorPane.isHidden = true
            webView.isHidden = false
            split.adjustSubviews()
            render()
        }
        if on && livePreview { render() }
        refreshControls()
        updateTitle()
    }

    func textDidChange(_ notification: Notification) {
        window?.isDocumentEdited = true
        guard livePreview else { return }
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isEditing else { return }
            self.text = self.editor.string
            self.render()
        }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    @objc private func editorScrolled() {
        guard isEditing, livePreview, pageLoaded else { return }
        let clip = editorScroll.contentView
        let maxY = max(1, (editorScroll.documentView?.frame.height ?? 1) - clip.bounds.height)
        let ratio = min(1, max(0, clip.bounds.origin.y / maxY))
        webView.evaluateJavaScript(
            "window.scrollTo(0, \(ratio) * Math.max(0, document.documentElement.scrollHeight - window.innerHeight))",
            completionHandler: nil)
    }

    // MARK: Markdown formatting

    @objc func formatBold(_ sender: Any?) { wrapSelection("**", "**", placeholder: "bold") }
    @objc func formatItalic(_ sender: Any?) { wrapSelection("*", "*", placeholder: "italic") }
    @objc func formatCode(_ sender: Any?) { wrapSelection("`", "`", placeholder: "code") }
    @objc func formatLink(_ sender: Any?) { wrapSelection("[", "](https://)", placeholder: "text") }
    @objc func formatHeading(_ sender: Any?) { setHeading(2) }
    @objc func formatH1(_ sender: Any?) { setHeading(1) }
    @objc func formatH2(_ sender: Any?) { setHeading(2) }
    @objc func formatH3(_ sender: Any?) { setHeading(3) }
    @objc func formatStrike(_ sender: Any?) { wrapSelection("~~", "~~", placeholder: "text") }
    @objc func formatNumbered(_ sender: Any?) { prefixLines("1. ") }
    @objc func formatImage(_ sender: Any?) { wrapSelection("![", "](image.png)", placeholder: "description") }
    @objc func formatCodeBlock(_ sender: Any?) { wrapSelection("\n```\n", "\n```\n", placeholder: "code") }
    @objc func formatRule(_ sender: Any?) { insertBlock("\n---\n") }
    @objc func formatTable(_ sender: Any?) {
        insertBlock("\n| Column 1 | Column 2 | Column 3 |\n|----------|----------|----------|\n| text     | text     | text     |\n| text     | text     | text     |\n")
    }

    private func insertBlock(_ block: String) {
        guard isEditing, kind == .markdown else { return NSSound.beep() }
        let r = editor.selectedRange()
        let ns = editor.string as NSString
        let lineEnd = NSMaxRange(ns.lineRange(for: NSRange(location: r.location, length: 0)))
        let at = r.length > 0 ? r.location : lineEnd
        let needsBreak = at > 0 && ns.substring(with: NSRange(location: at - 1, length: 1)) != "\n"
        let text = (needsBreak ? "\n" : "") + block
        replace(NSRange(location: at, length: r.length > 0 ? r.length : 0), with: text,
                select: NSRange(location: at + (text as NSString).length, length: 0))
    }

    private func setHeading(_ level: Int) {
        guard isEditing, kind == .markdown else { return NSSound.beep() }
        let ns = editor.string as NSString
        let lines = ns.lineRange(for: editor.selectedRange())
        var block = ns.substring(with: lines)
        let trailing = block.hasSuffix("\n")
        if trailing { block.removeLast() }
        let marker = String(repeating: "#", count: level) + " "
        let out = block.components(separatedBy: "\n").map { line -> String in
            let stripped = line.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            return line.hasPrefix(marker) ? stripped : marker + stripped
        }.joined(separator: "\n") + (trailing ? "\n" : "")
        replace(lines, with: out, select: NSRange(location: lines.location, length: (out as NSString).length - (trailing ? 1 : 0)))
    }

    // MARK: Format bar (Markdown editing)

    private func buildFormatBar() {
        formatBar.orientation = .horizontal
        formatBar.spacing = 2
        formatBar.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        formatBar.wantsLayer = true
        formatBar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        func button(_ symbol: String, _ fallback: String, _ tip: String, _ action: Selector) -> NSButton {
            let b: NSButton
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) {
                b = NSButton(image: img, target: self, action: action)
            } else {
                b = NSButton(title: fallback, target: self, action: action)
            }
            b.bezelStyle = .accessoryBarAction
            b.isBordered = true
            b.showsBorderOnlyWhileMouseInside = true
            b.toolTip = tip
            b.setAccessibilityLabel(tip)
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
            b.heightAnchor.constraint(equalToConstant: 26).isActive = true
            return b
        }
        func text(_ title: String, _ tip: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .accessoryBarAction
            b.showsBorderOnlyWhileMouseInside = true
            b.font = .systemFont(ofSize: 12, weight: .semibold)
            b.toolTip = tip
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
            b.heightAnchor.constraint(equalToConstant: 26).isActive = true
            return b
        }
        func divider() -> NSView {
            let v = NSBox()
            v.boxType = .separator
            v.widthAnchor.constraint(equalToConstant: 1).isActive = true
            v.heightAnchor.constraint(equalToConstant: 18).isActive = true
            return v
        }
        let groups: [[NSView]] = [
            [text("H1", "Heading 1", #selector(formatH1(_:))),
             text("H2", "Heading 2  (⌥⌘H)", #selector(formatH2(_:))),
             text("H3", "Heading 3", #selector(formatH3(_:)))],
            [button("bold", "B", "Bold  (⌘B)", #selector(formatBold(_:))),
             button("italic", "I", "Italic  (⌘I)", #selector(formatItalic(_:))),
             button("strikethrough", "S", "Strikethrough", #selector(formatStrike(_:))),
             button("chevron.left.forwardslash.chevron.right", "<>", "Inline code  (⌘`)", #selector(formatCode(_:)))],
            [button("list.bullet", "•", "Bulleted list  (⌥⌘L)", #selector(formatBullet(_:))),
             button("list.number", "1.", "Numbered list", #selector(formatNumbered(_:))),
             button("checklist", "[ ]", "Task list  (⌥⌘T)", #selector(formatTask(_:))),
             button("text.quote", "\u{201C}", "Quote  (⌥⌘Q)", #selector(formatQuote(_:)))],
            [button("link", "Link", "Link  (⌘K)", #selector(formatLink(_:))),
             button("photo", "Img", "Image", #selector(formatImage(_:))),
             button("tablecells", "Tbl", "Table", #selector(formatTable(_:))),
             button("curlybraces", "{}", "Code block", #selector(formatCodeBlock(_:))),
             button("minus", "—", "Horizontal line", #selector(formatRule(_:)))],
        ]
        let lead = NSView()
        lead.widthAnchor.constraint(equalToConstant: 6).isActive = true
        formatBar.addArrangedSubview(lead)
        for (i, g) in groups.enumerated() {
            if i > 0 { formatBar.addArrangedSubview(divider()) }
            g.forEach { formatBar.addArrangedSubview($0) }
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        formatBar.addArrangedSubview(spacer)

        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        formatBar.addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: formatBar.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: formatBar.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: formatBar.bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 1),
        ])
    }
    @objc func formatBullet(_ sender: Any?) { prefixLines("- ") }
    @objc func formatTask(_ sender: Any?) { prefixLines("- [ ] ") }
    @objc func formatQuote(_ sender: Any?) { prefixLines("> ") }

    private func replace(_ range: NSRange, with str: String, select: NSRange) {
        guard editor.shouldChangeText(in: range, replacementString: str) else { return }
        editor.textStorage?.replaceCharacters(in: range, with: str)
        editor.didChangeText()
        editor.setSelectedRange(select)
    }

    private func wrapSelection(_ open: String, _ close: String, placeholder: String) {
        guard isEditing, kind == .markdown else { return NSSound.beep() }
        let r = editor.selectedRange()
        let ns = editor.string as NSString
        let inner = r.length > 0 ? ns.substring(with: r) : placeholder
        let o = (open as NSString).length
        replace(r, with: open + inner + close, select: NSRange(location: r.location + o, length: (inner as NSString).length))
    }

    private func prefixLines(_ prefix: String) {
        guard isEditing, kind == .markdown else { return NSSound.beep() }
        let ns = editor.string as NSString
        let lines = ns.lineRange(for: editor.selectedRange())
        let block = ns.substring(with: lines)
        var parts = block.components(separatedBy: "\n")
        let trailing = parts.last == ""
        if trailing { parts.removeLast() }
        let allHave = parts.allSatisfy { $0.hasPrefix(prefix) }
        parts = parts.map { allHave ? String($0.dropFirst(prefix.count)) : prefix + $0 }
        let out = parts.joined(separator: "\n") + (trailing ? "\n" : "")
        replace(lines, with: out, select: NSRange(location: lines.location, length: (out as NSString).length - (trailing ? 1 : 0)))
    }

    @objc func reloadDocument(_ sender: Any?) {
        guard let url else { render(); return }
        if window?.isDocumentEdited == true {
            let a = NSAlert()
            a.messageText = "Discard your changes and reload “\(url.lastPathComponent)” from disk?"
            a.addButton(withTitle: "Reload")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        reloadFromDisk(force: true)
    }

    private func reloadFromDisk(force: Bool) {
        guard let url else { return }
        if !force && window?.isDocumentEdited == true { return }
        guard let (t, enc) = try? readText(url) else { return }
        if t == text && !force { return }
        text = t
        encoding = enc
        applyRun += 1
        applyResult = nil
        kind = DocKind.detect(url: url, text: t)
        window?.isDocumentEdited = false
        if isEditing {
            let sel = editor.selectedRange()
            editor.string = t
            editor.setSelectedRange(NSRange(location: min(sel.location, (t as NSString).length), length: 0))
        }
        render()
    }

    private func startWatching() {
        guard let url else { return }
        watcher = FileWatcher(url: url) { [weak self] in
            guard let self, !self.reloadPending else { return }
            self.reloadPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.reloadPending = false
                self?.reloadFromDisk(force: false)
            }
        }
    }

    @objc func saveDocument(_ sender: Any?) {
        _ = save()
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        _ = save(askForPlace: true)
    }

    @discardableResult
    func save(askForPlace: Bool = false) -> Bool {
        if isEditing { text = editor.string }
        var target = url
        if target == nil || askForPlace {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = url?.lastPathComponent ?? ((titleOverride ?? "changes") + ".diff")
                .replacingOccurrences(of: " ↔ ", with: "-vs-")
            guard panel.runModal() == .OK, let chosen = panel.url else { return false }
            target = chosen
        }
        guard let target else { return false }
        do {
            try text.write(to: target, atomically: true, encoding: encoding)
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
        if url != target {
            url = target
            titleOverride = nil
            watcher?.stop()
            startWatching()
        }
        kind = DocKind.detect(url: url, text: text)
        window?.isDocumentEdited = false
        updateTitle()
        refreshControls()
        if !isEditing { render() }
        return true
    }

    @objc func performFindPanelAction(_ sender: Any?) {
        if isEditing {
            editor.performFindPanelAction(sender)
        } else if let s = searchField {
            window?.makeFirstResponder(s)
        }
    }

    @objc func findNext(_ sender: Any?) { find(backwards: false) }
    @objc func findPrevious(_ sender: Any?) { find(backwards: true) }

    @objc func searchSubmitted(_ sender: NSSearchField) { find(backwards: false) }

    private func find(backwards: Bool) {
        let q = searchField?.stringValue ?? ""
        guard !q.isEmpty else { return }
        if isEditing {
            let ns = editor.string as NSString
            let sel = editor.selectedRange()
            var opts: NSString.CompareOptions = [.caseInsensitive]
            var r: NSRange
            if backwards {
                opts.insert(.backwards)
                r = ns.range(of: q, options: opts, range: NSRange(location: 0, length: sel.location))
                if r.location == NSNotFound { r = ns.range(of: q, options: opts) }
            } else {
                let start = sel.location + sel.length
                r = ns.range(of: q, options: opts, range: NSRange(location: start, length: ns.length - start))
                if r.location == NSNotFound { r = ns.range(of: q, options: opts) }
            }
            if r.location != NSNotFound {
                editor.setSelectedRange(r)
                editor.scrollRangeToVisible(r)
                editor.showFindIndicator(for: r)
            } else { NSSound.beep() }
        } else {
            let c = WKFindConfiguration()
            c.backwards = backwards
            c.caseSensitive = false
            c.wraps = true
            webView.find(q, configuration: c) { result in
                if !result.matchFound { NSSound.beep() }
            }
        }
    }

    // MARK: Copy and mail

    private var currentText: String { isEditing ? editor.string : text }

    @objc func copyAll(_ sender: Any?) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(currentText, forType: .string)
    }

    @objc func sendWithGmail(_ sender: Any?) {
        let body = currentText
        let subject = MailSubject.from(text: body, kind: kind, fallback: titleOverride ?? url?.lastPathComponent ?? "Untitled")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func enc(_ v: String) -> String { v.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        let base = "https://mail.google.com/mail/?view=cm&fs=1&tf=1&su=\(enc(subject))"
        let full = base + "&body=\(enc(body))"
        let fits = full.utf8.count <= MailSubject.maxURLLength
        let link = fits ? full : base + "&body=\(enc("Paste the file here (⌘V).\n"))"
        if !fits { copyAll(nil) }
        guard let target = URL(string: link) else { NSSound.beep(); return }
        NSWorkspace.shared.open(target)
        if !fits, let window {
            let a = NSAlert()
            a.messageText = "The file is too long for a Gmail link"
            a.informativeText = "DiffMark copied the whole file to the clipboard. Paste it into the draft body with ⌘V."
            a.beginSheetModal(for: window)
        }
    }

    // MARK: Menu validation

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(showSideBySide(_:)):
            item.state = mode == .sideBySide ? .on : .off
            return kind == .diff && !isEditing
        case #selector(showInline(_:)):
            item.state = mode == .inline ? .on : .off
            return kind == .diff && !isEditing
        case #selector(toggleEditing(_:)):
            item.state = isEditing ? .on : .off
            return true
        case #selector(toggleSidebar(_:)):
            item.state = Self.sidebarVisible ? .on : .off
            return !isEditing && kind != .text
        case #selector(toggleWhitespace(_:)):
            item.state = ignoreWhitespace ? .on : .off
            return kind == .diff && !isEditing
        case #selector(checkApply(_:)), #selector(chooseApplyFolder(_:)):
            return kind == .diff && !isEditing
        case #selector(nextPatch(_:)):
            return series != nil && series?.items.last?.url != url
        case #selector(previousPatch(_:)):
            return series != nil && series?.items.first?.url != url
        case #selector(exportPDF(_:)):
            return kind == .markdown
        case #selector(copyAll(_:)), #selector(sendWithGmail(_:)):
            return !currentText.isEmpty
        case #selector(formatBold(_:)), #selector(formatItalic(_:)), #selector(formatCode(_:)),
             #selector(formatLink(_:)), #selector(formatHeading(_:)), #selector(formatBullet(_:)),
             #selector(formatTask(_:)), #selector(formatQuote(_:)), #selector(formatH1(_:)),
             #selector(formatH2(_:)), #selector(formatH3(_:)), #selector(formatStrike(_:)),
             #selector(formatNumbered(_:)), #selector(formatImage(_:)), #selector(formatCodeBlock(_:)),
             #selector(formatRule(_:)), #selector(formatTable(_:)):
            return isEditing && kind == .markdown
        default:
            return true
        }
    }

    // MARK: Closing

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        confirmDiscard()
    }

    func confirmDiscard() -> Bool {
        guard window?.isDocumentEdited == true else { return true }
        window?.makeKeyAndOrderFront(nil)
        let a = NSAlert()
        a.messageText = "Save changes to “\(titleOverride ?? url?.lastPathComponent ?? "Untitled")”?"
        a.informativeText = "Your changes are lost if you do not save them."
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Don’t Save")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        watcher?.stop()
        folderWatcher?.stop()
        AppDelegate.shared.controllers.removeAll { $0 === self }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate!
    var controllers: [ViewerController] = []
    private var openedAtLaunch = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        Appearance.apply()
        buildMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.controllers.isEmpty, !self.openedAtLaunch else { return }
            self.openDocument(nil)
        }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        openedAtLaunch = true
        open(urls: urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openDocument(nil) }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for c in controllers where c.window?.isDocumentEdited == true {
            if !c.confirmDiscard() { return .terminateCancel }
        }
        return .terminateNow
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Opening

    func open(urls: [URL]) {
        for url in urls {
            let std = url.standardizedFileURL
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: std.path, isDirectory: &isDir), isDir.boolValue {
                openSeries(std)
                continue
            }
            if let existing = controllers.first(where: { $0.series == nil && $0.url?.standardizedFileURL == std }) {
                existing.window?.makeKeyAndOrderFront(nil)
                continue
            }
            do {
                let (text, enc) = try readText(std)
                show(ViewerController(url: std, text: text, encoding: enc))
                NSDocumentController.shared.noteNewRecentDocumentURL(std)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func openSeries(_ folder: URL) {
        if let existing = controllers.first(where: { $0.series?.folder == folder }) {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let series = PatchSeries(folder: folder)
        guard let first = series.items.first?.url, let (text, enc) = try? readText(first) else {
            let a = NSAlert()
            a.messageText = "“\(folder.lastPathComponent)” has no .patch or .diff files."
            a.runModal()
            return
        }
        show(ViewerController(url: first, text: text, encoding: enc, series: series))
        NSDocumentController.shared.noteNewRecentDocumentURL(folder)
    }

    private func show(_ c: ViewerController) {
        guard let w = c.window else { return }
        let host = (NSApp.keyWindow ?? NSApp.mainWindow).flatMap { kw in controllers.first { $0.window === kw }?.window }
            ?? controllers.last?.window
        controllers.append(c)
        if let host, host.isVisible {
            host.addTabbedWindow(w, ordered: .above)
        } else {
            w.setFrameAutosaveName("DiffMarkWindow")
            if !w.setFrameUsingName("DiffMarkWindow") { w.center() }
        }
        w.makeKeyAndOrderFront(nil)
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Open diffs, patches or Markdown files, or a folder with a patch series. Each one opens in its own tab."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        open(urls: panel.urls)
    }

    @objc func newWindowForTab(_ sender: Any?) {
        openDocument(sender)
    }

    @objc func compareFiles(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Select two files or two folders to compare (⌘-click the second one)."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        var picks = panel.urls
        if picks.count == 1 {
            let second = NSOpenPanel()
            second.canChooseDirectories = true
            second.message = "Select the second file or folder (the new version)."
            guard second.runModal() == .OK, let u = second.url else { return }
            picks.append(u)
        }
        guard picks.count == 2 else {
            let a = NSAlert()
            a.messageText = "Select exactly two files or two folders."
            a.runModal()
            return
        }
        compare(picks[0], picks[1])
    }

    func compare(_ a: URL, _ b: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/diff")
        p.arguments = ["-ruN", "--label", a.lastPathComponent, "--label", b.lastPathComponent, a.path, b.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { NSAlert(error: error).runModal(); return }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = String(decoding: data, as: UTF8.self)
        let title = "\(a.lastPathComponent) ↔ \(b.lastPathComponent)"
        let text = out.isEmpty ? "The files are identical.\n" : out
        show(ViewerController(url: nil, text: text, encoding: .utf8, title: title))
    }

    // MARK: Appearance

    @objc func setAppearance(_ sender: NSMenuItem) {
        Appearance.preferred = Appearance(rawValue: sender.tag) ?? .system
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(setAppearance(_:)) {
            item.state = item.tag == Appearance.preferred.rawValue ? .on : .off
        }
        return true
    }

    // MARK: Default app

    @objc func makeDefault(_ sender: Any?) {
        let ok = AppDelegate.setAsDefault()
        let a = NSAlert()
        a.messageText = ok ? "DiffMark now opens .diff, .patch and .md files." : "macOS did not accept the change."
        a.runModal()
    }

    @discardableResult
    static func setAsDefault() -> Bool {
        let app = Bundle.main.bundleURL
        var types: Set<String> = ["public.patch-file", "net.daringfireball.markdown"]
        for ext in DocKind.diffExtensions.union(DocKind.markdownExtensions) {
            if let t = UTType(filenameExtension: ext), !t.isDynamic { types.insert(t.identifier) }
        }
        let group = DispatchGroup()
        let lock = NSLock()
        var ok = true
        for id in types {
            guard let t = UTType(id) else { continue }
            group.enter()
            NSWorkspace.shared.setDefaultApplication(at: app, toOpen: t) { error in
                if let error { NSLog("DiffMark: cannot set default for \(id): \(error)"); lock.lock(); ok = false; lock.unlock() }
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + 10)
        return ok
    }

    // MARK: Menu

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About DiffMark", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Make Default Viewer for .diff, .patch, .md", action: #selector(makeDefault(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide DiffMark", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit DiffMark", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Open…", action: #selector(openDocument(_:)), keyEquivalent: "o")
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: "Open Recent")
        recentMenu.perform(NSSelectorFromString("_setMenuName:"), with: "NSRecentDocumentsMenu")
        recentMenu.addItem(withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
        recent.submenu = recentMenu
        fileMenu.addItem(recent)
        fileMenu.addItem(.separator())
        let apply = fileMenu.addItem(withTitle: "Check If Patch Applies", action: #selector(ViewerController.checkApply(_:)), keyEquivalent: "a")
        apply.keyEquivalentModifierMask = [.command, .option]
        fileMenu.addItem(withTitle: "Check in Another Folder…", action: #selector(ViewerController.chooseApplyFolder(_:)), keyEquivalent: "")
        let cmp = fileMenu.addItem(withTitle: "Compare Two Files…", action: #selector(compareFiles(_:)), keyEquivalent: "o")
        cmp.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Tab", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenu.addItem(withTitle: "Save", action: #selector(ViewerController.saveDocument(_:)), keyEquivalent: "s")
        let saveAs = fileMenu.addItem(withTitle: "Save As…", action: #selector(ViewerController.saveDocumentAs(_:)), keyEquivalent: "s")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(withTitle: "Reload from Disk", action: #selector(ViewerController.reloadDocument(_:)), keyEquivalent: "r")
        fileMenu.addItem(.separator())
        let copyAllItem = fileMenu.addItem(withTitle: "Copy Whole File", action: #selector(ViewerController.copyAll(_:)), keyEquivalent: "c")
        copyAllItem.keyEquivalentModifierMask = [.command, .option]
        fileMenu.addItem(withTitle: "Send with Gmail…", action: #selector(ViewerController.sendWithGmail(_:)), keyEquivalent: "M")
        fileMenu.addItem(withTitle: "Export as PDF…", action: #selector(ViewerController.exportPDF(_:)), keyEquivalent: "E")
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Editing Mode", action: #selector(ViewerController.toggleEditing(_:)), keyEquivalent: "e")
        editMenu.addItem(.separator())
        let find = NSMenuItem(title: "Find…", action: #selector(ViewerController.performFindPanelAction(_:)), keyEquivalent: "f")
        find.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        editMenu.addItem(find)
        editMenu.addItem(withTitle: "Find Next", action: #selector(ViewerController.findNext(_:)), keyEquivalent: "g")
        let prev = editMenu.addItem(withTitle: "Find Previous", action: #selector(ViewerController.findPrevious(_:)), keyEquivalent: "g")
        prev.keyEquivalentModifierMask = [.command, .shift]
        editItem.submenu = editMenu
        main.addItem(editItem)

        let formatItem = NSMenuItem()
        let formatMenu = NSMenu(title: "Format")
        for (title, sel, key, mods) in [
            ("Bold", #selector(ViewerController.formatBold(_:)), "b", NSEvent.ModifierFlags.command),
            ("Italic", #selector(ViewerController.formatItalic(_:)), "i", .command),
            ("Inline Code", #selector(ViewerController.formatCode(_:)), "`", .command),
            ("Link", #selector(ViewerController.formatLink(_:)), "k", .command),
            ("Heading", #selector(ViewerController.formatHeading(_:)), "h", [.command, .option]),
            ("Bulleted List", #selector(ViewerController.formatBullet(_:)), "l", [.command, .option]),
            ("Task List", #selector(ViewerController.formatTask(_:)), "t", [.command, .option]),
            ("Quote", #selector(ViewerController.formatQuote(_:)), "q", [.command, .option]),
            ("Strikethrough", #selector(ViewerController.formatStrike(_:)), "x", [.command, .shift]),
            ("Numbered List", #selector(ViewerController.formatNumbered(_:)), "n", [.command, .option]),
            ("Table", #selector(ViewerController.formatTable(_:)), "", []),
            ("Image", #selector(ViewerController.formatImage(_:)), "", []),
            ("Code Block", #selector(ViewerController.formatCodeBlock(_:)), "", []),
            ("Horizontal Line", #selector(ViewerController.formatRule(_:)), "", []),
        ] as [(String, Selector, String, NSEvent.ModifierFlags)] {
            let it = formatMenu.addItem(withTitle: title, action: sel, keyEquivalent: key)
            it.keyEquivalentModifierMask = mods
        }
        formatItem.submenu = formatMenu
        main.addItem(formatItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Side by Side", action: #selector(ViewerController.showSideBySide(_:)), keyEquivalent: "1")
        viewMenu.addItem(withTitle: "Inline", action: #selector(ViewerController.showInline(_:)), keyEquivalent: "2")
        viewMenu.addItem(withTitle: "Ignore Whitespace", action: #selector(ViewerController.toggleWhitespace(_:)), keyEquivalent: "3")
        viewMenu.addItem(.separator())
        let sidebar = viewMenu.addItem(withTitle: "Sidebar", action: #selector(ViewerController.toggleSidebar(_:)), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.command, .option]
        viewMenu.addItem(withTitle: "Next Patch", action: #selector(ViewerController.nextPatch(_:)), keyEquivalent: "]")
        viewMenu.addItem(withTitle: "Previous Patch", action: #selector(ViewerController.previousPatch(_:)), keyEquivalent: "[")
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Zoom In", action: #selector(ViewerController.zoomIn(_:)), keyEquivalent: "+")
        let zin2 = viewMenu.addItem(withTitle: "Zoom In", action: #selector(ViewerController.zoomIn(_:)), keyEquivalent: "=")
        zin2.isAlternate = true
        zin2.keyEquivalentModifierMask = [.command]
        viewMenu.addItem(withTitle: "Zoom Out", action: #selector(ViewerController.zoomOut(_:)), keyEquivalent: "-")
        viewMenu.addItem(withTitle: "Actual Size", action: #selector(ViewerController.actualSize(_:)), keyEquivalent: "0")
        viewMenu.addItem(.separator())
        let appearanceItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        let appearanceMenu = NSMenu(title: "Appearance")
        for (title, tag) in [("System", 0), ("Light", 1), ("Dark", 2)] {
            let it = appearanceMenu.addItem(withTitle: title, action: #selector(setAppearance(_:)), keyEquivalent: "")
            it.tag = tag
            it.target = self
        }
        appearanceItem.submenu = appearanceMenu
        viewMenu.addItem(appearanceItem)
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Show Tab Bar", action: #selector(NSWindow.toggleTabBar(_:)), keyEquivalent: "")
        viewMenu.addItem(withTitle: "Show All Tabs", action: #selector(NSWindow.toggleTabOverview(_:)), keyEquivalent: "")
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        let nextTab = windowMenu.addItem(withTitle: "Show Next Tab", action: #selector(NSWindow.selectNextTab(_:)), keyEquivalent: "]")
        nextTab.keyEquivalentModifierMask = [.command, .shift]
        let prevTab = windowMenu.addItem(withTitle: "Show Previous Tab", action: #selector(NSWindow.selectPreviousTab(_:)), keyEquivalent: "[")
        prevTab.keyEquivalentModifierMask = [.command, .shift]
        windowMenu.addItem(withTitle: "Merge All Windows", action: #selector(NSWindow.mergeAllWindows(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }
}

// MARK: - Entry point

if CommandLine.arguments.contains("--set-defaults") {
    let ok = AppDelegate.setAsDefault()
    print(ok ? "DiffMark is the default viewer for .diff, .patch and .md" : "Some types failed (see Console)")
    exit(ok ? 0 : 1)
}

let app = NSApplication.shared

// DiffMark --export-pdf notes.md notes.pdf
if let i = CommandLine.arguments.firstIndex(of: "--export-pdf") {
    let args = Array(CommandLine.arguments[(i + 1)...])
    guard args.count == 2, let (text, _) = try? readText(URL(fileURLWithPath: args[0])) else {
        print("Usage: DiffMark --export-pdf <file.md> <file.pdf>")
        exit(2)
    }
    app.setActivationPolicy(.prohibited)
    DispatchQueue.main.async {
        PDFExport.start(text: text, source: URL(fileURLWithPath: args[0]).absoluteURL, to: URL(fileURLWithPath: args[1]).absoluteURL) { exit($0 ? 0 : 1) }
    }
    app.run()
}

// DiffMark --check-apply <folder> <patch>...
if let i = CommandLine.arguments.firstIndex(of: "--check-apply") {
    let args = Array(CommandLine.arguments[(i + 1)...])
    guard args.count >= 2 else { print("Usage: DiffMark --check-apply <folder> <patch>..."); exit(2) }
    let patches = args.dropFirst().compactMap { path in
        (try? readText(URL(fileURLWithPath: path))).map { ApplyCheck.Patch(name: (path as NSString).lastPathComponent, text: $0.0) }
    }
    guard patches.count == args.count - 1 else { print("Cannot read the patch files"); exit(2) }
    let (_, r) = ApplyCheck.check(patches, folder: URL(fileURLWithPath: args[0]))
    print("\(r["title"] ?? "")\n\(r["detail"] ?? "")")
    for f in r["files"] as? [[String: Any]] ?? [] {
        let hunks = (f["rejected"] as? [Int] ?? []).map(String.init).joined(separator: ", ")
        print("  \(f["path"]!): \(f["message"]!)" + (hunks.isEmpty ? "" : " Hunks: \(hunks)"))
    }
    exit(r["status"] as? String == "ok" ? 0 : 1)
}

let delegate = AppDelegate()
AppDelegate.shared = delegate
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
