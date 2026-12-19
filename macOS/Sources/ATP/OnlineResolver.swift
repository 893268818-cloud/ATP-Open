import AppKit
import ATPCore
import Foundation
import WebKit

/// 复用轻量无痕 WKWebsiteDataStore 并屏蔽探测页图片与字体加载，降低并发探测峰值内存与流量。
final class OnlineResolverPool {
    static let shared = OnlineResolverPool()

    let dataStore: WKWebsiteDataStore = .nonPersistent()
    private var ruleList: WKContentRuleList?
    private var compiling = false
    private var waiters: [(WKContentRuleList?) -> Void] = []

    /// 隐藏的无焦点小窗口，避免 macOS WebKit 对未挂载窗口的 WKWebView 触发后台挂起/JS 降频。
    private lazy var hostWindow: NSWindow = {
        let w = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 320, height: 240),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        w.alphaValue = 0.0
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.orderBack(nil)
        return w
    }()

    private static let blockRulesJSON = """
    [
      {
        "trigger": {
          "url-filter": ".*",
          "resource-type": ["image", "font"]
        },
        "action": { "type": "block" }
      }
    ]
    """

    func attach(_ webView: WKWebView) {
        hostWindow.orderBack(nil)
        webView.frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        hostWindow.contentView?.addSubview(webView)
    }

    func obtainRuleList(completion: @escaping (WKContentRuleList?) -> Void) {
        if let ruleList {
            completion(ruleList)
            return
        }
        waiters.append(completion)
        guard !compiling else { return }
        compiling = true
        guard let store = WKContentRuleListStore.default() else {
            compiling = false
            let cbs = waiters
            waiters.removeAll()
            cbs.forEach { $0(nil) }
            return
        }
        store.compileContentRuleList(
            forIdentifier: "atp-probe-lite-rules-v2",
            encodedContentRuleList: Self.blockRulesJSON
        ) { [weak self] list, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.compiling = false
                self.ruleList = list
                let callbacks = self.waiters
                self.waiters.removeAll()
                callbacks.forEach { $0(list) }
            }
        }
    }

    func clearCache() {
        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        dataStore.removeData(ofTypes: allTypes, modifiedSince: .distantPast) {}
        hostWindow.orderOut(nil)
    }
}

/// 在后台无痕 WKWebView 中按与 online_playback.py 相同的合规流程等待来源页播放器就绪并提取流媒体地址。
final class OnlineResolver: NSObject, WKNavigationDelegate {
    private static let pageLimit = 1_000_000

    private let backend: BackendProcess
    private var webView: WKWebView?
    private var pollTimer: Timer?
    private var deadline: Date = .distantPast
    private var checking = false
    private var fetchingHTML = false
    private var generation = 0
    private var activityToken: NSObjectProtocol?
    private(set) var activeEpisode: OnlineEpisodePayload?

    var onReady: ((OnlineEpisodePayload, String) -> Void)?
    var onFailed: ((String, Bool) -> Void)?

    init(backend: BackendProcess) {
        self.backend = backend
        super.init()
    }

    deinit {
        close()
    }

    func open(_ episode: OnlineEpisodePayload) {
        guard isValidOnlineEpisodeURL(episode.address) else {
            onFailed?("在线剧集页面地址无效。", false)
            return
        }
        reset()
        activeEpisode = episode
        deadline = Date().addingTimeInterval(17.0)
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "ATP online episode resolution"
        )
        let gen = generation
        ATPLog.info("开始解析在线剧集页: \(episode.address)")

