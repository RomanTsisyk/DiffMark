import AppKit
import QuickLookUI
import WebKit

/// Finder preview (Space bar) for patches and Markdown. Same page as the app, read-only.
@objc(PreviewController)
final class PreviewController: NSViewController, QLPreviewingController, WKNavigationDelegate {
    private let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800))
    private var json = ""
    private var done: ((Error?) -> Void)?
    private static let markdown: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdx"]

    override func loadView() {
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
        view = webView
        preferredContentSize = NSSize(width: 1100, height: 800)
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        do {
            let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
            let payload: [String: Any] = [
                "kind": Self.markdown.contains(url.pathExtension.lowercased()) ? "markdown" : "diff",
                "text": text, "mode": "line-by-line", "key": url.path, "sidebar": false,
                "baseHref": url.deletingLastPathComponent().absoluteString,
            ]
            json = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            guard let web = Bundle(for: Self.self).url(forResource: "web", withExtension: nil) else {
                throw CocoaError(.fileNoSuchFile)
            }
            done = handler
            webView.loadFileURL(web.appendingPathComponent("viewer.html"), allowingReadAccessTo: web)
        } catch {
            handler(error)
        }
    }

    private func finish(_ error: Error?) {
        done?(error)
        done = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript("window.DM.render(\(json)); true") { [weak self] _, error in self?.finish(error) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(error) }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.navigationType == .other && action.request.url?.isFileURL == true ? .allow : .cancel)
    }
}
