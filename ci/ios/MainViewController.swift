import UIKit
import Capacitor

class MainViewController: CAPBridgeViewController {
    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(SkiPlayerPlugin())
        bridge?.registerPluginInstance(SkiWebPlugin())
        NotificationCenter.default.addObserver(forName: .capacitorOpenURL, object: nil, queue: .main) { [weak self] n in
            guard let d = n.object as? [String: Any], let u = d["url"] as? URL else { return }
            let s = u.absoluteString
            guard s.lowercased().hasPrefix("stremio://") || s.lowercased().contains("manifest.json") else { return }
            let esc = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            self?.bridge?.webView?.evaluateJavaScript("window.__skiPendingUrl='\(esc)';if(window.__skiInstall)window.__skiInstall('\(esc)')", completionHandler: nil)
        }
    }
}
