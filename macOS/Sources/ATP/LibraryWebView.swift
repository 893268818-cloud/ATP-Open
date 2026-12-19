import AppKit
import Foundation
import WebKit

/// 避免 WKUserContentController 对代理产生强引用环。
private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

/// 承载现有片库与影院详情 Web UI（server/static/*）的系统原生 WKWebView 封装。
final class LibraryWebViewContainer: NSView, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let webView: WKWebView
    private var originURL: URL?
    private var isFullscreen: Bool = false

    var onAction: ((String, [String: Any]) -> Void)?

    override init(frame frameRect: NSRect) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.setValue(false, forKey: "developerExtrasEnabled")
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let controller = WKUserContentController()
        let startScript = WKUserScript(
            source: """
            (function() {
              try {
                document.documentElement.classList.add("mac-immersive", "mac-webkit");
              } catch (_) {}
              window.desktopBridge = Promise.resolve({
                send: function(action, params) {
                  try {
                    window.webkit.messageHandlers.atp.postMessage({
                      action: String(action || ""),
                      params: params || {}
                    });
                  } catch (e) {
                    console.error("desktopBridge send error:", e);
                  }
                }
              });
            })();
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        let readyScript = WKUserScript(
            source: """
            (function() {
              try {
                document.documentElement.classList.add("mac-immersive", "mac-webkit");
                document.dispatchEvent(new Event("atp-desktop-ready"));
              } catch (_) {}
            })();
            """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        controller.addUserScript(startScript)
        controller.addUserScript(readyScript)
        config.userContentController = controller

        let wv = WKWebView(frame: frameRect, configuration: config)
        wv.autoresizingMask = [.width, .height]
        wv.allowsBackForwardNavigationGestures = true
        wv.setValue(false, forKey: "drawsBackground") // 杜绝冷启动闪白
        self.webView = wv

        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 8.0 / 255.0, green: 9.0 / 255.0, blue: 11.0 / 255.0, alpha: 1.0).cgColor

        controller.add(WeakScriptMessageProxy(delegate: self), name: "atp")
        wv.navigationDelegate = self
        wv.uiDelegate = self
        addSubview(wv)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "atp")
    }

    func loadLibrary(baseURL: URL, token: String) {
        self.originURL = baseURL
        let cookieProps: [HTTPCookiePropertyKey: Any] = [
            .domain: baseURL.host ?? "127.0.0.1",
            .path: "/",
            .name: "hls_token",
            .value: token,
        ]
        if let cookie = HTTPCookie(properties: cookieProps) {
            webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { [weak self] in
                DispatchQueue.main.async {
                    self?.webView.load(URLRequest(url: baseURL))
                }
            }
        } else {
            webView.load(URLRequest(url: baseURL))
        }
    }

    func syncFullscreenState(_ fullscreen: Bool) {
        self.isFullscreen = fullscreen
        let flag = fullscreen ? "true" : "false"
        webView.evaluateJavaScript(
            "document.documentElement.classList.add('mac-immersive','mac-webkit');document.documentElement.classList.toggle('mac-fullscreen', \(flag));",
            completionHandler: nil
        )
    }

    func notifyDesktopRefresh(titleID: String?, lineID: String?) {
        let jsArg: String
        if let titleID, let lineID,
           let data = try? JSONSerialization.data(withJSONObject: ["title_id": titleID, "line_id": lineID]),
           let json = String(data: data, encoding: .utf8) {
            jsArg = json
        } else {
            jsArg = "null"
        }
        webView.evaluateJavaScript("window.desktopRefresh && window.desktopRefresh(\(jsArg));", completionHandler: nil)
    }

    func notifySourceMessage(_ text: String, isError: Bool) {
        guard let data = try? JSONSerialization.data(withJSONObject: [text]),
              let arr = String(data: data, encoding: .utf8),
              arr.count >= 2 else {
            return
        }
        let escapedText = String(arr.dropFirst().dropLast())
        webView.evaluateJavaScript(
            "window.desktopSourceMessage && window.desktopSourceMessage(\(escapedText), \(isError ? "true" : "false"));",
            completionHandler: nil
        )
    }

    func trimCaches() {
        let types: Set<String> = [WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeDiskCache]
        webView.configuration.websiteDataStore.removeData(ofTypes: types, modifiedSince: .distantPast) {}
    }

    func focusWebView() {
        window?.makeFirstResponder(webView)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "atp",
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else {
            return
        }
        let params = body["params"] as? [String: Any] ?? [:]
        onAction?(action, params)
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = (url.scheme ?? "").lowercased()
        if scheme == "http" || scheme == "https" {
            let sameOrigin = originURL.map {
                url.scheme == $0.scheme && url.host == $0.host && url.port == $0.port
            } ?? false
            if !sameOrigin {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            NSWorkspace.shared.open(url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        syncFullscreenState(isFullscreen)
    }
}
