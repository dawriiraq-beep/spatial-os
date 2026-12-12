import UIKit
@preconcurrency import WebKit

/// Renders a live web page (YouTube, TikTok, Instagram, X, generic browser) into a RealityKit texture
/// at Retina density and routes spatial pointer input back into the page.
@MainActor
final class WebWindowContent: NSObject, WindowContent, WKNavigationDelegate, WKUIDelegate {
    let service: WebService
    let webView: WKWebView
    let texture: LiveTexture
    let contentAspect: Float

    var onChange: (@MainActor () -> Void)?
    private(set) var title: String
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false

    var controls: [WindowControl] {
        [.back, .reload, .keyboard, .recenter, .smaller, .larger, .close]
    }

    var persistedURL: String? { webView.url?.absoluteString }

    private let viewport: CGSize
    private var lastSnapshot: CFTimeInterval = 0
    private var snapshotInFlight = false
    private var videoPlaying = false
    private var lastVideoPoll: CFTimeInterval = 0
    private var lastGainApply: CFTimeInterval = 0
    private var appliedGain: Float = -1
    private var gain: Float = 1
    private var active = false

    // pointer state
    private var downU: Float = 0, downV: Float = 0
    private var lastU: Float = 0, lastV: Float = 0
    private var downTime: CFTimeInterval = 0
    private var moved = false

    init(service: WebService, url: URL? = nil) throws {
        self.service = service
        self.viewport = service.viewport
        self.title = service.title
        self.contentAspect = Float(service.viewport.width / service.viewport.height)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = false
        config.defaultWebpagePreferences.preferredContentMode = service.prefersDesktop ? .desktop : .mobile
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // Persistent cookies / logins shared by every window.
        config.websiteDataStore = WKWebsiteDataStore.default()
        config.applicationNameForUserAgent = nil

        let view = WKWebView(frame: CGRect(origin: .zero, size: service.viewport), configuration: config)
        view.isOpaque = true
        view.backgroundColor = UIColor(white: 0.04, alpha: 1)
        view.scrollView.backgroundColor = UIColor(white: 0.04, alpha: 1)
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.allowsBackForwardNavigationGestures = false
        view.allowsLinkPreview = false
        view.customUserAgent = service.userAgent
        self.webView = view

        self.texture = try LiveTexture(width: Int(service.viewport.width * 2), height: Int(service.viewport.height * 2))
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        WebHostContainer.shared.add(view)
        view.load(URLRequest(url: url ?? service.homeURL))
        isLoading = true
    }

    // MARK: Lifecycle

    func start() { active = true }

    func stop() {
        active = false
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        WebHostContainer.shared.remove(webView)
    }

    // MARK: Frame pump

    func tick(now: CFTimeInterval, isFocused: Bool) {
        guard active else { return }

        if now - lastVideoPoll > 1.5 {
            lastVideoPoll = now
            pollVideoState()
        }
        if now - lastGainApply > 1.0 || abs(gain - appliedGain) > 0.03 {
            lastGainApply = now
            applyGain()
        }

        let governor = ThermalGovernor.shared
        let interval: CFTimeInterval = 1.0 / (isFocused ? governor.focusedWebFPS : governor.backgroundWebFPS)
        let renderScale = isFocused ? 2.0 : 2.0 * governor.inactiveResolutionScale
        guard now - lastSnapshot >= interval, !snapshotInFlight else { return }
        lastSnapshot = now
        snapshotInFlight = true

        if videoPlaying {
            // Hardware video layers are only captured by drawHierarchy.
            let format = UIGraphicsImageRendererFormat()
            format.scale = CGFloat(renderScale)
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: viewport, format: format)
            let image = renderer.image { _ in
                webView.drawHierarchy(in: CGRect(origin: .zero, size: viewport), afterScreenUpdates: false)
            }
            if let cg = image.cgImage { texture.present(cgImage: cg) }
            snapshotInFlight = false
            return
        }

