import AppKit
import WebKit

/// Draws a Markdown document in its own light, hidden page and prints it to a paged PDF.
final class PDFExport: NSObject, WKNavigationDelegate {
    private static var running: [PDFExport] = []

    private let webView: WKWebView
    private let window: NSWindow
    private let json: String
    private let target: URL
    private let done: (Bool) -> Void

    static func start(text: String, source: URL?, to target: URL, done: @escaping (Bool) -> Void) {
        var payload: [String: Any] = ["kind": "markdown", "text": text, "key": "pdf", "sidebar": false]
        if let source { payload["baseHref"] = source.deletingLastPathComponent().absoluteString }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let page = Bundle.main.url(forResource: "viewer", withExtension: "html", subdirectory: "web") else { return done(false) }
        let e = PDFExport(json: String(decoding: data, as: UTF8.self), target: target, done: done)
        running.append(e)
        e.webView.loadFileURL(page, allowingReadAccessTo: URL(fileURLWithPath: "/"))
    }

    private init(json: String, target: URL, done: @escaping (Bool) -> Void) {
        self.json = json
        self.target = target
        self.done = done
        let frame = NSRect(x: 0, y: 0, width: 760, height: 1000)
        webView = WKWebView(frame: frame)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = webView
        webView.navigationDelegate = self
    }

    private func finish(_ ok: Bool) {
        done(ok)
        Self.running.removeAll { $0 === self }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.callAsyncJavaScript("DM.render(\(json)); return await DM.ready();", arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result { NSLog("DiffMark PDF: \(error)"); return self.finish(false) }
            self.printPage()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }

    private func printPage() {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = target
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.topMargin = 50; info.bottomMargin = 50; info.leftMargin = 50; info.rightMargin = 50
        let op = webView.printOperation(with: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = webView.bounds
        op.runModal(for: window, delegate: self, didRun: #selector(didPrint(_:success:context:)), contextInfo: nil)
    }

    @objc private func didPrint(_ op: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) { finish(success) }
}
