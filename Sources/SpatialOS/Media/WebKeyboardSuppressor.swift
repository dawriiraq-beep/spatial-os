import ObjectiveC
import UIKit
@preconcurrency import WebKit

/// Keeps iOS's own keyboard (and its form accessory bar) away from every hosted `WKWebView`; SpatialOS types
/// into pages with the floating glass keyboard instead (`SpatialTextInputBridge` → `WebWindowContent.insertText`).
///
/// Two layers, neither of which blurs the field (the glass keyboard needs the page's focused element to stay
/// focused — `execCommand('insertText')` and the value setter type into `document.activeElement`):
///  1. Native: the first responder inside a web view is WebKit's private content view, not the `WKWebView`, so
///     setting `inputView` on the web view does nothing. The content view gets a runtime subclass whose
///     `inputView` is an empty zero-height view and whose `inputAccessoryView` is nil — UIKit then has no
///     keyboard to raise, while the DOM focus and caret stay intact.
///  2. Page: a document-start user script (`focusScript`) sets `inputmode="none"` on every field the moment it
///     takes focus (WebKit shows no virtual keyboard for it), remembers it as `window.__sosField`, and posts
///     `sosFocus` so the app can open the glass keyboard under the window.
@MainActor
enum WebKeyboardSuppressor {
    /// Zero-height input view shared by all web views (created on the main thread in `install`).
    nonisolated(unsafe) private static var emptyInputView: UIView?
    /// Runtime subclasses, keyed by the content view's original class name.
    private static var subclasses: [String: AnyClass] = [:]

    static let messageName = "sosFocus"

    /// Swaps the web view's content view to the keyboard-less subclass. Safe to call more than once.
    static func install(on webView: WKWebView) {
        if emptyInputView == nil {
            let view = UIView(frame: .zero)
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
            emptyInputView = view
        }
        guard let content = webView.scrollView.subviews.first(where: {
            NSStringFromClass(type(of: $0)).hasPrefix("WKContent")
        }) else { return }
        guard let base = object_getClass(content) else { return }
        let baseName = NSStringFromClass(base)
        if baseName.hasPrefix("SOSNoKeyboard_") { return }
        guard let subclass = subclass(of: base, named: baseName) else { return }
        object_setClass(content, subclass)
    }

    private static func subclass(of base: AnyClass, named baseName: String) -> AnyClass? {
        if let cached = subclasses[baseName] { return cached }
        let name = "SOSNoKeyboard_" + baseName
        if let existing = NSClassFromString(name) {
            subclasses[baseName] = existing
            return existing
        }
        guard let subclass = objc_allocateClassPair(base, name, 0) else { return nil }
        let inputViewBlock: @convention(block) (AnyObject) -> UIView? = { _ in
            WebKeyboardSuppressor.emptyInputView
        }
        let accessoryBlock: @convention(block) (AnyObject) -> UIView? = { _ in nil }
        class_addMethod(subclass, #selector(getter: UIResponder.inputView),
                        imp_implementationWithBlock(inputViewBlock), "@@:")
        class_addMethod(subclass, #selector(getter: UIResponder.inputAccessoryView),
                        imp_implementationWithBlock(accessoryBlock), "@@:")
        objc_registerClassPair(subclass)
        subclasses[baseName] = subclass
        return subclass
    }

    /// Document-start script for every frame: no virtual keyboard for focused fields, the field is remembered
    /// for the glass keyboard, and the app is told (`sosFocus`) so it can open the glass keyboard.
    static let focusScript = WKUserScript(source: """
        (function(){if(window.__sosKbd)return;window.__sosKbd=true;
        function editable(e){if(!e)return false;if(e.isContentEditable)return true;
        var t=(e.tagName||'').toLowerCase();if(e.disabled||e.readOnly)return false;
        if(t==='textarea')return true;
        if(t==='input'){var ty=(e.getAttribute('type')||'text').toLowerCase();
        return ['text','search','email','url','tel','password','number'].indexOf(ty)>=0;}
        return !!(e.getAttribute&&e.getAttribute('role')==='textbox');}
        document.addEventListener('focusin',function(ev){var t=ev.target;if(!editable(t))return;
        try{if(t.getAttribute('inputmode')!=='none')t.setAttribute('inputmode','none');}catch(x){}
        window.__sosField=t;
        try{window.webkit.messageHandlers.sosFocus.postMessage({editable:true,top:window===window.top});}catch(x){}
        },true);})();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false)
}

/// Weak bridge for the `sosFocus` message (the user content controller retains its handlers strongly).
@MainActor
final class WebFocusMessageProxy: NSObject, WKScriptMessageHandler {
    weak var owner: WebWindowContent?

    init(owner: WebWindowContent) {
        self.owner = owner
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == WebKeyboardSuppressor.messageName else { return }
        let body = message.body as? [String: Any]
        let editable = (body?["editable"] as? Bool) ?? false
        owner?.pageFieldFocused(editable: editable)
    }
}
