import SwiftUI
import WebKit
import AppKit

struct HTMLBodyView: NSViewRepresentable {
    let html: String
    let blockRemoteImages: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.isElementFullscreenEnabled = false
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let sanitized = PrivacySanitizer.sanitize(html: html, blockRemoteImages: blockRemoteImages)
        let imgPolicy = blockRemoteImages ? "data:" : "data: https: http:"
        let csp = "default-src 'none'; style-src 'unsafe-inline'; img-src \(imgPolicy); font-src data:; script-src 'none'; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none';"

        let wrapped = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="referrer" content="no-referrer">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
          body {
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif;
            font-size: 14px;
            line-height: 1.6;
            color: #1f2328;
            background: transparent;
            margin: 16px;
            word-wrap: break-word;
          }
          img { max-width: 100%; height: auto; }
          a { color: #1d4ed8; }
          pre, code { white-space: pre-wrap; word-break: break-word; }
          @media (prefers-color-scheme: dark) {
            body { color: #e6edf3; }
            a { color: #60a5fa; }
          }
        </style>
        </head>
        <body>\(sanitized.sanitizedHTML)</body>
        </html>
        """
        if context.coordinator.lastLoadedHTML != wrapped {
            context.coordinator.lastLoadedHTML = wrapped
            webView.loadHTMLString(wrapped, baseURL: nil)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastLoadedHTML: String = ""

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url {
                let cleaned = PrivacySanitizer.cleanTrackingURL(url)
                if cleaned.scheme == "http" || cleaned.scheme == "https" || cleaned.scheme == "mailto" {
                    NSWorkspace.shared.open(cleaned)
                }
                decisionHandler(.cancel)
                return
            }
            if let url = navigationAction.request.url,
               url.absoluteString == "about:blank" || url.scheme == "data" {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}
