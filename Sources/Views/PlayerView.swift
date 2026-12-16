import SwiftUI
import AVKit
import AVFoundation
import MediaPlayer
import Photos

// MARK: - 播放器：HLS m3u8 走 AVURLAsset；无播放地址时不建播放器，只显示未拿到状态。
//
// 注意：
// - 播放地址只用数据层解析出的 streamURL，不编假地址、不隐藏未拿到状态。
// - 全屏要横屏：工程里需勾选横屏方向（Landscape Left / Right），否则转不过去。
// - 画中画要生效：工程里需开 Background Modes -> Audio, AirPlay, and Picture in Picture。

struct PlayerView: View {
    var detail: VideoDetail
    var startPosition: Double = 0
    var autoplay: Bool = false
    var onRetry: (() -> Void)?

    @EnvironmentObject private var store: LibraryStore

    @State private var player: AVPlayer?
    @State private var layerHolder = PlayerLayerHolder()
    @State private var isPlaying = false
    @State private var didEnd = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var buffered: Double = 0
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var hudTask: Task<Void, Never>?
    @State private var hud: PlayerHUD?
    @State private var rate: Float = 1
    @State private var isFullscreen = false
    @State private var fillMode = false
    @State private var pipController: AVPictureInPictureController?
    @State private var pipDelegate = PiPDelegate()
    @State private var pipSupported = false
    @State private var isPipActive = false
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var lastSavedAt = Date.distantPast
    @State private var dragInProgress = false
    @State private var dragStartBrightness: CGFloat = 0
    @State private var dragStartVolume: Float = 0
    /// 卡顿缓冲中（播放器在等数据，不是用户暂停）
    @State private var isBuffering = false
    /// 当前 item 加载失败（地址失效 / 网络断了），显示重试而不是一直转圈
    @State private var playFailed = false
    /// 重建播放器时从这里续播（失败重试 / 切中字版都不断位置）
    @State private var resumePosition: Double?
    /// 等新 item readyToPlay 再 seek+play 的任务：换地址 / 建播放器时用，
    /// 避免同步 replace+seek+play 把播放器卡在黑屏 0:00。
    @State private var readyTask: Task<Void, Never>?
    /// 自动播放意图还没消费：详情页现在先渲染原版、中字版在后台回来再
    /// 换地址，换地址时原版 item 可能还没 ready、play() 还没跑过，
    /// switchStream 只看 isPlaying 会把自动播放丢了（画面停在 0:00 等
    /// 用户点播放）。这个标记只在第一次建播放器时按 autoplay 装填，
    /// 用户手动点播放/暂停、或任一 ready 任务跑完就清掉，重建不重装。
    @State private var autoplayPending = false
    @State private var autoplayArmed = false
    /// 当前 item 的加载错误（item.error），失败时显示给用户看，不只写“请重试”。
    @State private var playError: String?
    /// 卡死看门狗：rate>0 但 currentTime 不动多久了 / 上次看到的时间 / 是否已自动重建过一次
    @State private var stallSince: Date?
    @State private var stallLastTime: Double = -1
    @State private var stallRebuilt = false
    @AppStorage("missav.player.loop") private var loopPlay = false
    @AppStorage("missav.player.showStartup") private var showStartup = false
    @State private var controlsLocked = false
    @State private var setupDate: Date?
    @State private var startupSeconds: Double?
    @State private var horizontalSeekStart: Double?

    var hasStream: Bool {
        guard let url = detail.streamURL, !url.isEmpty else { return false }
        return true
    }

    var displayTime: Double { scrubbing ? scrubValue : currentTime }

    var bufferingText: String {
        if let log = player?.currentItem?.accessLog(),
           let event = log.events.last, event.observedBitrate > 0 {
            return "缓冲中… \(String(format: "%.1f", event.observedBitrate / 1_000_000)) Mbps"
        }
        return "缓冲中…"
    }

