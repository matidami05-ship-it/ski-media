import UIKit
import AVFoundation
import WebKit
import Capacitor

@objc(SkiWebPlugin)
public class SkiWebPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "SkiWebPlugin"
    public let jsName = "SkiWeb"
    public let pluginMethods: [CAPPluginMethod] = [CAPPluginMethod(name: "open", returnType: CAPPluginReturnPromise)]

    @objc func open(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard let host = self.bridge?.viewController else { call.resolve(); return }
            if host.presentedViewController != nil { call.resolve(); return }
            let vc = SkiWebVC()
            vc.start = URL(string: call.getString("url") ?? "https://m.youtube.com/")!
            vc.modalPresentationStyle = .fullScreen
            host.present(vc, animated: true) { call.resolve() }
        }
    }
}

class SkiWebVC: UIViewController, WKNavigationDelegate, WKUIDelegate {
    var start = URL(string: "https://m.youtube.com/")!
    private var web: WKWebView!
    private let bar = UIView()
    override var prefersHomeIndicatorAutoHidden: Bool { false }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        try? AVAudioSessionHelper.playback()
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = WKWebsiteDataStore.default()   // persistent: stays signed in
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        web = WKWebView(frame: .zero, configuration: cfg)
        // Look like Safari so Google's sign-in accepts the web view
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.backgroundColor = .black
        web.isOpaque = false
        web.translatesAutoresizingMaskIntoConstraints = false

        bar.backgroundColor = UIColor(white: 0.07, alpha: 1)
        bar.translatesAutoresizingMaskIntoConstraints = false
        func btn(_ t: String, _ a: Selector) -> UIButton {
            let b = UIButton(type: .system); b.setTitle(t, for: .normal); b.setTitleColor(.white, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold); b.addTarget(self, action: a, for: .touchUpInside); return b
        }
        let close = btn("✕ Close", #selector(closeTapped)), back = btn("‹ Back", #selector(backTapped)), home = btn("Home", #selector(homeTapped))
        let st = UIStackView(arrangedSubviews: [back, home, UIView(), close])
        st.axis = .horizontal; st.distribution = .fill; st.spacing = 18
        st.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(st)
        view.addSubview(web); view.addSubview(bar)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: g.topAnchor), web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.trailingAnchor), web.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor), bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: view.bottomAnchor), bar.topAnchor.constraint(equalTo: g.bottomAnchor, constant: -44),
            st.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 16), st.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -16),
            st.topAnchor.constraint(equalTo: bar.topAnchor), st.heightAnchor.constraint(equalToConstant: 44)
        ])
        web.load(URLRequest(url: start))
    }
    @objc private func closeTapped() { dismiss(animated: true) }
    @objc private func backTapped() { if web.canGoBack { web.goBack() } }
    @objc private func homeTapped() { web.load(URLRequest(url: start)) }

    // Keep Google sign-in and popups inside the same view
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
        if a.targetFrame == nil { w.load(a.request) }
        return nil
    }
}

enum AVAudioSessionHelper {
    static func playback() throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playback, mode: .moviePlayback)
        try s.setActive(true)
    }
}
