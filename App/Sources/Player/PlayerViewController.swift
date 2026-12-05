import UIKit
import AVFoundation
import MediaPlayer
import MobileVLCKit
import FlixCore

/// How the picture fills the screen.
enum ZoomMode: Equatable {
    case fit, fill, stretch, original, zoom(CGFloat)

    var title: String {
        switch self {
        case .fit: return "Fit to Screen"
        case .fill: return "Fill Screen (Crop)"
        case .stretch: return "Stretch"
        case .original: return "Original Size (100%)"
        case .zoom(let k): return "Zoom " + (k == 1.25 ? "1.25" : k == 1.5 ? "1.5" : String(format: "%.0f", k)) + "×"
        }
    }

    static let all: [ZoomMode] = [.fit, .fill, .stretch, .original, .zoom(1.25), .zoom(1.5), .zoom(2)]
}

/// Full-screen player built on VLC (MobileVLCKit): plays every codec and container the servers
/// carry, with embedded and external subtitles, audio tracks, zoom modes and gestures.
final class PlayerViewController: UIViewController, UIGestureRecognizerDelegate {
    // MARK: state
    private let item: Item
    private let entries: [PlayEntry]
    private var index: Int
    private let startAt: Double
    private let player = VLCMediaPlayer()
    private var entry: PlayEntry { entries[index] }

    private var zoom: ZoomMode = .fit
    private var aspect: String?                  // "16:9", "4:3"…
    private var pinchScale: CGFloat = 1
    private var panOffset: CGPoint = .zero
    private var mask: UIInterfaceOrientationMask = .landscape
    private var orientationDecided = false
    private var locked = false
    private var controlsShown = true
    private var scrubbing = false
    private var defaultsApplied = false
    private var startedReported = false
    private var finished = false
    private var closing = false
    private var addedSubs = Set<String>()
    private var keepAudio: String?               // language picked during this sitting
    private var keepSub: String?                 // language, or "off"
    private var lastTime: Int32 = -1
    private var stallTicks = 0
    private var lastSave = Date.distantPast
    private var lastVideoSize = CGSize.zero
    private var hideTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var shownPlaying: Bool?
    private var tickTimer: Timer?
    private var nextTimer: Timer?
    private var nextCount = 0
    private var panMode = PanMode.none
    private var panStartOffset = CGPoint.zero
    private var panBase: Float = 0
    private var seekBase: Int32 = 0
    private var seekTarget: Int32 = 0
    private enum PanMode { case none, seek, brightness, volume, move }