        OnlineResolverPool.shared.obtainRuleList { [weak self] ruleList in
            guard let self, self.generation == gen, let ep = self.activeEpisode,
                  let url = URL(string: ep.address) else { return }
            let cfg = WKWebViewConfiguration()
            cfg.websiteDataStore = OnlineResolverPool.shared.dataStore
            cfg.mediaTypesRequiringUserActionForPlayback = .all
            cfg.defaultWebpagePreferences.allowsContentJavaScript = true
            if let ruleList {
                cfg.userContentController.add(ruleList)
            }
            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: cfg)
            wv.navigationDelegate = self
            OnlineResolverPool.shared.attach(wv)
            self.webView = wv
            wv.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))

            self.pollTimer = Timer.scheduledTimer(withTimeInterval: 0.30, repeats: true) { [weak self] _ in
                self?.checkPlayerReady()
            }
        }
    }

    func reset() {
        generation += 1
        pollTimer?.invalidate()
        pollTimer = nil
        activeEpisode = nil
        checking = false
        fetchingHTML = false
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
        if let wv = webView {
            wv.stopLoading()
            wv.navigationDelegate = nil
            wv.loadHTMLString("", baseURL: nil)
            wv.removeFromSuperview()
            webView = nil
        }
    }

    func close() {
        reset()
        onReady = nil
        onFailed = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        ATPLog.warn("在线剧集页临时导航失败 (\(activeEpisode?.address ?? "")): \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        ATPLog.warn("在线剧集页导航失败 (\(activeEpisode?.address ?? "")): \(error.localizedDescription)")
    }

    private func checkPlayerReady() {
        guard let ep = activeEpisode, let wv = webView else { return }
        if Date() > deadline {
            ATPLog.warn("在线剧集页超时: \(ep.address) currentURL=\(wv.url?.absoluteString ?? "nil") fetchingHTML=\(fetchingHTML)")
            fail("在线剧集加载超时，请重试。部分剧集可能需要在来源网页完成验证。", canSwitch: true)
            return
        }
        guard !checking, !fetchingHTML, wv.url?.host == "www.kkys20.com" else { return }
        checking = true
        let gen = generation
        let target = ep.address

        let probeJS = """
        JSON.stringify({
          address: location.href,
          playerReady: !!document.querySelector("#my-video video"),
          restricted: /暂不支持.{0,24}(地区|区域)|仅支持中国大陆/.test(document.body?.innerText || "")
        })
        """
        wv.evaluateJavaScript(probeJS) { [weak self] result, _ in
            guard let self, self.generation == gen, self.activeEpisode != nil else { return }
            self.checking = false
            guard let jsonStr = result as? String,
                  let data = jsonStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return
            }
            guard (obj["address"] as? String) == target else { return }
            if (obj["restricted"] as? Bool) == true {
                self.fail("来源网页提示当前地区需要使用其客户端播放。", canSwitch: false)
                return
            }
            guard (obj["playerReady"] as? Bool) == true else { return }

            self.fetchingHTML = true
            self.deadline = Date().addingTimeInterval(8.0)
            self.extractFromReadyPage(generation: gen, target: target)
        }
    }

    private func extractFromReadyPage(generation gen: Int, target: String) {
        guard let wv = webView else { return }
        // 先直接读取已就绪页面 DOM（避免额外一次同源网络往返）；若未包含 playSource 再回退 fetch
        wv.evaluateJavaScript("document.documentElement ? document.documentElement.outerHTML : ''") { [weak self] val, _ in
            guard let self, self.generation == gen, let ep = self.activeEpisode else { return }
            if let domHTML = val as? String, domHTML.count <= Self.pageLimit, domHTML.contains("playSource") {
                self.submitHTMLForExtraction(generation: gen, episode: ep, html: domHTML)
                return
            }
            self.fetchVerifiedPageHTML(generation: gen, target: target)
        }
    }

    private func fetchVerifiedPageHTML(generation gen: Int, target: String) {
        guard let wv = webView else { return }
        let fetchJS = """
        const resp = await fetch(targetUrl, { credentials: "same-origin" });
        if (!resp.ok || resp.url !== targetUrl) {
          return { error: "fetch_failed" };
        }
        const text = await resp.text();
        if (text.length > pageLimit) {
          return { error: "too_large" };
        }
        return { html: text };
        """
        wv.callAsyncJavaScript(
            fetchJS,
            arguments: ["targetUrl": target, "pageLimit": Self.pageLimit],
            in: nil,
            in: .page
        ) { [weak self] result in
            guard let self, self.generation == gen, let ep = self.activeEpisode else { return }
            switch result {
            case .failure(let err):
                ATPLog.warn("fetchVerifiedPageHTML 失败: \(err.localizedDescription)")
                self.fail("无法读取通过检查的剧集页面，请重试。", canSwitch: true)
            case .success(let value):
                guard let dict = value as? [String: Any] else {
                    self.fail("无法读取通过检查的剧集页面，请重试。", canSwitch: true)
                    return
                }
                if let err = dict["error"] as? String {
                    if err == "too_large" {
                        self.fail("在线片源返回的页面超出了读取范围。", canSwitch: true)
                    } else {
                        self.fail("无法读取通过检查的剧集页面，请重试。", canSwitch: true)
                    }
                    return
                }
                guard let html = dict["html"] as? String, !html.isEmpty else {
                    self.fail("无法读取通过检查的剧集页面，请重试。", canSwitch: true)
                    return
                }
                self.submitHTMLForExtraction(generation: gen, episode: ep, html: html)
            }
        }
    }

    private func submitHTMLForExtraction(generation gen: Int, episode ep: OnlineEpisodePayload, html: String) {
        Task { @MainActor in
            guard self.generation == gen, self.activeEpisode == ep else { return }
            do {
                let streamURL = try await self.backend.extractMedia(html: html)
                guard self.generation == gen, self.activeEpisode == ep else { return }
                ATPLog.info("在线剧集解析成功: \(ep.label) -> \(URL(string: streamURL)?.host ?? "stream")")
                let readyCallback = self.onReady
                self.reset()
                readyCallback?(ep, streamURL)
            } catch {
                guard self.generation == gen else { return }
                ATPLog.warn("提取媒体地址失败: \(error.localizedDescription)")
                self.fail(error.localizedDescription, canSwitch: true)
            }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if activeEpisode != nil {
            fail("网页播放器意外退出，请重试。", canSwitch: false)
        }
    }

    private func fail(_ message: String, canSwitch: Bool) {
        let cb = onFailed
        reset()
        cb?(message, canSwitch)
    }
}
