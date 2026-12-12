import UIKit
@preconcurrency import WebKit

/// A live web app (YouTube, Instagram, TikTok, X, Google Maps, Messenger, WhatsApp Web, ChatGPT, browser)
/// rendered into a RealityKit texture, with direct touch forwarding back into the page.
///
/// Frame path: `WebFramePump` (15 Hz, its own clock) → `WKWebView.takeSnapshot` on the main thread (rendered
/// by WebKit itself; never `CALayer.render(in:)` / `drawHierarchy`, which return black frames for WebKit's
/// out-of-process content) → `LiveTexture` → background `TextureUploadWorker`.
/// Touch path: every 120 Hz `tick` flushes coalesced scroll deltas (native `UIScrollView` offset for the
/// document, one in-flight JS call for inner scrollers) plus fling momentum, so fingers never queue up
/// JavaScript round-trips.
@MainActor
final class WebWindowContent: NSObject, WindowContent, WKNavigationDelegate, WKUIDelegate {
    let service: WebService
    let webView: WKWebView
    let texture: LiveTexture
    let contentAspect: Float

    var onChange: (@MainActor () -> Void)?
    /// A tap landed in the page: `true` when it focused an editable field (opens the 3D keyboard).
    var onTextFieldTap: (@MainActor (WebWindowContent, Bool) -> Void)?
    private(set) var title: String
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false

    /// visionOS-style ornament: minimize · to top · voice search · search / address · back · forward ·
    /// giant cinema screen · close.
    var controls: [WindowControl] {
        [.minimize, .scrollTop, .voiceSearch, .address, .back, .forward, .cinema, .close]
    }

    var persistedURL: String? { webView.url?.absoluteString }

    private var active = false
    private var isFocused = false
    /// Last tap delivered into the page; a field that takes focus shortly after it opens the glass keyboard.
    private var lastPageTap: CFTimeInterval = -.greatestFiniteMagnitude
    private var focusProxy: WebFocusMessageProxy?

    // Capture
    /// Widest snapshot / texture, in pixels.
    static let maxCapturePixels: CGFloat = 960
    private var lastCapture: CFTimeInterval = 0
    private var captureInFlight = false
    private var captureStarted: CFTimeInterval = 0
    private var captureToken = 0
    /// `afterScreenUpdates` for snapshots. Switched off for good if WebKit ever leaves a snapshot pending
    /// (it waits for a presentation update that a page that is not repainting never sends).
    private var snapshotAfterScreenUpdates = true

    // Audio
    private var lastGainApply: CFTimeInterval = 0
    private var appliedGain: Float = -1
    private var gain: Float = 1

    // Direct touch
    private enum ScrollTarget { case unknown, document, element, drag }
    private var scrollTarget: ScrollTarget = .unknown
    private var pointerToken = 0
    private var pointerDown = false
    private var downU: Float = 0, downV: Float = 0
    private var lastU: Float = 0, lastV: Float = 0
    private var downTime: CFTimeInterval = 0
    private var lastMoveTime: CFTimeInterval = 0
    private var lastTickTime: CFTimeInterval = 0
    private var moved = false
    /// Scroll still to apply, in web-view points (positive y scrolls the content up).
    private var pendingScroll = CGPoint.zero
    /// Fling velocity in points per second, applied after the finger lifts.
    private var velocity = CGPoint.zero
    private var scrollJSInFlight = false
    private var dragStarted = false
    private var dragPending = false
    private var dragJSInFlight = false

