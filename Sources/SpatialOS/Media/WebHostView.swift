import SwiftUI
import UIKit
import WebKit

/// Off-screen (but in-window) container that keeps every WKWebView alive and painting.
/// It sits *underneath* the ARView, so web pages are only ever seen through RealityKit textures.
@MainActor
final class WebHostContainer: UIView {
    static let shared = WebHostContainer(frame: CGRect(x: 0, y: 0, width: 400, height: 800))

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        clipsToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func add(_ webView: WKWebView) {
        webView.frame.origin = .zero
        webView.alpha = 0.02
        addSubview(webView)
    }

    func remove(_ webView: WKWebView) {
        webView.removeFromSuperview()
    }
}

struct WebHostView: UIViewRepresentable {
    func makeUIView(context: Context) -> WebHostContainer {
        let host = WebHostContainer.shared
        host.removeFromSuperview()
        return host
    }

    func updateUIView(_ uiView: WebHostContainer, context: Context) {}
}
