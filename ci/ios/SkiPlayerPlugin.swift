import UIKit
import AVFoundation
import Capacitor
import MobileVLCKit

@objc(SkiPlayerPlugin)
public class SkiPlayerPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "SkiPlayerPlugin"
    public let jsName = "SkiPlayer"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "play", returnType: CAPPluginReturnPromise)
    ]

    @objc func play(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard let s = call.getString("url"), let url = URL(string: s) else {
                call.resolve(["error": "bad url"]); return
            }
            let vc = SkiPlayerVC()
            vc.url = url
            vc.titleText = call.getString("title") ?? ""
            vc.subText = call.getString("sub") ?? ""
            vc.startMs = Int32(call.getInt("pos") ?? 0)
            vc.boostDb = call.getInt("boost") ?? 0
            if let hs = call.getString("hdr"), !hs.isEmpty, let hd = hs.data(using: .utf8), let ho = try? JSONSerialization.jsonObject(with: hd) as? [String: String] { vc.hdr = ho }
            vc.lang = call.getString("lang") ?? ""
            vc.hasNext = call.getBool("next") ?? false
            vc.askWatching = call.getBool("ask") ?? false
            vc.badges = (call.getArray("badges") as? [String]) ?? []
            vc.pg = (call.getArray("pg") as? [[String: Any]] ?? []).map { (($0["n"] as? String) ?? "", ($0["l"] as? String) ?? "") }
            vc.episodes = (call.getArray("episodes") as? [[String: Any]] ?? []).map {
                (($0["s"] as? Int) ?? 0, ($0["e"] as? Int) ?? 0, ($0["t"] as? String) ?? "")
            }
            vc.subs = (call.getArray("subs") as? [[String: Any]] ?? []).compactMap {
                guard let u = $0["url"] as? String, let uu = URL(string: u) else { return nil }
                return (uu, ($0["lang"] as? String) ?? "Sub")
            }
            vc.modalPresentationStyle = .fullScreen
            guard let host = self.bridge?.viewController else { call.resolve(["error": "no view"]); return }
            vc.onDone = { [weak self] res in
                // Re-apply the safe area so the page isn't left under the status bar
                host.setNeedsStatusBarAppearanceUpdate()
                host.view.setNeedsLayout(); host.view.layoutIfNeeded()
                host.additionalSafeAreaInsets = UIEdgeInsets(top: 0.5, left: 0, bottom: 0, right: 0)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    host.additionalSafeAreaInsets = .zero
                    host.view.setNeedsLayout(); host.view.layoutIfNeeded()
                    if let wv = self?.bridge?.webView {
                        wv.scrollView.contentOffset = .zero
                        wv.evaluateJavaScript("window.dispatchEvent(new Event('resize'))", completionHandler: nil)
                    }
                }
                call.resolve(res)
            }
            host.present(vc, animated: true)
        }
    }
}

final class SkiPlayerVC: UIViewController, UIGestureRecognizerDelegate {
    var url: URL!
    var titleText = ""
    var subText = ""
    var startMs: Int32 = 0
    var boostDb = 0
    var hdr: [String: String] = [:]
    var hasNext = false
    var askWatching = false
    var badges: [String] = []
    var pg: [(String, String)] = []
    var episodes: [(Int, Int, String)] = []
    var subs: [(URL, String)] = []
    var lang = ""
    var onDone: (([String: Any]) -> Void)?

    private let player = VLCMediaPlayer()
    private let video = UIView()
    private let controls = UIView()
    private let titleLbl = UILabel()
    private let subLbl = UILabel()
    private let endLbl = UILabel()
    private let playBtn = UIButton(type: .system)
    private let slider = UISlider()
    private let elapsedLbl = UILabel()
    private let remainLbl = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let pgCard = UILabel()
    private let endCard = UIView()
    private let endTitle = UILabel()
    private let endPrimary = UIButton(type: .system)
    private let endSecondary = UIButton(type: .system)
    private var timer: Timer?
    private var hideTimer: Timer?
    private var countdown: Timer?
    private var started = false
    private var finished = false
    private var seeking = false
    private var ended = false
    private var lastPos: Int32 = 0
    private var lastDur: Int32 = 0
    private var aspectMode = 0
    private let aspectNames = ["Fit", "Fill", "16:9", "4:3", "Stretch"]
    private var openedAt = Date()