    // MARK: views
    private let videoHost = UIView()
    private let videoView = UIView()
    private let controls = UIView()
    private let topShade = GradientView(top: true)
    private let bottomShade = GradientView(top: false)
    private let closeBtn = makeIcon("chevron.down")
    private let titleLabel = UILabel()
    private let subLabel = UILabel()
    private let lockBtn = makeIcon("lock.open")
    private let rotateBtn = makeIcon("rotate.right")
    private let zoomBtn = makeIcon("arrow.up.left.and.arrow.down.right")
    private let playBtn = makeIcon("play.fill", size: 40)
    private let rwBtn = makeIcon("gobackward.10", size: 30)
    private let ffBtn = makeIcon("goforward.10", size: 30)
    private let slider = UISlider()
    private let timeLabel = UILabel()
    private let remainLabel = UILabel()
    private let speedBtn = makeTextButton("speedometer", "Speed (1x)")
    private let tracksBtn = makeTextButton("captions.bubble", "Audio & Subtitles")
    private let episodesBtn = makeTextButton("rectangle.stack", "Episodes")
    private let nextBtn = makeTextButton("forward.end.fill", "Next Episode")
    private let spinner = UIActivityIndicatorView(style: .large)
    private let toast = PaddedLabel()
    private let unlockBtn = makeIcon("lock.fill", size: 22)
    private let errorBox = UIStackView()
    private let errorLabel = UILabel()
    private let nextBox = UIStackView()
    private let nextLabel = UILabel()
    private let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))

    init(item: Item, entries: [PlayEntry], index: Int, start: Double) {
        self.item = item
        self.entries = entries
        self.index = index
        self.startAt = start
        super.init(nibName: nil, bundle: nil)
        let prefs = UserStore.shared.data
        keepAudio = prefs.keepAudio
        keepSub = prefs.keepSub
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: orientation
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { mask }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { mask.contains(.landscapeRight) ? .landscapeRight : .portrait }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    private func setOrientation(_ m: UIInterfaceOrientationMask) {
        mask = m
        AppDelegate.orientationLock = m
        setNeedsUpdateOfSupportedInterfaceOrientations()
        view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: m)) { _ in }
    }

    /// Wide (movie-shaped) videos play in landscape full screen; portrait videos stay upright.
    private func autoOrient() {
        let s = player.videoSize
        guard s.width > 0, s.height > 0 else { return }
        orientationDecided = true
        let wide = s.width / s.height >= 1.15
        if wide != (mask == .landscape) { setOrientation(wide ? .landscape : .portrait) }
    }

    // MARK: lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        videoHost.frame = view.bounds
        videoHost.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoHost.clipsToBounds = true
        videoHost.backgroundColor = .black
        view.addSubview(videoHost)
        videoView.backgroundColor = .black
        videoHost.addSubview(videoView)
        player.drawable = videoView
        view.addSubview(volumeView)

        buildControls()
        buildGestures()
        NotificationCenter.default.addObserver(self, selector: #selector(appInactive), name: UIApplication.willResignActiveNotification, object: nil)

        load(index, at: startAt)
        tickTimer = Timer.scheduledTimer(timeInterval: 0.25, target: self, selector: #selector(tickObjc), userInfo: nil, repeats: true)
        UIApplication.shared.isIdleTimerDisabled = true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !orientationDecided { setOrientation(.landscape) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutVideo()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { _ in self.layoutVideo() }, completion: { _ in self.applyAspect(); self.layoutVideo() })
    }

    @objc private func appInactive() {
        if player.isPlaying { player.pause() }
        saveProgress()
        UserStore.shared.flush()
    }

    // MARK: loading
    private func load(_ i: Int, at start: Double) {
        index = i
        finished = false
        defaultsApplied = false
        startedReported = false
        addedSubs.removeAll()
        lastTime = -1
        lastVideoSize = .zero
        errorBox.isHidden = true
        nextBox.isHidden = true
        nextTimer?.invalidate()
        guard let url = URL(string: entry.u) else { showError("This file's link is not valid."); return }
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=2500")
        media.addOption(":http-reconnect")
        if start > 1 { media.addOption(":start-time=\(Int(start))") }
        player.media = media
        player.play()
        titleLabel.text = item.n
        subLabel.text = entry.code.isEmpty ? entry.label : entry.label
        subLabel.isHidden = entry.label.isEmpty
        episodesBtn.isHidden = entries.count < 2
        nextBtn.isHidden = index + 1 >= entries.count
        setTitle(speedBtn, "Speed (\(rateText(player.rate)))")
        spinner.startAnimating()
        showControls()
    }

    private func durationMs() -> Int32 {
        let l = ms(player.media?.length)
        if l > 0 { return l }
        let rem = ms(player.remainingTime)
        let t = ms(player.time)
        return rem < 0 ? t - rem : 0
    }

    private func ms(_ t: VLCTime?) -> Int32 { t?.intValue ?? 0 }

    // MARK: the clock (0.25 s)
    @objc private func tickObjc() { tick() }

    private func tick() {
        guard !closing else { return }
        let st = player.state
        let t = ms(player.time)
        let len = durationMs()
        if st == .error { showError("The file could not be opened. Check that you are on the DhakaFlix network."); return }
        if st == .ended || (st == .stopped && startedReported && len > 0 && Double(t) > Double(len) * 0.97) { ended(); return }

        if player.isPlaying && t != lastTime {
            stallTicks = 0
            if spinner.isAnimating { spinner.stopAnimating() }
        } else if player.isPlaying || st == .opening || st == .buffering {
            stallTicks += 1
            if stallTicks > 3 && !spinner.isAnimating { spinner.startAnimating() }
        }
        lastTime = t
        if t > 0 && !startedReported { startedReported = true; saveProgress(started: true) }
        if !defaultsApplied { applyDefaults() }
        let vs = player.videoSize
        if vs != lastVideoSize && vs.width > 0 {
            lastVideoSize = vs
            if !orientationDecided { autoOrient() }
            layoutVideo()
        }
        if !scrubbing { updateTime(t, len) }
        updatePlayIcon()
        if player.isPlaying && Date().timeIntervalSince(lastSave) > 10 { saveProgress() }
    }

    private func updateTime(_ t: Int32, _ len: Int32) {
        timeLabel.text = timeText(Double(t) / 1000)
        remainLabel.text = len > 0 ? "-" + timeText(Double(len - t) / 1000) : "--:--"
        slider.value = len > 0 ? Float(t) / Float(len) : 0
    }

    private func updatePlayIcon() {
        let playing = player.isPlaying
        if shownPlaying != playing {
            shownPlaying = playing
            setIcon(playBtn, playing ? "pause.fill" : "play.fill", size: 40)
        }
    }

    // MARK: progress
    private func saveProgress(started: Bool = false, final: Bool = false) {
        let len = Double(durationMs()) / 1000
        var pos = Double(ms(player.time)) / 1000
        if final { pos = max(len, pos) }
        guard pos > 0 || final else { return }
        lastSave = Date()
        let next = index + 1 < entries.count ? entries[index + 1] : nil
        UserStore.shared.progress(file: entry.u, title: item.u, pos: pos, dur: len, code: entry.code, label: entry.label,
                                  next: next.map { NextRef(u: $0.u, code: $0.code, label: $0.label) }, started: started, epCount: entry.epCount)
    }

    // MARK: English audio + subtitles by default
    private static let rxEnglish = try! NSRegularExpression(pattern: #"\beng(lish)?\b|\[en\]"#, options: .caseInsensitive)

    private func isLang(_ name: String, _ want: String) -> Bool {
        if want.lowercased() == "english" {
            return PlayerViewController.rxEnglish.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
        return name.lowercased().contains(want.lowercased())
    }

    /// "Track 2 - [English]" -> "English"
    private func langOf(_ name: String) -> String {
        if let r = name.range(of: #"\[([^\]]+)\]\s*$"#, options: .regularExpression) {
            return name[r].trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        }
        return name
    }

    private func tracks(_ names: [Any]?, _ idx: [Any]?) -> [(i: Int32, name: String)] {
        let n = (names as? [String]) ?? []
        let i = ((idx as? [NSNumber]) ?? []).map(\.int32Value)
        return zip(i, n).filter { $0.0 >= 0 }.map { (i: $0.0, name: $0.1) }
    }

    private func subRank(_ n: String) -> Int {
        (n.range(of: "forced|sign|song", options: [.regularExpression, .caseInsensitive]) != nil ? 2 : 0)
            + (n.range(of: #"sdh|\bcc\b|hearing"#, options: [.regularExpression, .caseInsensitive]) != nil ? 1 : 0)
    }

    private func applyDefaults() {
        guard player.isPlaying else { return }
        let audio = tracks(player.audioTrackNames, player.audioTrackIndexes)
        let t = ms(player.time)
        if audio.isEmpty && t < 2500 { return } // tracks not known yet
        defaultsApplied = true
        if audio.count > 1 {
            let want = keepAudio ?? "English"
            let pick = audio.first { isLang($0.name, want) } ?? audio.first { isLang($0.name, "English") }
            if let pick, pick.i != player.currentAudioTrackIndex { player.currentAudioTrackIndex = pick.i }
        }
        applySubtitleDefault()
    }

    private func applySubtitleDefault() {
        let want = keepSub ?? "English"
        if want == "off" { player.currentVideoSubTitleIndex = -1; return }
        let subs = tracks(player.videoSubTitlesNames, player.videoSubTitlesIndexes)
        let cands = subs.filter { isLang($0.name, want) }.sorted { subRank($0.name) < subRank($1.name) }
        // full dialogue first, then SDH; signs/forced-only tracks last
        if let b = cands.first, subRank(b.name) < 2 { player.currentVideoSubTitleIndex = b.i; return }
        let ext = entry.subs
        if let x = ext.first(where: { $0.label.lowercased().hasPrefix(want.lowercased()) }) ?? (want == "English" ? ext.first(where: { $0.label.hasPrefix("Subtitle") }) : nil) {
            addSub(x, select: true)
            return
        }
        if let b = cands.first { player.currentVideoSubTitleIndex = b.i; return }
        player.currentVideoSubTitleIndex = -1
    }

    private func addSub(_ s: SubFile, select: Bool) {
        guard let url = URL(string: s.u) else { return }
        if !addedSubs.contains(s.u) {
            addedSubs.insert(s.u)
            _ = player.addPlaybackSlave(url, type: .subtitle, enforce: select)
        }
    }

    private func rememberTracks() {
        UserStore.shared.setTrackPrefs(audio: keepAudio, sub: keepSub)
    }

    // MARK: zoom
    private func parseAR(_ s: String) -> CGFloat? {
        let p = s.split(separator: ":").compactMap { Double($0) }
        return p.count == 2 && p[1] > 0 ? CGFloat(p[0] / p[1]) : nil
    }

    private func videoAR() -> CGFloat? {
        if let a = aspect, let r = parseAR(a) { return r }
        let vs = player.videoSize
        return vs.width > 0 && vs.height > 0 ? vs.width / vs.height : nil
    }

    private func layoutVideo() {
        let b = videoHost.bounds
        guard b.width > 0, b.height > 0 else { return }
        var size = b.size
        switch zoom {
        case .fit, .stretch:
            size = b.size
        case .fill:
            if let ar = videoAR() {
                let br = b.width / b.height
                size = ar > br ? CGSize(width: b.height * ar, height: b.height) : CGSize(width: b.width, height: b.width / ar)
            }
        case .original:
            let vs = player.videoSize
            if vs.width > 0 {
                let sc = view.window?.screen.scale ?? 3
                size = CGSize(width: vs.width / sc, height: vs.height / sc)
            }
        case .zoom(let k):
            size = CGSize(width: b.width * k, height: b.height * k)
        }
        videoView.transform = .identity
        videoView.bounds = CGRect(origin: .zero, size: size)
        videoView.center = CGPoint(x: b.midX + panOffset.x, y: b.midY + panOffset.y)
        videoView.transform = CGAffineTransform(scaleX: pinchScale, y: pinchScale)
    }

    private func applyAspect() {
        if zoom == .stretch {
            let b = videoHost.bounds
            player.videoAspectRatio = strdup("\(Int(b.width)):\(Int(b.height))")
        } else if let a = aspect {
            player.videoAspectRatio = strdup(a)
        } else {
            player.videoAspectRatio = nil
        }
    }

    private func setZoom(_ z: ZoomMode) {
        zoom = z
        pinchScale = 1
        panOffset = .zero
        applyAspect()
        UIView.animate(withDuration: 0.25) { self.layoutVideo() }
        showToast(z.title)
        setIcon(zoomBtn, z == .fit ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
    }

    private func zoomMenu() -> [UIMenuElement] {
        let modes = ZoomMode.all.map { z in
            UIAction(title: z.title, state: z == zoom ? .on : .off) { [weak self] _ in self?.setZoom(z) }
        }
        let ratios: [(String, String?)] = [("Video default", nil), ("16:9", "16:9"), ("4:3", "4:3"), ("21:9", "21:9"), ("2.35:1", "235:100"), ("1.85:1", "185:100"), ("1:1", "1:1")]
        let ar = UIMenu(title: "Aspect Ratio", image: UIImage(systemName: "aspectratio"), children: ratios.map { r in
            UIAction(title: r.0, state: aspect == r.1 ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.aspect = r.1
                if self.zoom == .stretch { self.zoom = .fit }
                self.applyAspect()
                self.layoutVideo()
                self.showToast("Aspect " + r.0)
            }
        })
        return [UIMenu(title: "Zoom", options: .displayInline, children: modes), ar]
    }

    // MARK: menus
    private func tracksMenu() -> [UIMenuElement] {
        let audio = tracks(player.audioTrackNames, player.audioTrackIndexes)
        let ca = player.currentAudioTrackIndex
        let audioActions: [UIMenuElement] = audio.isEmpty ? [UIAction(title: "No audio tracks yet", attributes: .disabled) { _ in }] : audio.map { t in
            UIAction(title: t.name, state: t.i == ca ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.player.currentAudioTrackIndex = t.i
                self.keepAudio = self.langOf(t.name)
                self.rememberTracks()
            }
        }
        let subs = tracks(player.videoSubTitlesNames, player.videoSubTitlesIndexes)
        let cs = player.currentVideoSubTitleIndex
        var subActions: [UIMenuElement] = [UIAction(title: "Off", state: cs < 0 ? .on : .off) { [weak self] _ in
            self?.player.currentVideoSubTitleIndex = -1
            self?.keepSub = "off"
            self?.rememberTracks()
        }]
        subActions += subs.map { t in
            UIAction(title: t.name, state: t.i == cs ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.player.currentVideoSubTitleIndex = t.i
                self.keepSub = self.langOf(t.name)
                self.rememberTracks()
            }
        }
        subActions += entry.subs.filter { !addedSubs.contains($0.u) }.map { s in
            UIAction(title: s.label + " (subtitle file)", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                self?.addSub(s, select: true)
                let lang = s.label.components(separatedBy: " (").first ?? s.label
                self?.keepSub = lang == "Subtitle" ? "English" : lang
                self?.rememberTracks()
            }
        }
        let delay = Double(player.currentVideoSubTitleDelay) / 1_000_000
        let timing = UIMenu(title: String(format: "Subtitle Timing (%+.1fs)", delay), image: UIImage(systemName: "timer"), children:
            [(-1.0, "-1s (show earlier)"), (-0.25, "-0.25s"), (0.25, "+0.25s"), (1.0, "+1s (show later)")].map { d in
                UIAction(title: d.1) { [weak self] _ in
                    guard let self else { return }
                    self.player.currentVideoSubTitleDelay += Int(d.0 * 1_000_000)
                    self.showToast(String(format: "Subtitles %+.2fs", Double(self.player.currentVideoSubTitleDelay) / 1_000_000))
                }
            } + [UIAction(title: "Reset") { [weak self] _ in self?.player.currentVideoSubTitleDelay = 0; self?.showToast("Subtitle timing reset") }])
        return [UIMenu(title: "Audio", options: .displayInline, children: audioActions),
                UIMenu(title: "Subtitles", options: .displayInline, children: subActions),
                timing]
    }

    private func rateText(_ r: Float) -> String { r == Float(Int(r)) ? "\(Int(r))x" : String(format: "%gx", r) }

    private func speedMenu() -> [UIMenuElement] {
        [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2].map { (r: Float) in
            UIAction(title: rateText(r), state: abs(player.rate - r) < 0.01 ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.player.rate = r
                self.setTitle(self.speedBtn, "Speed (\(self.rateText(r)))")
                self.showToast("Speed \(self.rateText(r))")
            }
        }
    }

    // MARK: actions
    @objc private func togglePlay() {
        if player.isPlaying { player.pause(); saveProgress() } else { player.play() }
        bumpHide()
    }

    @objc private func back10() { seek(by: -10) }
    @objc private func fwd10() { seek(by: 10) }

    private func seek(by s: Int32) {
        if s < 0 { player.jumpBackward(-s) } else { player.jumpForward(s) }
        showToast(s < 0 ? "−\(-s)s" : "+\(s)s")
        bumpHide()
    }

    @objc private func lockTap() {
        locked = true
        hideControls()
        showUnlock()
        showToast("Screen locked")
    }

    @objc private func unlockTap() {
        locked = false
        unlockBtn.isHidden = true
        showControls()
    }

    private func showUnlock() {
        unlockBtn.isHidden = false
        unlockBtn.alpha = 1
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self, self.locked else { return }
            UIView.animate(withDuration: 0.3) { self.unlockBtn.alpha = 0 }
        }
    }

    @objc private func rotateTap() {
        orientationDecided = true
        setOrientation(mask == .landscape ? .portrait : .landscape)
        bumpHide()
    }

    @objc private func showEpisodes() {
        let list = EpisodesController(entries: entries, current: index) { [weak self] i in
            guard let self else { return }
            self.saveProgress()
            let p = UserStore.shared.data.prog[self.entries[i].u]
            self.load(i, at: p.map { $0.done ? 0 : max(0, $0.pos - 3) } ?? 0)
        }
        let nav = OrientedNav(rootViewController: list)
        nav.mask = mask
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController { sheet.detents = [.medium(), .large()] }
        present(nav, animated: true)
    }

    @objc private func playNext() {
        guard index + 1 < entries.count else { return }
        if !finished { saveProgress() }
        load(index + 1, at: 0)
    }

    @objc private func close() {
        guard !closing else { return }
        closing = true
        saveProgress()
        tickTimer?.invalidate()
        nextTimer?.invalidate()
        hideTask?.cancel()
        toastTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        player.stop()
        UIApplication.shared.isIdleTimerDisabled = false
        UserStore.shared.flush()
        let presenter = presentingViewController
        dismiss(animated: true) {
            AppDelegate.orientationLock = .portrait
            presenter?.setNeedsUpdateOfSupportedInterfaceOrientations()
            presenter?.view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
        }
    }

    private func ended() {
        guard !finished else { return }
        finished = true
        saveProgress(final: true)
        guard index + 1 < entries.count else { close(); return }
        // next episode in 5 seconds
        nextCount = 5
        nextLabel.text = "Next: \(entries[index + 1].code)  in \(nextCount)s"
        nextBox.isHidden = false
        showControls()
        nextTimer?.invalidate()
        nextTimer = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(nextTick), userInfo: nil, repeats: true)
    }

    @objc private func nextTick() {
        nextCount -= 1
        guard index + 1 < entries.count else { nextTimer?.invalidate(); return }
        nextLabel.text = "Next: \(entries[index + 1].code)  in \(nextCount)s"
        if nextCount <= 0 { nextTimer?.invalidate(); playNext() }
    }

    @objc private func cancelNext() {
        nextTimer?.invalidate()
        nextBox.isHidden = true
    }

    private func showError(_ msg: String) {
        guard errorBox.isHidden else { return }
        errorLabel.text = msg
        errorBox.isHidden = false
        spinner.stopAnimating()
        showControls()
    }

    @objc private func retry() {
        let pos = Double(ms(player.time)) / 1000
        player.stop()
        load(index, at: pos)
    }

    // MARK: scrubbing
    @objc private func scrubStart() { scrubbing = true; hideTask?.cancel() }

    @objc private func scrubMove() {
        let len = durationMs()
        let t = Int32(Float(len) * slider.value)
        timeLabel.text = timeText(Double(t) / 1000)
        remainLabel.text = "-" + timeText(Double(len - t) / 1000)
    }

    @objc private func scrubEnd() {
        player.position = slider.value
        scrubbing = false
        lastTime = -1
        bumpHide()
    }

    // MARK: controls visibility
    private func showControls() {
        controlsShown = true
        controls.isUserInteractionEnabled = true
        UIView.animate(withDuration: 0.2) { self.controls.alpha = 1 }
        bumpHide()
    }

    private func hideControls() {
        controlsShown = false
        controls.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.25) { self.controls.alpha = 0 }
    }

    private func bumpHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self, self.player.isPlaying, !self.scrubbing, self.errorBox.isHidden, self.nextBox.isHidden else { return }
            self.hideControls()
        }
    }

    private func showToast(_ text: String) {
        toast.text = text
        toast.alpha = 1
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self else { return }
            UIView.animate(withDuration: 0.3) { self.toast.alpha = 0 }
        }
    }

    // MARK: gestures
    private func buildGestures() {
        let double = UITapGestureRecognizer(target: self, action: #selector(onDoubleTap(_:)))
        double.numberOfTapsRequired = 2
        double.delegate = self
        let single = UITapGestureRecognizer(target: self, action: #selector(onTap))
        single.require(toFail: double)
        single.delegate = self
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch(_:)))
        pinch.delegate = self
        let pan = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        [double, single, pinch, pan].forEach { view.addGestureRecognizer($0) }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var v = touch.view
        while let x = v, x !== view {
            if x is UIControl || x === errorBox || x === nextBox { return false }
            v = x.superview
        }
        return true
    }

    @objc private func onTap() {
        if locked { showUnlock(); return }
        controlsShown ? hideControls() : showControls()
    }

    @objc private func onDoubleTap(_ g: UITapGestureRecognizer) {
        if locked { return }
        let x = g.location(in: view).x / view.bounds.width
        if x < 0.35 { seek(by: -10) }
        else if x > 0.65 { seek(by: 10) }
        else { setZoom(zoom == .fit ? .fill : .fit) }
    }

    @objc private func onPinch(_ g: UIPinchGestureRecognizer) {
        if locked { return }
        switch g.state {
        case .changed:
            pinchScale = max(0.5, min(pinchScale * g.scale, 5))
            g.scale = 1
            layoutVideo()
            showToast(String(format: "%.0f%%", pinchScale * 100))
        case .ended, .cancelled:
            if abs(pinchScale - 1) < 0.04 {
                pinchScale = 1
                panOffset = .zero
                UIView.animate(withDuration: 0.2) { self.layoutVideo() }
            }
        default: break
        }
    }

    private var volumeSlider: UISlider? { volumeView.subviews.first { $0 is UISlider } as? UISlider }

    @objc private func onPan(_ g: UIPanGestureRecognizer) {
        if locked { return }
        let tr = g.translation(in: view)
        switch g.state {
        case .began:
            let v = g.velocity(in: view)
            let p = g.location(in: view)
            let zoomed: Bool
            if case .zoom = zoom { zoomed = true } else { zoomed = pinchScale > 1.01 }
            if zoomed {
                panMode = .move
                panStartOffset = panOffset
            } else if abs(v.x) > abs(v.y) {
                panMode = .seek
                seekBase = ms(player.time)
                seekTarget = seekBase
            } else if p.x < view.bounds.midX {
                panMode = .brightness
                panBase = Float(view.window?.screen.brightness ?? 0.5)
            } else {
                panMode = .volume
                panBase = AVAudioSession.sharedInstance().outputVolume
            }
        case .changed:
            switch panMode {
            case .move:
                panOffset = CGPoint(x: panStartOffset.x + tr.x, y: panStartOffset.y + tr.y)
                layoutVideo()
            case .seek:
                let len = durationMs()
                let delta = Int32(tr.x / max(view.bounds.width, 1) * 180_000) // a full swipe = 3 minutes
                seekTarget = max(0, len > 0 ? min(len - 1000, seekBase + delta) : seekBase + delta)
                let d = (seekTarget - seekBase) / 1000
                showToast(timeText(Double(seekTarget) / 1000) + "   " + (d >= 0 ? "+\(d)s" : "−\(-d)s"))
            case .brightness:
                let b = max(0, min(1, panBase - Float(tr.y / (view.bounds.height * 0.7))))
                view.window?.screen.brightness = CGFloat(b)
                showToast("Brightness \(Int(b * 100))%")
            case .volume:
                let v = max(0, min(1, panBase - Float(tr.y / (view.bounds.height * 0.7))))
                volumeSlider?.value = v
                showToast("Volume \(Int(v * 100))%")
            case .none:
                break
            }
        case .ended, .cancelled:
            if panMode == .seek && seekTarget != seekBase {
                player.time = VLCTime(int: seekTarget)
                lastTime = -1
            }
            panMode = .none
        default:
            break
        }
    }

    // MARK: building the controls
    private func buildControls() {
        controls.frame = view.bounds
        controls.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(controls)
        let g = view.safeAreaLayoutGuide

        for v in [topShade, bottomShade] {
            v.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(v)
        }

        titleLabel.font = Theme.ui(16, .semibold)
        titleLabel.textColor = .white
        subLabel.font = Theme.ui(12)
        subLabel.textColor = UIColor(white: 1, alpha: 0.7)
        let titles = UIStackView(arrangedSubviews: [titleLabel, subLabel])
        titles.axis = .vertical
        titles.spacing = 0
        titles.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let top = UIStackView(arrangedSubviews: [closeBtn, titles, lockBtn, rotateBtn, zoomBtn])
        top.spacing = 6
        top.alignment = .center

        let center = UIStackView(arrangedSubviews: [rwBtn, playBtn, ffBtn])
        center.spacing = 48
        center.alignment = .center

        for l in [timeLabel, remainLabel] {
            l.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            l.textColor = .white
            l.text = "0:00"
            l.setContentHuggingPriority(.required, for: .horizontal)
            l.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        slider.minimumTrackTintColor = Theme.uiRed
        slider.maximumTrackTintColor = UIColor(white: 1, alpha: 0.3)
        slider.setThumbImage(dot(14), for: .normal)
        slider.setThumbImage(dot(20), for: .highlighted)
        let scrub = UIStackView(arrangedSubviews: [timeLabel, slider, remainLabel])
        scrub.spacing = 10
        scrub.alignment = .center
        let buttons = UIStackView(arrangedSubviews: [speedBtn, tracksBtn, episodesBtn, nextBtn])
        buttons.spacing = 4
        buttons.distribution = .equalSpacing
        let bottom = UIStackView(arrangedSubviews: [scrub, buttons])
        bottom.axis = .vertical
        bottom.spacing = 6

        nextLabel.font = Theme.ui(14, .semibold)
        nextLabel.textColor = .white
        let playNow = makeTextButton("play.fill", "Play Now")
        playNow.configuration?.background.backgroundColor = .white
        playNow.configuration?.baseForegroundColor = .black
        playNow.configuration?.background.cornerRadius = 6
        let cancel = makeTextButton("xmark", "Cancel")
        playNow.addTarget(self, action: #selector(playNext), for: .touchUpInside)
        cancel.addTarget(self, action: #selector(cancelNext), for: .touchUpInside)
        [nextLabel, playNow, cancel].forEach { nextBox.addArrangedSubview($0) }
        nextBox.spacing = 12
        nextBox.alignment = .center
        nextBox.isHidden = true

        errorLabel.font = Theme.ui(14, .medium)
        errorLabel.textColor = .white
        errorLabel.numberOfLines = 0
        errorLabel.textAlignment = .center
        let retryBtn = makeTextButton("arrow.clockwise", "Try Again")
        retryBtn.addTarget(self, action: #selector(retry), for: .touchUpInside)
        let backBtn = makeTextButton("chevron.left", "Back")
        backBtn.addTarget(self, action: #selector(close), for: .touchUpInside)
        let errButtons = UIStackView(arrangedSubviews: [retryBtn, backBtn])
        errButtons.spacing = 20
        let errTitle = UILabel()
        errTitle.text = "Can't play this file"
        errTitle.font = Theme.ui(18, .bold)
        errTitle.textColor = .white
        [errTitle, errorLabel, errButtons].forEach { errorBox.addArrangedSubview($0) }
        errorBox.axis = .vertical
        errorBox.alignment = .center
        errorBox.spacing = 10
        errorBox.isHidden = true

        spinner.color = .white
        spinner.hidesWhenStopped = true
        toast.font = Theme.ui(14, .semibold)
        toast.textColor = .white
        toast.backgroundColor = UIColor(white: 0, alpha: 0.6)
        toast.layer.cornerRadius = 8
        toast.clipsToBounds = true
        toast.alpha = 0
        unlockBtn.isHidden = true
        unlockBtn.configuration?.background.backgroundColor = UIColor(white: 0, alpha: 0.5)
        unlockBtn.configuration?.background.cornerRadius = 22

        for v in [top, center, bottom, nextBox] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(v)
        }
        for v in [spinner, toast, unlockBtn, errorBox] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }

        NSLayoutConstraint.activate([
            topShade.topAnchor.constraint(equalTo: controls.topAnchor),
            topShade.leadingAnchor.constraint(equalTo: controls.leadingAnchor),
            topShade.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
            topShade.heightAnchor.constraint(equalToConstant: 130),
            bottomShade.bottomAnchor.constraint(equalTo: controls.bottomAnchor),
            bottomShade.leadingAnchor.constraint(equalTo: controls.leadingAnchor),
            bottomShade.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
            bottomShade.heightAnchor.constraint(equalToConstant: 170),

            top.topAnchor.constraint(equalTo: g.topAnchor, constant: 6),
            top.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 6),
            top.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -6),

            center.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            center.centerYAnchor.constraint(equalTo: view.centerYAnchor),

            bottom.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 14),
            bottom.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -14),
            bottom.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -4),

            nextBox.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            nextBox.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -14),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.topAnchor.constraint(equalTo: g.topAnchor, constant: 64),
            unlockBtn.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            unlockBtn.topAnchor.constraint(equalTo: g.topAnchor, constant: 12),
            errorBox.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorBox.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorBox.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.8),
        ])

        closeBtn.addTarget(self, action: #selector(close), for: .touchUpInside)
        playBtn.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        rwBtn.addTarget(self, action: #selector(back10), for: .touchUpInside)
        ffBtn.addTarget(self, action: #selector(fwd10), for: .touchUpInside)
        lockBtn.addTarget(self, action: #selector(lockTap), for: .touchUpInside)
        unlockBtn.addTarget(self, action: #selector(unlockTap), for: .touchUpInside)
        rotateBtn.addTarget(self, action: #selector(rotateTap), for: .touchUpInside)
        episodesBtn.addTarget(self, action: #selector(showEpisodes), for: .touchUpInside)
        nextBtn.addTarget(self, action: #selector(playNext), for: .touchUpInside)
        slider.addTarget(self, action: #selector(scrubStart), for: .touchDown)
        slider.addTarget(self, action: #selector(scrubMove), for: .valueChanged)
        slider.addTarget(self, action: #selector(scrubEnd), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        for (b, make) in [(tracksBtn, { [weak self] in self?.tracksMenu() ?? [] }),
                          (speedBtn, { [weak self] in self?.speedMenu() ?? [] }),
                          (zoomBtn, { [weak self] in self?.zoomMenu() ?? [] })] as [(UIButton, () -> [UIMenuElement])] {
            b.showsMenuAsPrimaryAction = true
            b.menu = UIMenu(children: [UIDeferredMenuElement.uncached { done in done(make()) }])
            b.addAction(UIAction { [weak self] _ in self?.bumpHide() }, for: .menuActionTriggered)
        }
    }

    private func dot(_ d: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: d, height: d)).image { ctx in
            Theme.uiRed.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: d, height: d))
        }
    }

    private func setTitle(_ b: UIButton, _ t: String) {
        var a = AttributedString(t)
        a.font = Theme.ui(12, .medium)
        b.configuration?.attributedTitle = a
    }
}

// MARK: - helpers

private func makeIcon(_ name: String, size: CGFloat = 20) -> UIButton {
    var c = UIButton.Configuration.plain()
    c.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
    c.baseForegroundColor = .white
    c.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
    return UIButton(configuration: c)
}

private func makeTextButton(_ icon: String, _ title: String) -> UIButton {
    var c = UIButton.Configuration.plain()
    c.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
    c.imagePadding = 5
    c.baseForegroundColor = .white
    var t = AttributedString(title)
    t.font = Theme.ui(12, .medium)
    c.attributedTitle = t
    c.titleLineBreakMode = .byTruncatingTail
    c.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
    return UIButton(configuration: c)
}

private func setIcon(_ b: UIButton, _ name: String, size: CGFloat = 20) {
    b.configuration?.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
}

final class GradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    init(top: Bool) {
        super.init(frame: .zero)
        let g = layer as! CAGradientLayer
        g.colors = [UIColor(white: 0, alpha: 0.75).cgColor, UIColor.clear.cgColor]
        if !top {
            g.startPoint = CGPoint(x: 0.5, y: 1)
            g.endPoint = CGPoint(x: 0.5, y: 0)
        }
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

final class PaddedLabel: UILabel {
    var insets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }
    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + insets.left + insets.right, height: s.height + insets.top + insets.bottom)
    }
}

/// Keeps the player's orientation while a sheet is open.
final class OrientedNav: UINavigationController {
    var mask: UIInterfaceOrientationMask = .landscape
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { mask }
}

final class EpisodesController: UITableViewController {
    private let entries: [PlayEntry]
    private let current: Int
    private let onPick: (Int) -> Void

    init(entries: [PlayEntry], current: Int, onPick: @escaping (Int) -> Void) {
        self.entries = entries
        self.current = current
        self.onPick = onPick
        super.init(style: .insetGrouped)
        title = "Episodes"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if current < entries.count { tableView.scrollToRow(at: IndexPath(row: current, section: 0), at: .middle, animated: false) }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let c = tableView.dequeueReusableCell(withIdentifier: "ep") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "ep")
        let e = entries[indexPath.row]
        var cfg = c.defaultContentConfiguration()
        cfg.text = e.label
        cfg.textProperties.font = Theme.ui(14, indexPath.row == current ? .semibold : .regular)
        cfg.secondaryText = e.code
        cfg.secondaryTextProperties.color = .secondaryLabel
        if let p = UserStore.shared.data.prog[e.u], p.dur > 0 {
            cfg.secondaryText = e.code + (p.done ? " · watched" : " · \(timeText(p.pos)) watched")
        }
        c.contentConfiguration = cfg
        c.accessoryType = indexPath.row == current ? .checkmark : .none
        c.tintColor = Theme.uiRed
        return c
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let i = indexPath.row
        dismiss(animated: true) { self.onPick(i) }
    }
}