    var body: some View {
        ZStack {
            Color.black
            if hasStream {
                if let player {
                    PlayerLayerView(player: player, holder: layerHolder)
                    videoGestureArea
                    SubtitleOverlay(code: detail.code, currentTime: currentTime)
                    if showStartup, let startupSeconds, controlsVisible {
                        VStack {
                            HStack {
                                Spacer()
                                Text("起播 \(String(format: "%.1f", startupSeconds)) 秒")
                                    .font(.caption2)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.black.opacity(0.5))
                                    .clipShape(Capsule())
                            }
                            Spacer()
                        }
                        .padding(8)
                        .allowsHitTesting(false)
                    }
                    if controlsLocked {
                        VStack {
                            HStack {
                                Button {
                                    controlsLocked = false
                                    controlsVisible = true
                                    resetHideTimer()
                                } label: {
                                    Image(systemName: "lock.fill")
                                        .foregroundColor(.white)
                                        .padding(10)
                                        .glassCard(cornerRadius: 20)
                                }
                                Spacer()
                            }
                            Spacer()
                        }
                        .padding(8)
                    } else if controlsVisible {
                        topBar
                        bottomControls
                    }
                    if !isPlaying && !didEnd && !isBuffering && !playFailed {
                        centerPlayButton
                    }
                    if didEnd {
                        replayButton
                    }
                    if isBuffering && !didEnd && !playFailed {
                        VStack(spacing: 8) {
                            ProgressView()
                                .tint(.white)
                            Text(bufferingText)
                                .font(.caption)
                                .foregroundColor(.white)
                        }
                    }
                    if playFailed {
                        VStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.title2)
                                .foregroundColor(.white)
                            Text("播放失败，请重试")
                                .font(.subheadline)
                                .foregroundColor(.white)
                            if let playError {
                                Text(playError)
                                    .font(.caption)
                                    .foregroundColor(.white.opacity(0.7))
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 24)
                            }
                            Button("重试") { rebuildPlayer() }
                                .buttonStyle(.bordered)
                                .tint(.white)
                        }
                    }
                    if let hud {
                        PlayerHUDView(hud: hud)
                            .allowsHitTesting(false)
                    }
                } else {
                    ProgressView().tint(.white)
                }
            } else {
                streamMissingView
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onAppear {
            setupPlayerIfNeeded()
            Task {
                try? await Task.sleep(nanoseconds: 200_000_000)
                setupPiP()
            }
        }
        .onChange(of: detail.streamURL) { _, _ in
            if player == nil {
                setupPlayerIfNeeded()
            } else if let urlString = detail.streamURL, !urlString.isEmpty {
                switchStream(to: urlString)
            }
        }
        .onChange(of: fillMode) { _, fill in
            layerHolder.layer?.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        }
        .onChange(of: isPlaying) { _, playing in
            UIApplication.shared.isIdleTimerDisabled = playing
        }
        .task(id: player != nil) { await pollLoop() }
        .onDisappear { saveAndTeardown() }
        .fullScreenCover(isPresented: $isFullscreen) {
            if let player {
                FullscreenPlayerView(
                    player: player,
                    title: detail.title,
                    code: detail.code,
                    duration: $duration,
                    onClose: { isFullscreen = false },
                    // 全屏里点暂停也是用户手动接管：原版 item 还没 ready 时
                    // 后台中字版换地址不能再自己播起来（最初 1–2 秒的窄边）。
                    onUserPause: { autoplayPending = false }
                )
            }
        }
    }

    // MARK: - 手势区：轻点显隐、双击 ±10 秒、左右竖滑调亮度 / 音量

    private var videoGestureArea: some View {
        HStack(spacing: 0) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 1) { if !controlsLocked { toggleControls() } }
                .onTapGesture(count: 2) { if !controlsLocked { seek(by: -15) } }
                .onLongPressGesture(minimumDuration: 0.4, pressing: { pressing in
                    if !controlsLocked { longPressSpeed(pressing) }
                }) {}
                .gesture(verticalDragGesture(isLeft: true))
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 1) { if !controlsLocked { toggleControls() } }
                .onTapGesture(count: 2) { if !controlsLocked { seek(by: 15) } }
                .onLongPressGesture(minimumDuration: 0.4, pressing: { pressing in
                    if !controlsLocked { longPressSpeed(pressing) }
                }) {}
                .gesture(verticalDragGesture(isLeft: false))
        }
        .simultaneousGesture(
            MagnificationGesture()
                .onEnded { scale in
                    if scale > 1.2 { fillMode = true }
                    if scale < 0.8 { fillMode = false }
                }
        )
    }

    /// 长按临时 2 倍速，松手恢复原倍速
    private func longPressSpeed(_ pressing: Bool) {
        guard let player, isPlaying else { return }
        if pressing {
            player.rate = 2
            hud = PlayerHUD(icon: "forward.fill", text: "2 倍速")
            showHUDTemporarily()
        } else {
            player.rate = rate
        }
    }

    private func verticalDragGesture(isLeft: Bool) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard !controlsLocked else { return }
                // 横滑调进度：预览目标时间，松手才跳
                if abs(value.translation.width) > abs(value.translation.height) {
                    if horizontalSeekStart == nil { horizontalSeekStart = currentTime }
                    let target = min(max((horizontalSeekStart ?? currentTime) + value.translation.width / 5, 0),
                                     duration > 0 ? duration : .infinity)
                    hud = PlayerHUD(
                        icon: value.translation.width >= 0 ? "goforward" : "gobackward",
                        text: "\(formatClockTime(target)) / \(formatClockTime(duration))"
                    )
                    showHUDTemporarily()
                    return
                }
                if !dragInProgress {
                    dragInProgress = true
                    dragStartBrightness = UIScreen.main.brightness
                    dragStartVolume = AVAudioSession.sharedInstance().outputVolume
                }
                let delta = -value.translation.height / 200
                if isLeft {
                    let newValue = min(max(dragStartBrightness + delta, 0), 1)
                    UIScreen.main.brightness = newValue
                    hud = PlayerHUD(icon: "sun.max.fill", text: "亮度 \(Int(newValue * 100))%")
                } else {
                    let newValue = min(max(dragStartVolume + Float(delta), 0), 1)
                    setSystemVolume(newValue)
                    hud = PlayerHUD(icon: "speaker.wave.3.fill", text: "音量 \(Int(newValue * 100))%")
                }
                showHUDTemporarily()
            }
            .onEnded { value in
                dragInProgress = false
                if let start = horizontalSeekStart {
                    horizontalSeekStart = nil
                    if abs(value.translation.width) > abs(value.translation.height) {
                        seek(to: start + value.translation.width / 5)
                    }
                }
            }
    }

    private func setSystemVolume(_ value: Float) {
        guard let slider = VolumeBridge.shared.slider else { return }
        slider.value = value
        slider.sendActions(for: .valueChanged)
    }

    private func showHUDTemporarily() {
        hudTask?.cancel()
        hudTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            hud = nil
        }
    }

    // MARK: - 顶部 / 底部控件

    private var topBar: some View {
        VStack {
            HStack {
                Text(detail.title)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer()
                Menu {
                    Button(loopPlay ? "循环播放：开" : "循环播放：关") { loopPlay.toggle() }
                    Button("截图存相册") { captureFrame() }
                    Button("锁定控件") {
                        controlsLocked = true
                        controlsVisible = false
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundColor(.white)
                }
                Button { isFullscreen = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .foregroundColor(.white)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                LinearGradient(
                    colors: [.black.opacity(0.6), .clear],
                    startPoint: .top, endPoint: .bottom
                )
            )
            Spacer()
        }
    }

    private var bottomControls: some View {
        VStack(spacing: 4) {
            Spacer()
            VStack(spacing: 6) {
                SeekBar(
                    current: currentTime,
                    buffered: buffered,
                    duration: duration,
                    scrubValue: scrubbing ? scrubValue : nil,
                    onScrubChanged: { value in
                        scrubbing = true
                        scrubValue = value
                    },
                    onScrubEnded: { value in
                        scrubbing = false
                        scrubValue = 0
                        seek(to: value)
                    }
                )
                HStack(spacing: 14) {
                    Button(action: togglePlay) {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .foregroundColor(.white)
                    }
                    Button { seek(by: -15) } label: {
                        Image(systemName: "gobackward.15").foregroundColor(.white)
                    }
                    Button { seek(by: 15) } label: {
                        Image(systemName: "goforward.15").foregroundColor(.white)
                    }
                    Text("\(formatClockTime(displayTime)) / \(formatClockTime(duration))")
                        .font(.caption2)
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Spacer()
                    Menu {
                        ForEach([0.5, 1.0, 1.25, 1.5, 2.0], id: \.self) { speed in
                            Button(speed == 1.0 ? "正常 1x" : "\(speed)x") { setRate(Float(speed)) }
                        }
                    } label: {
                        Text(rate == 1 ? "倍速" : "\(rate)x")
                            .font(.caption)
                            .foregroundColor(.white)
                    }
                    if pipSupported {
                        Button { togglePiP() } label: {
                            Image(systemName: isPipActive ? "pip.exit" : "pip.enter")
                                .foregroundColor(.white)
                        }
                    }
                    Button { fillMode.toggle() } label: {
                        Image(systemName: fillMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .foregroundColor(.white)
                    }
                    SystemVolumeView()
                        .frame(width: 80, height: 30)
                    Button { isFullscreen = true } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .foregroundColor(.white)
                    }
                }
                .padding(.horizontal, 12)
            }
            .padding(.bottom, 6)
            .background(
                LinearGradient(
                    colors: [.clear, .black.opacity(0.6)],
                    startPoint: .top, endPoint: .bottom
                )
            )
        }
    }

    private var centerPlayButton: some View {
        Button(action: togglePlay) {
            Image(systemName: "play.fill")
                .font(.system(size: 28))
                .foregroundColor(.white)
                .frame(width: 64, height: 64)
                .glassCard(cornerRadius: 32)
        }
    }

    private var replayButton: some View {
        Button {
            seek(to: 0)
            togglePlay()
        } label: {
            Label("重播", systemImage: "arrow.counterclockwise")
                .foregroundColor(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassCard(cornerRadius: 20)
        }
    }

    private var streamMissingView: some View {
        VStack(spacing: 12) {
            Image(systemName: "play.slash")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text("播放地址未拿到，请重试")
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("重试") { onRetry?() }
                .buttonStyle(.bordered)
                .tint(.white)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 播放控制

    /// 中字/原版切换：不断掉播放器，只换当前 item，并尽量保持原播放位置。
    /// 以前这里只在 player == nil 时建播放器，切中字版换了地址也不会生效。
    /// 现在换地址也不再同步 replace+seek+play：新 item 没 ready 就 seek/play
    /// 是黑屏 0:00 的直接原因，改成等 readyToPlay 再 seek+play（见 waitReadyThenStart）。
    private func switchStream(to urlString: String) {
        guard let url = URL(string: urlString), let player else { return }
        if (player.currentItem?.asset as? AVURLAsset)?.url.absoluteString == urlString { return }
        let wasPlaying = isPlaying
        let pos = currentTime
        readyTask?.cancel()
        readyTask = nil
        playFailed = false
        playError = nil
        isBuffering = true
        didEnd = false
        stallSince = nil
        stallLastTime = -1
        duration = parseDurationString(detail.duration)
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        player.replaceCurrentItem(with: item)
        // 原版 item 还没 ready 就被换掉时，play() 还没跑过、isPlaying
        // 还是 false：只看 wasPlaying 会丢自动播放，用 autoplayPending 接着。
        readyTask = Task {
            await waitReadyThenStart(item: item, seekTo: pos > 0 ? pos : nil, shouldPlay: wasPlaying || autoplayPending)
        }
        resetHideTimer()
    }

    /// 等指定 item 到 readyToPlay 再 seek+play；没就绪前什么都不做。
    /// 失败（地址失效 / 加载超时）就显示具体错误，不再静默黑屏。
    private func waitReadyThenStart(item: AVPlayerItem, seekTo: Double?, shouldPlay: Bool) async {
        // 最多等 20 秒：HLS 首片慢也要等，超时再报失败。
        var ready = false
        for _ in 0..<200 {
            if Task.isCancelled { return }
            if item.status == .readyToPlay { ready = true; break }
            if item.status == .failed { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        readyTask = nil
        guard !Task.isCancelled else { return }
        // 期间又被换过一次地址：这个 item 已经不是当前项，别动它。
        guard let player, player.currentItem === item else { return }
        guard ready else {
            playFailed = true
            playError = item.error?.localizedDescription ?? "加载超时，请重试"
            isBuffering = false
            if isPlaying { isPlaying = false }
            return
        }
        isBuffering = false
        if startupSeconds == nil, let setupDate {
            startupSeconds = Date().timeIntervalSince(setupDate)
        }
        if let seekTo {
            // seek 完成后再 play：seek 还没生效就播，画面会停在 0:00。
            // 用 completionHandler 版 seek（各版本都有），不依赖异步版 seek 的可用性。
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                player.seek(to: CMTime(seconds: seekTo, preferredTimescale: 600)) { _ in cont.resume() }
            }
            guard !Task.isCancelled, player.currentItem === item else { return }
            currentTime = seekTo
        }
        if shouldPlay {
            player.play()
            isPlaying = true
        }
        // 起播决定做完了才消费自动播放意图：清早了，换地址正好卡在
        // seek 等待里时，switchStream 会以为用户不要自动播放。
        autoplayPending = false
        resetHideTimer()
    }

    /// 播放失败重建播放器：从当前进度续播，而不是从头开始。
    /// resetStall 只在用户手动重试时传 true；看门狗自动重建不重置，
    /// 否则重建一次后计数清零、会无限重建下去。
    private func rebuildPlayer(resetStall: Bool = true) {
        resumePosition = currentTime
        readyTask?.cancel()
        readyTask = nil
        if resetStall { stallRebuilt = false }
        stallSince = nil
        stallLastTime = -1
        player?.pause()
        player = nil
        playFailed = false
        playError = nil
        isBuffering = false
        setupPlayerIfNeeded()
    }

    private func setupPlayerIfNeeded() {
        guard player == nil, hasStream,
              let urlString = detail.streamURL,
              let url = URL(string: urlString) else { return }
        // 只在第一次建播放器时装填自动播放意图：重建（失败重试/看门狗）
        // 不重装，否则用户暂停后重建会自己又播起来。
        if !autoplayArmed {
            autoplayPending = autoplay
            autoplayArmed = true
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // 音频会话失败不影响建播放器，继续
        }
        setupDate = Date()
        startupSeconds = nil
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        let p = AVPlayer(playerItem: item)
        p.automaticallyWaitsToMinimizeStalling = true
        player = p
        duration = parseDurationString(detail.duration)
        let start = resumePosition ?? startPosition
        resumePosition = nil
        playFailed = false
        playError = nil
        isBuffering = true
        stallSince = nil
        stallLastTime = -1
        // 起播位置和 play 都等 item readyToPlay 之后再做：建好就 seek/play
        // 是黑屏 0:00 的另一半原因。不断点续看时 currentTime 先显示断点位置。
        if start > 0 { currentTime = start }
        readyTask?.cancel()
        readyTask = Task {
            await waitReadyThenStart(item: item, seekTo: start > 0 ? start : nil, shouldPlay: autoplay)
        }
        resetHideTimer()
    }

    private func setupPiP() {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let layer = layerHolder.layer,
              let pip = AVPictureInPictureController(playerLayer: layer) else { return }
        pipDelegate.onStart = { MainActor.assumeIsolated { self.isPipActive = true } }
        pipDelegate.onStop = { MainActor.assumeIsolated { self.isPipActive = false } }
        pip.delegate = pipDelegate
        pipController = pip
        pipSupported = true
    }

    private func togglePiP() {
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else {
            pip.startPictureInPicture()
        }
    }

    private func togglePlay() {
        guard let player else { return }
        // 用户手动接管了播放/暂停，自动播放意图作废：之后再换地址
        // （比如后台回来的中字版）不能再自己播起来。
        autoplayPending = false
        if didEnd {
            player.seek(to: .zero)
            currentTime = 0
            didEnd = false
            player.play()
            isPlaying = true
        } else if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
        resetHideTimer()
    }

    private func seek(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    private func seek(to seconds: Double) {
        guard let player else { return }
        let target = min(max(0, seconds), duration > 0 ? duration : seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        currentTime = target
        didEnd = false
        resetHideTimer()
    }

    private func setRate(_ speed: Float) {
        rate = speed
        guard let player else { return }
        if isPlaying {
            player.rate = speed
        } else {
            player.defaultRate = speed
        }
    }

    private func toggleControls() {
        controlsVisible.toggle()
        if controlsVisible {
            resetHideTimer()
        } else {
            hideTask?.cancel()
        }
    }

    private func resetHideTimer() {
        hideTask?.cancel()
        guard isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            controlsVisible = false
        }
    }

    // MARK: - 状态轮询与进度保存

    private func pollLoop() async {
        guard player != nil else { return }
        while !Task.isCancelled {
            updatePlaybackState()
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private func updatePlaybackState() {
        guard let player, let item = player.currentItem else { return }
        // 播放器在等数据 = 卡顿缓冲；等新 item 就绪期间也算缓冲，不显示播放按钮误导。
        isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate || readyTask != nil
        if item.status == .failed {
            // 首次失败先自动重建一次再试：m3u8 CDN 偶发 403/500/超时
            // （surrit.mrstcdn.store 前面是 Cloudflare，会拦机房出口 IP），
            // 服务器二十遍实测里失败后重试多数能通；只自动试一次，
            // 再失败才显示错误、让用户点重试，不无限循环。
            if !stallRebuilt {
                stallRebuilt = true
                rebuildPlayer(resetStall: false)
                return
            }
            playFailed = true
            playError = item.error?.localizedDescription
            if isPlaying { isPlaying = false }
        }
        // item 没 ready 之前 currentTime 一直是 0：别用 0 覆盖断点位置显示。
        if !scrubbing, item.status == .readyToPlay {
            let t = player.currentTime().seconds
            if t.isFinite { currentTime = t }
        }
        let d = item.duration.seconds
        if d.isFinite, d > 0 { duration = d }
        if let range = item.loadedTimeRanges.first?.timeRangeValue {
            let end = range.start.seconds + range.duration.seconds
            if end.isFinite { buffered = end }
        }
        // 真假播放用 timeControlStatus 判：rate>0 只表示“要求播”，
        // item 还没就绪 / 卡住时 rate 也是 >0，用它会把黑屏误判成正在播。
        let playing = player.timeControlStatus == .playing
        if playing != isPlaying { isPlaying = playing }
        if duration > 0, currentTime >= duration - 0.3, !didEnd, isPlaying {
            if loopPlay {
                player.seek(to: .zero)
                currentTime = 0
                player.play()
            } else {
                didEnd = true
                player.pause()
                isPlaying = false
            }
        }
        if isPlaying, currentTime > 0 {
            let now = Date()
            if now.timeIntervalSince(lastSavedAt) > 5 {
                lastSavedAt = now
                saveCurrentProgress()
            }
        }
        // 卡死看门狗：item 已就绪、真在播（timeControlStatus == .playing），
        // 但 currentTime 连续 5 秒不动，就是黑屏卡死。先自动重建一次；
        // 重建后仍不动，才显示失败加具体错误，不无限重建。
        if playing, item.status == .readyToPlay {
            if currentTime == stallLastTime {
                if stallSince == nil {
                    stallSince = Date()
                } else if Date().timeIntervalSince(stallSince!) >= 5 {
                    stallSince = nil
                    if !stallRebuilt {
                        stallRebuilt = true
                        rebuildPlayer(resetStall: false)
                        return
                    }
                    playFailed = true
                    playError = item.error?.localizedDescription ?? "播放卡住了，请重试"
                    isPlaying = false
                }
            } else {
                stallLastTime = currentTime
                stallSince = nil
            }
        } else {
            stallLastTime = currentTime
            stallSince = nil
        }
    }

    /// 截当前帧存相册
    private func captureFrame() {
        guard let player, let item = player.currentItem else { return }
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.appliesPreferredTrackTransform = true
        let time = player.currentTime()
        generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, image, _, _, _ in
            guard let image else { return }
            let uiImage = UIImage(cgImage: image)
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else { return }
                PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: uiImage)
                }
            }
            Task { @MainActor in
                hud = PlayerHUD(icon: "camera.fill", text: "截图已保存到相册")
                showHUDTemporarily()
            }
        }
    }

    private func saveCurrentProgress() {
        guard currentTime > 0 else { return }
        store.saveProgress(code: detail.code, position: currentTime)
    }

    private func saveAndTeardown() {
        saveCurrentProgress()
        readyTask?.cancel()
        readyTask = nil
        hideTask?.cancel()
        hudTask?.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
        if !isPipActive {
            player?.pause()
            try? AVAudioSession.sharedInstance().setActive(false)
        }
    }
}

// MARK: - 播放层

final class PlayerLayerHolder {
    weak var layer: AVPlayerLayer?
}

final class PlayerLayerContainerView: UIView {
    let playerLayer = AVPlayerLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }
}

struct PlayerLayerView: UIViewRepresentable {
    var player: AVPlayer
    var holder: PlayerLayerHolder?

    func makeUIView(context: Context) -> PlayerLayerContainerView {
        let v = PlayerLayerContainerView()
        v.playerLayer.player = player
        holder?.layer = v.playerLayer
        return v
    }

    func updateUIView(_ uiView: PlayerLayerContainerView, context: Context) {
        uiView.playerLayer.player = player
        holder?.layer = uiView.playerLayer
    }
}

// MARK: - 画中画代理

final class PiPDelegate: NSObject, AVPictureInPictureControllerDelegate {
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?

    func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        onStart?()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        onStop?()
    }
}

// MARK: - 系统音量桥：MPVolumeView 的 slider 懒创建，找到后留给手势调音量用

final class VolumeBridge: @unchecked Sendable {
    static let shared = VolumeBridge()
    weak var slider: UISlider?
    private init() {}
}

struct SystemVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView()
        v.showsRouteButton = false
        return v
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        DispatchQueue.main.async {
            if let slider = uiView.subviews.compactMap({ $0 as? UISlider }).first {
                VolumeBridge.shared.slider = slider
            }
        }
    }
}

