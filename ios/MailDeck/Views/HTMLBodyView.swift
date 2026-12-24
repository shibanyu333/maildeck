import SwiftUI
import WebKit
import UIKit

struct HTMLBodyView: UIViewRepresentable {
    let html: String
    let blockRemoteImages: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        return web
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let san = PrivacySanitizer.sanitize(html: html, blockRemoteImages: blockRemoteImages)
        let imgPolicy = blockRemoteImages ? "data:" : "data: https: http:"
        let csp = "default-src 'none'; style-src 'unsafe-inline'; img-src \(imgPolicy); font-src data:; script-src 'none'; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none';"
        let wrapped = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="referrer" content="no-referrer">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <style>
          body { font-family: -apple-system, sans-serif; font-size: 15px; line-height: 1.6; color: #1f2328; margin: 14px; word-wrap: break-word; }
          img { max-width: 100%; height: auto; }
          a { color: #2563eb; }
          @media (prefers-color-scheme: dark) { body { color: #e6edf3; } a { color: #60a5fa; } }
        </style></head><body>\(san.sanitizedHTML)</body></html>
        """
        if context.coordinator.lastHTML != wrapped {
            context.coordinator.lastHTML = wrapped
            webView.loadHTMLString(wrapped, baseURL: nil)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML = ""

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                let cleaned = PrivacySanitizer.cleanTrackingURL(url)
                if cleaned.scheme == "http" || cleaned.scheme == "https" || cleaned.scheme == "mailto" {
                    UIApplication.shared.open(cleaned)
                }
                decisionHandler(.cancel)
                return
            }
            if let url = navigationAction.request.url, url.absoluteString == "about:blank" || url.scheme == "data" {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}