    init(service: WebService, url: URL? = nil) throws {
        self.service = service
        self.title = service.title
        self.contentAspect = Float(service.viewport.width / service.viewport.height)

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = false
        config.suppressesIncrementalRendering = false
        config.defaultWebpagePreferences.preferredContentMode = service.prefersDesktop ? .desktop : .mobile
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // Persistent cookies / logins shared by every window.
        config.websiteDataStore = WKWebsiteDataStore.default()
        // No iOS keyboard for page fields: they get `inputmode="none"` on focus and report it (`sosFocus`).
        config.userContentController.addUserScript(WebKeyboardSuppressor.focusScript)

        let view = WKWebView(frame: CGRect(origin: .zero, size: service.viewport), configuration: config)
        // Touch reaches the page through JavaScript / the scroll view offset, never through UIKit hit-testing.
        view.isUserInteractionEnabled = false
        view.isOpaque = true
        view.backgroundColor = UIColor(white: 0.04, alpha: 1)
        view.scrollView.backgroundColor = UIColor(white: 0.04, alpha: 1)
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.bounces = false
        view.allowsBackForwardNavigationGestures = false
        view.allowsLinkPreview = false
        view.customUserAgent = service.userAgent
        self.webView = view

        // Texture: the page's own size with the long edge capped at 960 px (960×600 landscape pages,
        // 540×960 / 640×960 portrait feeds). Background windows are captured at 0.75 of it.
        let longEdge = max(service.viewport.width, service.viewport.height)
        let textureScale = min(1, Self.maxCapturePixels / longEdge)
        self.texture = try LiveTexture(width: Int((service.viewport.width * textureScale).rounded()),
                                       height: Int((service.viewport.height * textureScale).rounded()))
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        let proxy = WebFocusMessageProxy(owner: self)
        focusProxy = proxy
        config.userContentController.add(proxy, name: WebKeyboardSuppressor.messageName)
        // The content view (WebKit's real first responder) gets an empty input view: the glass keyboard is
        // the only keyboard, in the handheld view and inside the VR headset alike.
        WebKeyboardSuppressor.install(on: view)
        WebHostContainer.shared.add(view, size: service.viewport)
        view.load(Self.request(url ?? service.homeURL))
        isLoading = true
    }