// MARK: - HUD 与进度条

struct PlayerHUD: Equatable {
    var icon: String
    var text: String
}

struct PlayerHUDView: View {
    var hud: PlayerHUD

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: hud.icon)
                .font(.title2)
                .foregroundColor(.white)
            Text(hud.text)
                .font(.subheadline)
                .foregroundColor(.white)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .glassCard(cornerRadius: 14)
    }
}

struct SeekBar: View {
    var current: Double
    var buffered: Double
    var duration: Double
    var scrubValue: Double?
    var onScrubChanged: (Double) -> Void
    var onScrubEnded: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let shown = scrubValue ?? current
            let progress = duration > 0 ? min(max(shown / duration, 0), 1) : 0
            let buf = duration > 0 ? min(max(buffered / duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.3)).frame(height: 4)
                Capsule().fill(Color.white.opacity(0.5))
                    .frame(width: width * CGFloat(buf), height: 4)
                Capsule().fill(Color.red)
                    .frame(width: width * CGFloat(progress), height: 4)
                Circle().fill(Color.white)
                    .frame(width: 14, height: 14)
                    .offset(x: width * CGFloat(progress) - 7)
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let fraction = min(max(value.location.x / width, 0), 1)
                        onScrubChanged(fraction * duration)
                    }
                    .onEnded { value in
                        let fraction = min(max(value.location.x / width, 0), 1)
                        onScrubEnded(fraction * duration)
                    }
            )
        }
        .frame(height: 20)
    }
}