        let config = WKSnapshotConfiguration()
        let screenScale = max(webView.traitCollection.displayScale, 1)
        config.snapshotWidth = NSNumber(value: Double(viewport.width) * renderScale / Double(screenScale))
        config.afterScreenUpdates = false
        Task { [weak self] in
            guard let self else { return }
            defer { self.snapshotInFlight = false }
            if let image = try? await self.webView.takeSnapshot(configuration: config), let cg = image.cgImage {
                self.texture.present(cgImage: cg)
            }
        }
    }

    private func pollVideoState() {
        let script = "(function(){var v=document.querySelector('video');return !!(v&&!v.paused&&!v.ended&&v.readyState>2);})()"
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            let playing = (result as? Bool) ?? false
            Task { @MainActor in self?.videoPlaying = playing }
        }
    }

    // MARK: Pointer input

    func pointerBegan(u: Float, v: Float) {
        downU = u; downV = v; lastU = u; lastV = v
        downTime = CACurrentMediaTime()
        moved = false
    }

    func pointerMoved(u: Float, v: Float) {
        let slop: Float = 0.018
        if !moved, abs(u - downU) > slop || abs(v - downV) > slop { moved = true }
        guard moved else { return }
        scroll(dx: lastU - u, dy: lastV - v)
        lastU = u; lastV = v
    }

    func pointerEnded(u: Float, v: Float, cancelled: Bool) {
        guard !cancelled, !moved, CACurrentMediaTime() - downTime < 0.6 else { return }
        click(u: u, v: v)
    }

    func scroll(dx: Float, dy: Float) {
        let px = Double(dx) * Double(viewport.width)
        let py = Double(dy) * Double(viewport.height)
        let x = Double(lastU) * Double(viewport.width)
        let y = Double(lastV) * Double(viewport.height)
        let js = """
        (function(x,y,dx,dy){var el=document.elementFromPoint(x,y);
        while(el&&el!==document.body&&el!==document.documentElement){
          var s=getComputedStyle(el);
          if(/(auto|scroll)/.test(s.overflowY)&&el.scrollHeight>el.clientHeight+1&&dy!==0){el.scrollBy(dx,dy);return;}
          if(/(auto|scroll)/.test(s.overflowX)&&el.scrollWidth>el.clientWidth+1&&dx!==0){el.scrollBy(dx,dy);return;}
          el=el.parentElement;}
        window.scrollBy(dx,dy);})(\(x),\(y),\(px),\(py))
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func click(u: Float, v: Float) {
        let x = Double(u) * Double(viewport.width)
        let y = Double(v) * Double(viewport.height)
        let js = """
        (function(x,y){var el=document.elementFromPoint(x,y);if(!el)return;
        var o={bubbles:true,cancelable:true,view:window,clientX:x,clientY:y,button:0};
        ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(function(t){
          var e=(t.indexOf('pointer')===0&&window.PointerEvent)?new PointerEvent(t,o):new MouseEvent(t,o);
          el.dispatchEvent(e);});
        if(el.focus){el.focus();}})(\(x),\(y))
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: Controls

    func perform(_ control: WindowControl) {
        switch control {
        case .back: if webView.canGoBack { webView.goBack() }
        case .forward: if webView.canGoForward { webView.goForward() }
        case .reload:
            if webView.url != nil { webView.reload() } else { webView.load(URLRequest(url: service.homeURL)) }
        default: break
        }
    }

    func navigate(to text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" {
            webView.load(URLRequest(url: url))
        } else if trimmed.contains("."), !trimmed.contains(" "), let url = URL(string: "https://" + trimmed) {
            webView.load(URLRequest(url: url))
        } else {
            let q = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            if let url = URL(string: "https://www.google.com/search?q=\(q)") { webView.load(URLRequest(url: url)) }
        }
    }

    /// Types text into the page's focused element.
    func insertText(_ text: String) {
        guard let data = try? JSONEncoder().encode(text), let literal = String(data: data, encoding: .utf8) else { return }
        let js = """
        (function(t){var el=document.activeElement;if(!el)return;
        if(el.isContentEditable){document.execCommand('insertText',false,t);return;}
        var proto=el.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;
        var d=Object.getOwnPropertyDescriptor(proto,'value');if(!d||!d.set)return;
        d.set.call(el,(el.value||'')+t);
        el.dispatchEvent(new Event('input',{bubbles:true}));})(\(literal))
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func pressKey(_ key: String) {
        let js = """
        (function(k){var el=document.activeElement||document.body;
        ['keydown','keypress','keyup'].forEach(function(t){
          el.dispatchEvent(new KeyboardEvent(t,{key:k,code:k,bubbles:true,cancelable:true}));});
        if(k==='Enter'&&el.form){if(el.form.requestSubmit){el.form.requestSubmit();}else{el.form.submit();}}
        if(k==='Backspace'&&'value' in el&&!el.isContentEditable){
          var proto=el.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;
          var d=Object.getOwnPropertyDescriptor(proto,'value');
          if(d&&d.set){d.set.call(el,(el.value||'').slice(0,-1));el.dispatchEvent(new Event('input',{bubbles:true}));}}
        })('\(key)')
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: Audio

    func setSpatialGain(_ gain: Float) {
        self.gain = gain
    }

    private func applyGain() {
        appliedGain = gain
        let js = "(function(g){document.querySelectorAll('video,audio').forEach(function(m){try{m.volume=g;}catch(e){}});})(\(gain))"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        refreshState()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        refreshState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        applyGain()
        refreshState()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        refreshState()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        refreshState()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    private func refreshState() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        let newTitle = (webView.title?.isEmpty == false) ? webView.title! : service.title
        title = newTitle
        onChange?()
    }
}