    private var leaving = false
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { leaving ? .allButUpsideDown : .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true

        video.frame = view.bounds
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(video)
        let catcher = UIButton(type: .custom)
        catcher.frame = view.bounds
        catcher.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        catcher.addTarget(self, action: #selector(toggleControls), for: .touchUpInside)
        view.addSubview(catcher)

        buildControls()
        buildCards()

        spinner.color = .white
        spinner.center = view.center
        spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
        view.addSubview(spinner)
        spinner.startAnimating()

        player.drawable = video
        openMedia()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        scheduleHide()
    }

    private var userPaused = false
    private var reopening = false
    private var stallPos: Int32 = -1
    private var stallSince = Date()
    private var retries = 0
    private func openMedia(resumeAt: Int32 = 0) {
        let media = VLCMedia(url: url)
        var vopts: [String: Any] = ["network-caching": 4000, "http-user-agent": "Mozilla/5.0 (iPhone) SkiMedia"]
        for (k, v) in hdr { let lk = k.lowercased(); if lk == "user-agent" { vopts["http-user-agent"] = v } else if lk == "referer" || lk == "referrer" { vopts["http-referrer"] = v } }
        media.addOptions(vopts)
        player.media = media
        player.play()
        if resumeAt > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self = self, !self.finished else { return }
                self.player.time = VLCTime(int: resumeAt)
            }
        }
    }
    /// First play often freezes on a cold stream; reopening (what a manual restart does) fixes it.
    private func watchStall(_ pos: Int32) {
        if seeking || ended || !started { stallPos = -1; return }
        let waiting = !player.isPlaying
        if pos != stallPos { stallPos = pos; stallSince = Date(); return }
        _ = waiting
        if Date().timeIntervalSince(stallSince) > 7 && retries < 3 {
            retries += 1
            stallSince = Date()
            spinner.startAnimating()
            reopening = true
            player.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.reopening = false }
            openMedia(resumeAt: max(pos, startMs > 5000 ? startMs : 0))
        }
    }

    private func mkButton(_ title: String, _ sel: Selector, size: CGFloat = 15) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: size, weight: .semibold)
        b.tintColor = .white
        b.addTarget(self, action: sel, for: .touchUpInside)
        return b
    }

    private func buildControls() {
        controls.frame = view.bounds
        controls.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controls.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        view.addSubview(controls)
        let dbl = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        dbl.numberOfTapsRequired = 2
        dbl.delegate = self
        controls.addGestureRecognizer(dbl)
        let tap = UITapGestureRecognizer(target: self, action: #selector(toggleControls))
        tap.require(toFail: dbl)
        tap.delegate = self
        controls.addGestureRecognizer(tap)

        let close = mkButton("✕", #selector(closeTapped), size: 22)
        titleLbl.text = titleText
        titleLbl.font = .systemFont(ofSize: 17, weight: .bold)
        titleLbl.textColor = .white
        subLbl.text = ([subText] + badges).filter { !$0.isEmpty }.joined(separator: "  ·  ")
        subLbl.font = .systemFont(ofSize: 13)
        subLbl.textColor = UIColor.white.withAlphaComponent(0.75)
        endLbl.font = .systemFont(ofSize: 14, weight: .semibold)
        endLbl.textColor = .white
        endLbl.textAlignment = .right

        let titles = UIStackView(arrangedSubviews: [titleLbl, subLbl])
        titles.axis = .vertical
        close.setContentHuggingPriority(.required, for: .horizontal)
        endLbl.setContentHuggingPriority(.required, for: .horizontal)
        endLbl.setContentCompressionResistancePriority(.required, for: .horizontal)
        titles.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let top = UIStackView(arrangedSubviews: [close, titles, endLbl])
        top.distribution = .fill
        top.axis = .horizontal
        top.spacing = 14
        top.alignment = .center
        top.translatesAutoresizingMaskIntoConstraints = false
        controls.addSubview(top)

        let back = mkButton("⟲10", #selector(back10), size: 22)
        playBtn.setTitle("❚❚", for: .normal)
        playBtn.titleLabel?.font = .systemFont(ofSize: 36, weight: .bold)
        playBtn.tintColor = .white
        playBtn.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        let fwd = mkButton("10⟳", #selector(fwd10), size: 22)
        let mid = UIStackView(arrangedSubviews: [back, playBtn, fwd])
        mid.axis = .horizontal
        mid.spacing = 56
        mid.alignment = .center
        mid.translatesAutoresizingMaskIntoConstraints = false
        controls.addSubview(mid)

        slider.minimumValue = 0
        slider.maximumValue = 1
        let dot = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { _ in
            UIColor.white.setFill(); UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 16, height: 16)).fill()
        }
        slider.setThumbImage(dot, for: .normal)
        slider.setThumbImage(dot, for: .highlighted)
        slider.tintColor = UIColor(red: 0.2, green: 0.8, blue: 0.95, alpha: 1)
        slider.addTarget(self, action: #selector(seekBegan), for: .touchDown)
        slider.addTarget(self, action: #selector(seekEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        for l in [elapsedLbl, remainLbl] {
            l.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            l.textColor = .white
        }
        elapsedLbl.text = "0:00"
        remainLbl.text = "-0:00"
        let bar = UIStackView(arrangedSubviews: [elapsedLbl, slider, remainLbl])
        bar.axis = .horizontal
        bar.spacing = 10
        bar.alignment = .center

        var btns: [UIView] = [mkButton("Audio", #selector(pickAudio)), mkButton("Subtitles", #selector(pickSubs)), mkButton("Screen: Fit", #selector(cycleAspect))]
        if !episodes.isEmpty { btns.append(mkButton("Episodes", #selector(pickEpisode))) }
        if hasNext { btns.append(mkButton("Next ▶", #selector(nextTapped))) }
        let row = UIStackView(arrangedSubviews: btns)
        row.axis = .horizontal
        row.spacing = 26
        row.distribution = .equalSpacing
        let bottom = UIStackView(arrangedSubviews: [bar, row])
        bottom.axis = .vertical
        bottom.spacing = 8
        bottom.translatesAutoresizingMaskIntoConstraints = false
        controls.addSubview(bottom)

        let g = controls.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: g.topAnchor, constant: 12),
            top.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 20),
            top.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -20),
            mid.centerXAnchor.constraint(equalTo: controls.centerXAnchor),
            mid.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            bottom.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 24),
            bottom.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -24),
            bottom.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -14)
        ])
    }

    private func buildCards() {
        pgCard.numberOfLines = 0
        pgCard.font = .systemFont(ofSize: 13, weight: .medium)
        pgCard.textColor = .white
        pgCard.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        pgCard.layer.cornerRadius = 10
        pgCard.layer.masksToBounds = true
        pgCard.isHidden = true
        pgCard.frame = CGRect(x: 24, y: 60, width: 300, height: 120)
        view.addSubview(pgCard)

        endCard.backgroundColor = UIColor.black.withAlphaComponent(0.85)
        endCard.layer.cornerRadius = 16
        endCard.isHidden = true
        endTitle.font = .systemFont(ofSize: 20, weight: .bold)
        endTitle.textColor = .white
        endTitle.textAlignment = .center
        endTitle.numberOfLines = 0
        endPrimary.titleLabel?.font = .systemFont(ofSize: 17, weight: .bold)
        endPrimary.backgroundColor = .white
        endPrimary.setTitleColor(.black, for: .normal)
        endPrimary.layer.cornerRadius = 10
        endPrimary.addTarget(self, action: #selector(endPrimaryTapped), for: .touchUpInside)
        endSecondary.setTitle("Exit", for: .normal)
        endSecondary.tintColor = .white
        endSecondary.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        let st = UIStackView(arrangedSubviews: [endTitle, endPrimary, endSecondary])
        st.axis = .vertical
        st.spacing = 14
        st.translatesAutoresizingMaskIntoConstraints = false
        endCard.addSubview(st)
        endCard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(endCard)
        NSLayoutConstraint.activate([
            endCard.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            endCard.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            endCard.widthAnchor.constraint(equalToConstant: 340),
            st.topAnchor.constraint(equalTo: endCard.topAnchor, constant: 22),
            st.bottomAnchor.constraint(equalTo: endCard.bottomAnchor, constant: -18),
            st.leadingAnchor.constraint(equalTo: endCard.leadingAnchor, constant: 22),
            st.trailingAnchor.constraint(equalTo: endCard.trailingAnchor, constant: -22),
            endPrimary.heightAnchor.constraint(equalToConstant: 46)
        ])
    }

    private func fmt(_ ms: Int32) -> String {
        let t = max(0, Int(ms) / 1000)
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    private func tick() {
        if finished { return }
        if seeking { lastTouch = Date() }
        if !controls.isHidden && !ended && !seeking && player.isPlaying && Date().timeIntervalSince(lastTouch) > 4 { controls.isHidden = true }
        let pos = player.time.intValue
        let dur = player.media?.length.intValue ?? 0
        if pos > 0 { lastPos = pos }
        if dur > 0 { lastDur = dur }
        let st = player.state
        if !started && Date().timeIntervalSince(openedAt) > 75 { finish(["error": "timed out"]); return }
        if st == .error { finish(["error": "playback failed"]); return }
        if reopening { return }
        if st == .ended || st == .stopped, started, !ended { onEnded(); return }
        if player.isPlaying {
            if !started {
                started = true
                if boostDb > 0 { player.audio?.volume = Int32(min(200.0, 100.0 * pow(10.0, Double(boostDb) / 20.0))) }
                lastTouch = Date()
                controls.isHidden = false
                spinner.stopAnimating()
                if startMs > 5000 { player.time = VLCTime(int: startMs) }
                for s in subs { player.addPlaybackSlave(s.0, type: .subtitle, enforce: false) }
                if lang == "pl" {
                    let an = player.audioTrackNames as? [Any] ?? [], ai = player.audioTrackIndexes as? [Any] ?? []
                    for (k, n) in an.enumerated() where k < ai.count {
                        let t = String(describing: n).lowercased()
                        if t.contains("polish") || t.contains("polski") || t.contains("[pl]") || t.contains("(pl)") || t == "pl" {
                            if let v = (ai[k] as? NSNumber)?.int32Value { player.currentAudioTrackIndex = v }
                            break
                        }
                    }
                }
                showPG()
            }
            spinner.stopAnimating()
        } else if st == .buffering || st == .opening {
            spinner.startAnimating()
        }
        if started && !userPaused { watchStall(pos) }
        playBtn.setTitle(player.isPlaying ? "❚❚" : "▶", for: .normal)
        if !seeking && dur > 0 {
            slider.value = Float(pos) / Float(dur)
            elapsedLbl.text = fmt(pos)
            remainLbl.text = "-" + fmt(dur - pos)
            let end = Date().addingTimeInterval(Double(dur - pos) / 1000)
            let f = DateFormatter(); f.dateFormat = "h:mm a"
            endLbl.text = "Ends " + f.string(from: end)
        }
    }

    private func showPG() {
        guard startMs < 5000, !pg.isEmpty else { return }
        let lines = pg.prefix(5).map { "\($0.0): \($0.1)" }.joined(separator: "\n")
        pgCard.text = "  Parents guide\n" + lines.split(separator: "\n").map { "  " + $0 }.joined(separator: "\n") + "\n"
        let w = min(view.bounds.width - 48, 360)
        let h = pgCard.sizeThatFits(CGSize(width: w, height: 400)).height
        pgCard.frame = CGRect(x: 24, y: 60, width: w, height: h)
        pgCard.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in self?.pgCard.isHidden = true }
    }

    private func onEnded() {
        ended = true
        controls.isHidden = true
        endCard.isHidden = false
        if askWatching {
            endTitle.text = "Are you still watching?"
            endPrimary.setTitle(hasNext ? "Continue" : "Close", for: .normal)
        } else if hasNext {
            var n = 8
            endTitle.text = "Up next in \(n)"
            endPrimary.setTitle("Play now", for: .normal)
            countdown = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
                n -= 1
                if n <= 0 { t.invalidate(); self?.finishNext(asked: false) }
                else { self?.endTitle.text = "Up next in \(n)" }
            }
        } else {
            finish([:])
        }
    }

    @objc private func endPrimaryTapped() {
        if hasNext { finishNext(asked: askWatching) } else { closeTapped() }
    }

    private func finishNext(asked: Bool) {
        countdown?.invalidate()
        finish(["next": true, "ended": true, "asked": asked])
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var v: UIView? = touch.view
        while let x = v { if x is UIControl { return false }; v = x.superview }
        return true
    }

    @objc private func toggleControls() {
        if ended { return }
        controls.isHidden.toggle()
        if !controls.isHidden { scheduleHide() }
    }

    private var lastTouch = Date()
    private func scheduleHide() { lastTouch = Date() }

    @objc private func togglePlay() {
        if player.isPlaying { userPaused = true; player.pause() } else { userPaused = false; player.play() }
        scheduleHide()
    }
    private func seekBy(_ secs: Int32) {
        let dur = player.media?.length.intValue ?? 0
        if player.isSeekable || dur > 0 {
            let cur = player.time.intValue
            var target = cur + secs * 1000
            if target < 0 { target = 0 }
            if dur > 0 && target > dur - 500 { target = max(0, dur - 500) }
            player.time = VLCTime(int: target)
            if dur > 0 { player.position = Float(target) / Float(dur) }
        } else if secs > 0 {
            player.jumpForward(secs)
        } else {
            player.jumpBackward(-secs)
        }
        lastPos = player.time.intValue
        scheduleHide()
    }
    @objc private func back10() { seekBy(-10) }
    @objc private func fwd10() { seekBy(10) }
    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        let x = g.location(in: view).x
        if x < view.bounds.width / 2 { seekBy(-10) } else { seekBy(10) }
    }
    @objc private func seekBegan() { seeking = true; lastTouch = Date() }
    @objc private func seekEnded() {
        let dur = player.media?.length.intValue ?? 0
        if dur > 0 { player.time = VLCTime(int: Int32(Float(dur) * slider.value)) }
        seeking = false
        scheduleHide()
    }
    @objc private func cycleAspect(_ b: UIButton) {
        aspectMode = (aspectMode + 1) % aspectNames.count
        let name = aspectNames[aspectMode]
        b.setTitle("Screen: " + name, for: .normal)
        player.scaleFactor = 0
        player.videoAspectRatio = nil
        let sc = UIScreen.main.scale
        let vs = player.videoSize
        switch name {
        case "Fill":
            if vs.width > 0 && vs.height > 0 {
                let f = max(video.bounds.width * sc / vs.width, video.bounds.height * sc / vs.height)
                player.scaleFactor = Float(f)
            }
        case "16:9": "16:9".withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
        case "4:3": "4:3".withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
        case "Stretch":
            let r = "\(Int(video.bounds.width)):\(Int(video.bounds.height))"
            r.withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
        default: break
        }
        scheduleHide()
    }
    @objc private func nextTapped() { finish(["next": true, "ended": false]) }
    @objc private func closeTapped() { finish([:]) }

    private func sheet(_ title: String, _ items: [(String, Int32)], current: Int32, apply: @escaping (Int32) -> Void) {
        let a = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for it in items {
            let act = UIAlertAction(title: (it.1 == current ? "✓ " : "") + it.0, style: .default) { _ in apply(it.1) }
            a.addAction(act)
        }
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.popoverPresentationController?.sourceView = view
        a.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 40, width: 1, height: 1)
        present(a, animated: true)
    }

    private func tracks(_ names: [Any]?, _ idx: [Any]?) -> [(String, Int32)] {
        guard let n = names, let i = idx, n.count == i.count else { return [] }
        return (0..<n.count).map { (String(describing: n[$0]), (i[$0] as? NSNumber)?.int32Value ?? -1) }
    }

    @objc private func pickAudio() {
        let t = tracks(player.audioTrackNames, player.audioTrackIndexes)
        guard !t.isEmpty else { return }
        sheet("Audio", t, current: player.currentAudioTrackIndex) { [weak self] i in self?.player.currentAudioTrackIndex = i }
    }
    @objc private func pickSubs() {
        let t = tracks(player.videoSubTitlesNames, player.videoSubTitlesIndexes)
        guard !t.isEmpty else { return }
        sheet("Subtitles", t, current: player.currentVideoSubTitleIndex) { [weak self] i in self?.player.currentVideoSubTitleIndex = i }
    }
    @objc private func pickEpisode() {
        let a = UIAlertController(title: "Episodes", message: nil, preferredStyle: .actionSheet)
        for e in episodes.prefix(60) {
            a.addAction(UIAlertAction(title: "S\(e.0)E\(e.1)  \(e.2)", style: .default) { [weak self] _ in
                self?.finish(["ep": "\(e.0):\(e.1)"])
            })
        }
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.popoverPresentationController?.sourceView = view
        a.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 40, width: 1, height: 1)
        present(a, animated: true)
    }

    private func finish(_ extra: [String: Any]) {
        if finished { return }
        finished = true
        timer?.invalidate(); hideTimer?.invalidate(); countdown?.invalidate()
        let pos = player.time.intValue > 0 ? player.time.intValue : lastPos
        player.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        var res: [String: Any] = ["position": Int(pos), "duration": Int(lastDur), "ended": ended]
        for (k, v) in extra { res[k] = v }
        if extra["error"] != nil { res = extra }
        // Rotate the (now black) player back to portrait first, then close without animation,
        // so the app underneath never shows a sideways frame.
        video.isHidden = true; controls.isHidden = true; endCard.isHidden = true; pgCard.isHidden = true
        spinner.stopAnimating()
        view.backgroundColor = .black
        leaving = true
        if #available(iOS 16.0, *) {
            setNeedsUpdateOfSupportedInterfaceOrientations()
            if let scene = view.window?.windowScene {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            }
        } else {
            UIDevice.current.setValue(UIInterfaceOrientation.portrait.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.dismiss(animated: false) { self?.onDone?(res) }
        }
    }
}