// MARK: - 全屏播放器：复用同一个 AVPlayer 再挂一层画面，退出恢复竖屏

struct FullscreenPlayerView: View {
    var player: AVPlayer
    var title: String
    var code: String = ""
    // 绑定而不是创建时传值：1–2 秒内进全屏时时长还是 0，传值版全屏里
    // 永远显示 0:00、进度条也拖不动；绑定后 updateState 会补上真实时长。
    @Binding var duration: Double
    var onClose: () -> Void
    /// 全屏里用户点了暂停：告诉内嵌播放器清掉 autoplayPending，
    /// 否则后台中字版换地址时会自己播起来。
    var onUserPause: (() -> Void)? = nil

    @State private var currentTime: Double = 0
    @State private var buffered: Double = 0
    @State private var isPlaying = false
    /// 全屏里也要显示缓冲/失败状态：以前只有内嵌页有，卡住时全屏只剩冻帧。
    @State private var isBuffering = false
    @State private var playFailed = false
    @State private var controlsVisible = true
    @State private var rate: Float = 1
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var hud: PlayerHUD?
    @State private var hudTask: Task<Void, Never>?
    @State private var hideTask: Task<Void, Never>?
    @State private var dragInProgress = false
    @State private var dragStartBrightness: CGFloat = 0
    @State private var dragStartVolume: Float = 0
    @State private var controlsLocked = false
    @State private var layerHolder = PlayerLayerHolder()
    @State private var fillMode = false
    @State private var horizontalSeekStart: Double?