    private static func request(_ url: URL) -> URLRequest {
        URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 30)
    }

    // MARK: Lifecycle

    func start() {
        active = true
        WebFramePump.shared.register(self)
    }

    func stop() {
        active = false
        WebFramePump.shared.unregister(self)
        webView.pauseAllMediaPlayback(completionHandler: nil)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: WebKeyboardSuppressor.messageName)
        focusProxy = nil
        WebHostContainer.shared.remove(webView)
    }

    // MARK: 120 Hz tick — touch only (no capture work here)

    func tick(now: CFTimeInterval, isFocused: Bool) {
        self.isFocused = isFocused
        let dt = lastTickTime == 0 ? 1.0 / 120.0 : min(max(now - lastTickTime, 0), 0.05)
        lastTickTime = now
        guard active else { return }
        flushScroll(dt: dt)
        flushDrag()
    }

    // MARK: 15 Hz pump — capture

    /// The one window the user is working with (set every frame by the window manager). Only it is
    /// captured at 15 fps; every other window drops to the background rate (2 fps) and resolution.
    var isActiveWindow: Bool { isFocused }

    /// Called by `WebFramePump` on its own 15 Hz clock. Background windows may only start a capture when the
    /// pump grants them the tick's single background slot (`mayCaptureBackground`), so they never bunch up.
    /// Returns true when a capture was started.
    @discardableResult
    func pump(now: CFTimeInterval, mayCaptureBackground: Bool) -> Bool {
        guard active else { return false }
        if captureInFlight, now - captureStarted > 1.0 {
            // WebKit never answered this snapshot: drop it (its late result is ignored by token) and stop
            // waiting for screen updates, which is what left it pending.
            captureInFlight = false
            snapshotAfterScreenUpdates = false
        }
        if now - lastGainApply > 1.0 || abs(gain - appliedGain) > 0.03 {
            lastGainApply = now
            applyGain()
        }
        guard isFocused || mayCaptureBackground else { return false }
        let governor = ThermalGovernor.shared
        let fps = max(isFocused ? governor.focusedWebFPS : governor.backgroundWebFPS, 1)
        guard !captureInFlight, !texture.isUploading, now - lastCapture >= 0.92 / fps else { return false }
        lastCapture = now
        capture(now: now, resolution: isFocused ? governor.activeResolutionScale : governor.inactiveResolutionScale)
        return true
    }

    /// One `takeSnapshot` (main thread; WebKit renders it), at most 960 px wide.
    private func capture(now: CFTimeInterval, resolution: Double) {
        captureInFlight = true
        captureStarted = now
        captureToken &+= 1
        let token = captureToken
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = snapshotAfterScreenUpdates
        // `snapshotWidth` is in points; the image comes back at the screen scale.
        let screenScale = max(webView.traitCollection.displayScale, 1)
        let pixels = min(Self.maxCapturePixels, CGFloat(texture.pixelWidth)) * CGFloat(resolution)
        config.snapshotWidth = NSNumber(value: Double(max(pixels, 64) / screenScale))
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            let frame = image?.cgImage.map { UncheckedBox($0) }
            Task { @MainActor in
                guard let self, token == self.captureToken else { return }
                self.captureInFlight = false
                if let frame { self.texture.present(cgImage: frame.value) }
            }
        }
    }

    // MARK: Direct touch (3D hit → page coordinates)

    func pointerBegan(u: Float, v: Float) {
        pointerToken &+= 1
        pointerDown = true
        downU = u; downV = v
        lastU = u; lastV = v
        downTime = CACurrentMediaTime()
        lastMoveTime = downTime
        moved = false
        velocity = .zero
        pendingScroll = .zero
        dragStarted = false
        dragPending = false
        scrollTarget = .unknown
        probeScrollTarget(u: u, v: v, token: pointerToken)
    }

    func pointerMoved(u: Float, v: Float) {
        guard pointerDown else { return }
        let slop: Float = 0.012
        if !moved, abs(u - downU) > slop || abs(v - downV) > slop { moved = true }
        guard moved else { return }
        let now = CACurrentMediaTime()
        let dx = CGFloat(lastU - u) * webView.bounds.width
        let dy = CGFloat(lastV - v) * webView.bounds.height
        lastU = u; lastV = v
        if scrollTarget == .drag {
            dragPending = true
            return
        }
        pendingScroll.x += dx
        pendingScroll.y += dy
        let dt = max(now - lastMoveTime, 1.0 / 240.0)
        let k = CGFloat(min(dt / 0.05, 1))
        velocity.x += (dx / CGFloat(dt) - velocity.x) * k
        velocity.y += (dy / CGFloat(dt) - velocity.y) * k
        lastMoveTime = now
    }

    func pointerEnded(u: Float, v: Float, cancelled: Bool) {
        guard pointerDown else { return }
        pointerDown = false
        if moved {
            if scrollTarget == .drag {
                if dragStarted { sendDrag("up", u: lastU, v: lastV) }
                dragStarted = false
                dragPending = false
                velocity = .zero
            } else if CACurrentMediaTime() - lastMoveTime > 0.08 {
                velocity = .zero          // finger rested before lifting: no fling
            }
            return
        }
        velocity = .zero
        guard !cancelled, CACurrentMediaTime() - downTime < 1.0 else { return }
        click(u: u, v: v)
    }

    func scroll(dx: Float, dy: Float) {
        pendingScroll.x += CGFloat(dx) * webView.bounds.width
        pendingScroll.y += CGFloat(dy) * webView.bounds.height
        if scrollTarget == .unknown, !pointerDown { scrollTarget = .element }
    }

    /// Finds what a drag at (u, v) should move: an inner scroll container, the document, or (maps, canvases)
    /// nothing scrollable at all — then the drag is forwarded as pointer events.
    private func probeScrollTarget(u: Float, v: Float, token: Int) {
        let js = """
        (function(u,v){var vv=window.visualViewport;
        var x=vv?(vv.offsetLeft+u*vv.width):u*window.innerWidth;var y=vv?(vv.offsetTop+v*vv.height):v*window.innerHeight;
        var el=document.elementFromPoint(x,y);
        while(el&&el!==document.body&&el!==document.documentElement){var s=getComputedStyle(el);
        if((/(auto|scroll|overlay)/.test(s.overflowY)&&el.scrollHeight>el.clientHeight+1)||
           (/(auto|scroll|overlay)/.test(s.overflowX)&&el.scrollWidth>el.clientWidth+1)){window.__sosScroll=el;return 'element';}
        el=el.parentElement;}
        window.__sosScroll=null;var se=document.scrollingElement||document.documentElement;
        if(se&&(se.scrollHeight>se.clientHeight+1||se.scrollWidth>se.clientWidth+1))return 'document';
        return 'drag';})(\(Double(u)),\(Double(v)))
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            let kind = (result as? String) ?? "document"
            Task { @MainActor in self?.applyProbe(kind, token: token) }
        }
    }

    private func applyProbe(_ kind: String, token: Int) {
        guard token == pointerToken else { return }
        switch kind {
        case "element": scrollTarget = .element
        case "drag":
            scrollTarget = .drag
            pendingScroll = .zero
            velocity = .zero
            if moved, pointerDown { dragPending = true }
        default: scrollTarget = .document
        }
    }

    private func flushScroll(dt: CFTimeInterval) {
        if !pointerDown, velocity != .zero {
            pendingScroll.x += velocity.x * CGFloat(dt)
            pendingScroll.y += velocity.y * CGFloat(dt)
            let decay = CGFloat(exp(-4.0 * dt))
            velocity.x *= decay
            velocity.y *= decay
            if hypot(velocity.x, velocity.y) < 20 { velocity = .zero }
        }
        guard pendingScroll != .zero else { return }
        switch scrollTarget {
        case .unknown:
            return                                       // wait for the probe (a few ms)
        case .drag:
            pendingScroll = .zero
        case .document:
            let sv = webView.scrollView
            let inset = sv.adjustedContentInset
            let maxX = max(-inset.left, sv.contentSize.width - sv.bounds.width + inset.right)
            let maxY = max(-inset.top, sv.contentSize.height - sv.bounds.height + inset.bottom)
            var offset = sv.contentOffset
            offset.x = (offset.x + pendingScroll.x).clamped(to: -inset.left...maxX)
            offset.y = (offset.y + pendingScroll.y).clamped(to: -inset.top...maxY)
            pendingScroll = .zero
            if offset != sv.contentOffset {
                sv.setContentOffset(offset, animated: false)
            } else if !pointerDown {
                velocity = .zero                         // reached the end of the page
            }
        case .element:
            guard !scrollJSInFlight else { return }
            let zoom = max(webView.scrollView.zoomScale, 0.01)
            let dx = Double(pendingScroll.x / zoom)
            let dy = Double(pendingScroll.y / zoom)
            pendingScroll = .zero
            scrollJSInFlight = true
            let js = "(function(dx,dy){var t=window.__sosScroll;if(t&&t.isConnected){t.scrollBy(dx,dy);}else{window.scrollBy(dx,dy);}})(\(dx),\(dy))"
            webView.evaluateJavaScript(js) { [weak self] _, _ in
                Task { @MainActor in self?.scrollJSInFlight = false }
            }
        }
    }

    private func flushDrag() {
        guard scrollTarget == .drag, moved else { return }
        if !dragStarted, pointerDown {
            dragStarted = true
            sendDrag("down", u: downU, v: downV)
        }
        guard dragStarted, dragPending, !dragJSInFlight else { return }
        dragPending = false
        dragJSInFlight = true
        sendDrag("move", u: lastU, v: lastV) { [weak self] in self?.dragJSInFlight = false }
    }

    /// Synthetic pointer + mouse drag (pans Google Maps and other canvas / drag surfaces).
    private func sendDrag(_ phase: String, u: Float, v: Float, completion: (@MainActor @Sendable () -> Void)? = nil) {
        let js = """
        (function(t,u,v){var vv=window.visualViewport;
        var x=vv?(vv.offsetLeft+u*vv.width):u*window.innerWidth;var y=vv?(vv.offsetTop+v*vv.height):v*window.innerHeight;
        var el=(t==='down')?document.elementFromPoint(x,y):(window.__sosDrag||document.elementFromPoint(x,y));
        if(!el)return;if(t==='down')window.__sosDrag=el;
        var o={bubbles:true,cancelable:true,composed:true,view:window,clientX:x,clientY:y,screenX:x,screenY:y,
        button:0,buttons:(t==='up'?0:1),pointerId:1,pointerType:'mouse',isPrimary:true};
        var names={down:['pointerdown','mousedown'],move:['pointermove','mousemove'],up:['pointerup','mouseup']}[t];
        try{el.dispatchEvent(new (window.PointerEvent||MouseEvent)(names[0],o));}catch(e){}
        el.dispatchEvent(new MouseEvent(names[1],o));
        if(t==='up')window.__sosDrag=null;})('\(phase)',\(Double(u)),\(Double(v)))
        """
        webView.evaluateJavaScript(js) { _, _ in
            guard let completion else { return }
            Task { @MainActor in completion() }
        }
    }

    /// Centre of the first visible text field of the page in window coordinates (0…1), the same space as
    /// `pointerBegan(u:v:)`. Used by the CI screenshot driver to tap a field through the real touch path.
    func locateEditableField() async -> (u: Float, v: Float)? {
        let js = """
        (function(){var q=document.querySelectorAll('textarea,input[type=search],input[type=text],input:not([type]),[contenteditable="true"],[role="textbox"]');
        var vv=window.visualViewport;var w=vv?vv.width:window.innerWidth,h=vv?vv.height:window.innerHeight;
        var ox=vv?vv.offsetLeft:0,oy=vv?vv.offsetTop:0;
        for(var i=0;i<q.length;i++){var r=q[i].getBoundingClientRect();
        if(r.width>20&&r.height>10&&r.bottom>0&&r.top<h&&r.right>0&&r.left<w){
        return ((r.left+r.width/2-ox)/w)+','+((r.top+r.height/2-oy)/h);}}return '';})()
        """
        let text: String = await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(js) { result, _ in
                continuation.resume(returning: (result as? String) ?? "")
            }
        }
        let parts = text.split(separator: ",").compactMap { Float($0) }
        guard parts.count == 2, (0...1).contains(parts[0]), (0...1).contains(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }

    /// A page field took focus (`sosFocus` from `WebKeyboardSuppressor.focusScript`). Within 2 s of a tap in
    /// this page it opens the glass keyboard (fields that a search button reveals and focuses a moment later);
    /// a page's own autofocus on load does not pop a keyboard up.
    func pageFieldFocused(editable: Bool) {
        guard editable, CACurrentMediaTime() - lastPageTap < 2.0 else { return }
        onTextFieldTap?(self, true)
    }

    /// Tap: pointer / mouse / click sequence at the touched CSS point; reports whether a text field took focus.
    private func click(u: Float, v: Float) {
        lastPageTap = CACurrentMediaTime()
        let js = """
        (function(u,v){var vv=window.visualViewport;
        var x=vv?(vv.offsetLeft+u*vv.width):u*window.innerWidth;var y=vv?(vv.offsetTop+v*vv.height):v*window.innerHeight;
        var el=document.elementFromPoint(x,y);if(!el)return false;
        var o={bubbles:true,cancelable:true,composed:true,view:window,clientX:x,clientY:y,screenX:x,screenY:y,
        button:0,buttons:1,pointerId:1,pointerType:'touch',isPrimary:true};
        var P=window.PointerEvent||MouseEvent;
        try{el.dispatchEvent(new P('pointerdown',o));}catch(e){}
        el.dispatchEvent(new MouseEvent('mousedown',o));
        o.buttons=0;
        try{el.dispatchEvent(new P('pointerup',o));}catch(e){}
        el.dispatchEvent(new MouseEvent('mouseup',o));
        var field=el.closest?el.closest('input,textarea,[contenteditable],[role="textbox"]'):null;
        if(field&&field.focus){field.focus();}
        el.dispatchEvent(new MouseEvent('click',o));
        function editable(e){if(!e)return false;if(e.isContentEditable)return true;
        var t=(e.tagName||'').toLowerCase();if(e.disabled||e.readOnly)return false;
        if(t==='textarea')return true;
        if(t==='input'){var ty=(e.getAttribute('type')||'text').toLowerCase();
        return ['text','search','email','url','tel','password','number'].indexOf(ty)>=0;}
        return !!(e.getAttribute&&e.getAttribute('role')==='textbox');}
        return editable(document.activeElement)||editable(field);})(\(Double(u)),\(Double(v)))
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            let editable = (result as? Bool) ?? false
            Task { @MainActor in
                guard let self else { return }
                self.onTextFieldTap?(self, editable)
            }
        }
    }

    // MARK: Controls

    func perform(_ control: WindowControl) {
        switch control {
        case .back: if webView.canGoBack { webView.goBack() }
        case .forward: if webView.canGoForward { webView.goForward() }
        case .scrollTop: scrollToTop()
        default: break
        }
    }

    /// "To top": the document (native scroll view, smooth) plus the inner scroller last touched and the page's
    /// main / feed containers (YouTube, Instagram, ChatGPT keep their content in inner scrollers).
    private func scrollToTop() {
        velocity = .zero
        pendingScroll = .zero
        let sv = webView.scrollView
        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: -sv.adjustedContentInset.top), animated: true)
        let js = """
        (function(){var o={top:0,behavior:'smooth'};try{window.scrollTo(o);}catch(e){window.scrollTo(0,0);}
        var list=[window.__sosScroll].concat(Array.prototype.slice.call(
          document.querySelectorAll('main,[role="main"],[role="feed"],#contents,#primary')));
        list.forEach(function(el){if(el&&el.scrollTop>0){try{el.scrollTo(o);}catch(e){el.scrollTop=0;}}});})()
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func navigate(to text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" {
            webView.load(Self.request(url))
        } else if trimmed.contains("."), !trimmed.contains(" "), let url = URL(string: "https://" + trimmed) {
            webView.load(Self.request(url))
        } else {
            let q = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            if let url = URL(string: "https://www.google.com/search?q=\(q)") { webView.load(Self.request(url)) }
        }
    }

    /// Types text into the page's focused element (inputs, textareas and rich editors such as ChatGPT /
    /// WhatsApp, which only react to real editing commands).
    func insertText(_ text: String) {
        guard let data = try? JSONEncoder().encode(text), let literal = String(data: data, encoding: .utf8) else { return }
        let js = """
        (function(t){var f=window.__sosField;var el=(f&&f.isConnected)?f:document.activeElement;if(!el)return;
        if(el!==document.activeElement&&el.focus){try{el.focus({preventScroll:true});}catch(e){el.focus();}}
        try{if(document.execCommand&&document.execCommand('insertText',false,t))return;}catch(e){}
        if(el.isContentEditable)return;
        var proto=el.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;
        var d=Object.getOwnPropertyDescriptor(proto,'value');if(!d||!d.set)return;
        d.set.call(el,(el.value||'')+t);
        el.dispatchEvent(new Event('input',{bubbles:true}));})(\(literal))
        """
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    func pressKey(_ key: String) {
        let code = key == "Enter" ? 13 : (key == "Backspace" ? 8 : 0)
        let js = """
        (function(k,c){var f=window.__sosField;var el=(f&&f.isConnected)?f:(document.activeElement||document.body);
        if(el!==document.activeElement&&el.focus){try{el.focus({preventScroll:true});}catch(e){el.focus();}}
        if(k==='Backspace'){try{if(document.execCommand&&document.execCommand('delete',false))return;}catch(e){}
          if('value' in el&&!el.isContentEditable){
            var proto=el.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;
            var d=Object.getOwnPropertyDescriptor(proto,'value');
            if(d&&d.set){d.set.call(el,(el.value||'').slice(0,-1));el.dispatchEvent(new Event('input',{bubbles:true}));}}
          return;}
        var handled=false;
        ['keydown','keypress','keyup'].forEach(function(t){
          var e=new KeyboardEvent(t,{key:k,code:k,keyCode:c,which:c,bubbles:true,cancelable:true});
          if(!el.dispatchEvent(e))handled=true;});
        if(k==='Enter'&&!handled&&el.form){if(el.form.requestSubmit){el.form.requestSubmit();}else{el.form.submit();}}
        })('\(key)',\(code))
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
            webView.load(Self.request(url))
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