    var displayTime: Double { scrubbing ? scrubValue : currentTime }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerLayerView(player: player, holder: layerHolder)
            HStack(spacing: 0) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 1) { if !controlsLocked { toggleControls() } }
                    .onTapGesture(count: 2) { if !controlsLocked { seek(by: -15) } }
                    .onLongPressGesture(minimumDuration: 0.4, pressing: { pressing in
                        if !controlsLocked { longPressSpeed(pressing) }
                    }) {}
                    .gesture(verticalDragGesture(isLeft: true))
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 1) { if !controlsLocked { toggleControls() } }
                    .onTapGesture(count: 2) { if !controlsLocked { seek(by: 15) } }
                    .onLongPressGesture(minimumDuration: 0.4, pressing: { pressing in
                        if !controlsLocked { longPressSpeed(pressing) }
                    }) {}
                    .gesture(verticalDragGesture(isLeft: false))
            }
            .simultaneousGesture(
                MagnificationGesture()
                    .onEnded { scale in
                        if scale > 1.2 { fillMode = true }
                        if scale < 0.8 { fillMode = false }
                        layerHolder.layer?.videoGravity = fillMode ? .resizeAspectFill : .resizeAspect
                    }
            )
            if !code.isEmpty {
                SubtitleOverlay(code: code, currentTime: currentTime)
            }
            if controlsLocked {
                VStack {
                    HStack {
                        Button {
                            controlsLocked = false
                            controlsVisible = true
                            resetHideTimer()
                        } label: {
                            Image(systemName: "lock.fill")
                                .foregroundColor(.white)
                                .padding(10)
                                .glassCard(cornerRadius: 20)
                        }
                        Spacer()
                    }
                    Spacer()
                }
                .padding(8)
            } else if controlsVisible {
                VStack {
                    HStack {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .foregroundColor(.white)
                                .padding(8)
                        }
                        Text(title)
                            .font(.subheadline)
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Spacer()
                        Button {
                            controlsLocked = true
                            controlsVisible = false
                        } label: {
                            Image(systemName: "lock.open.fill")
                                .foregroundColor(.white)
                                .padding(8)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .background(
                        LinearGradient(
                            colors: [.black.opacity(0.6), .clear],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    Spacer()
                    VStack(spacing: 6) {
                        // 大快进/后退按钮：放在进度条上方、画面下方那片空黑区里
                        // （竖屏全屏时 16:9 画面上下留黑边，这里正好是用户圈出的位置），
                        // 只在 controlsVisible 时显示，和底部栏一起显隐。
                        // 2026-12-03 用户反馈那排看着没居中：HStack 改成占满宽度
                        // 再居中（frame maxWidth .infinity），不是只靠内容宽度；
                        // 底部间距由 36 改 60，整排再上移 24 点，仍在黑区中间，
                        // 不压画面、不碰进度条。中间加暂停/播放键，和两边一样大。
                        HStack(spacing: 60) {
                            Button { seek(by: -15) } label: {
                                Image(systemName: "gobackward.15")
                                    .font(.system(size: 48))
                                    .foregroundColor(.white)
                                    .frame(width: 64, height: 64)
                                    .contentShape(Rectangle())
                            }
                            Button(action: togglePlay) {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 48))
                                    .foregroundColor(.white)
                                    .frame(width: 64, height: 64)
                                    .contentShape(Rectangle())
                            }
                            Button { seek(by: 15) } label: {
                                Image(systemName: "goforward.15")
                                    .font(.system(size: 48))
                                    .foregroundColor(.white)
                                    .frame(width: 64, height: 64)
                                    .contentShape(Rectangle())
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 60)
                        SeekBar(
                            current: currentTime,
                            buffered: buffered,
                            duration: duration,
                            scrubValue: scrubbing ? scrubValue : nil,
                            onScrubChanged: { value in
                                scrubbing = true
                                scrubValue = value
                            },
                            onScrubEnded: { value in
                                scrubbing = false
                                scrubValue = 0
                                seek(to: value)
                            }
                        )
                        HStack(spacing: 16) {
                            Button(action: togglePlay) {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .foregroundColor(.white)
                            }
                            Text("\(formatClockTime(displayTime)) / \(formatClockTime(duration))")
                                .font(.caption2)
                                .foregroundColor(.white)
                            Spacer()
                            Menu {
                                ForEach([0.5, 1.0, 1.25, 1.5, 2.0], id: \.self) { speed in
                                    Button(speed == 1.0 ? "正常 1x" : "\(speed)x") { setRate(Float(speed)) }
                                }
                            } label: {
                                Text(rate == 1 ? "倍速" : "\(rate)x")
                                    .font(.caption)
                                    .foregroundColor(.white)
                            }
                            Button(action: onClose) {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .foregroundColor(.white)
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .padding(.bottom, 8)
                    .background(
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.6)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                }
            }
            if !isPlaying && !isBuffering && !playFailed {
                Button(action: togglePlay) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 28))
                        .foregroundColor(.white)
                        .frame(width: 64, height: 64)
                        .glassCard(cornerRadius: 32)
                }
            }
            if isBuffering && !playFailed {
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                    Text("缓冲中…")
                        .font(.caption)
                        .foregroundColor(.white)
                }
            }
            if playFailed {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundColor(.white)
                    Text("播放失败，退出后点重试")
                        .font(.subheadline)
                        .foregroundColor(.white)
                }
            }
            if let hud {
                PlayerHUDView(hud: hud)
                    .allowsHitTesting(false)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onAppear {
            requestInterfaceOrientation(.landscapeRight)
            UIApplication.shared.isIdleTimerDisabled = true
            resetHideTimer()
        }
        .onDisappear {
            requestInterfaceOrientation(.portrait)
            UIApplication.shared.isIdleTimerDisabled = false
            hideTask?.cancel()
            hudTask?.cancel()
        }
        .task {
            while !Task.isCancelled {
                updateState()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func updateState() {
        if !scrubbing {
            let t = player.currentTime().seconds
            if t.isFinite { currentTime = t }
        }
        if let range = player.currentItem?.loadedTimeRanges.first?.timeRangeValue {
            let end = range.start.seconds + range.duration.seconds
            if end.isFinite { buffered = end }
        }
        // 时长在这里补：进全屏早、item 还没 ready 时传进来的 duration 是 0。
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        // 别用 rate>0 判播放：卡顿等数据时 rate 也是 >0，会把冻帧误判成正在播，
        // 中央播放键就藏起来了；和内嵌页一样用 timeControlStatus 判。
        isPlaying = player.timeControlStatus == .playing
        isBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        playFailed = player.currentItem?.status == .failed
    }

    private func togglePlay() {
        if isPlaying {
            player.pause()
            isPlaying = false
            onUserPause?()
        } else {
            // 播到头了再点播放：先回 0 再播，否则 play() 在片尾什么都不做。
            if duration > 0, currentTime >= duration - 0.3 { seek(to: 0) }
            player.play()
            isPlaying = true
        }
        resetHideTimer()
    }

    private func seek(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    private func seek(to seconds: Double) {
        let target = min(max(0, seconds), duration > 0 ? duration : seconds)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
        currentTime = target
        resetHideTimer()
    }

    private func setRate(_ speed: Float) {
        rate = speed
        if isPlaying {
            player.rate = speed
        } else {
            player.defaultRate = speed
        }
    }

    private func toggleControls() {
        controlsVisible.toggle()
        if controlsVisible {
            resetHideTimer()
        } else {
            hideTask?.cancel()
        }
    }

    private func resetHideTimer() {
        hideTask?.cancel()
        guard isPlaying else { return }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            controlsVisible = false
        }
    }

    private func longPressSpeed(_ pressing: Bool) {
        guard isPlaying else { return }
        if pressing {
            player.rate = 2
            hud = PlayerHUD(icon: "forward.fill", text: "2 倍速")
            showHUDTemporarily()
        } else {
            player.rate = rate
        }
    }

    private func showHUDTemporarily() {
        hudTask?.cancel()
        hudTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            hud = nil
        }
    }

    private func verticalDragGesture(isLeft: Bool) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard !controlsLocked else { return }
                // 横滑调进度：预览目标时间，松手才跳
                if abs(value.translation.width) > abs(value.translation.height) {
                    if horizontalSeekStart == nil { horizontalSeekStart = currentTime }
                    let target = min(max((horizontalSeekStart ?? currentTime) + value.translation.width / 5, 0),
                                     duration > 0 ? duration : .infinity)
                    hud = PlayerHUD(
                        icon: value.translation.width >= 0 ? "goforward" : "gobackward",
                        text: "\(formatClockTime(target)) / \(formatClockTime(duration))"
                    )
                    showHUDTemporarily()
                    return
                }
                if !dragInProgress {
                    dragInProgress = true
                    dragStartBrightness = UIScreen.main.brightness
                    dragStartVolume = AVAudioSession.sharedInstance().outputVolume
                }
                let delta = -value.translation.height / 200
                if isLeft {
                    let newValue = min(max(dragStartBrightness + delta, 0), 1)
                    UIScreen.main.brightness = newValue
                    hud = PlayerHUD(icon: "sun.max.fill", text: "亮度 \(Int(newValue * 100))%")
                } else {
                    let newValue = min(max(dragStartVolume + Float(delta), 0), 1)
                    if let slider = VolumeBridge.shared.slider {
                        slider.value = newValue
                        slider.sendActions(for: .valueChanged)
                    }
                    hud = PlayerHUD(icon: "speaker.wave.3.fill", text: "音量 \(Int(newValue * 100))%")
                }
                hudTask?.cancel()
                hudTask = Task {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled else { return }
                    hud = nil
                }
            }
            .onEnded { value in
                dragInProgress = false
                if let start = horizontalSeekStart {
                    horizontalSeekStart = nil
                    if abs(value.translation.width) > abs(value.translation.height) {
                        seek(to: start + value.translation.width / 5)
                    }
                }
            }
    }
}

private func requestInterfaceOrientation(_ orientation: UIInterfaceOrientation) {
    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
    let mask: UIInterfaceOrientationMask = orientation == .portrait ? .portrait : .landscapeRight
    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
}
