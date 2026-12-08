import SwiftUI
import Combine

enum ProjectionSource: String, CaseIterable, Identifiable {
    case dashboard = "主题"
    case photo = "照片"
    case music = "音乐"
    case carPlay = "CarPlay"
    var id: Self { self }
}

@MainActor final class ProjectionSession: ObservableObject {
    @Published private(set) var status = "尚未开始"
    @Published private(set) var isRunning = false
    @Published private(set) var receiverResponded = false
    @Published private(set) var frames = 0
    @Published private(set) var dropped = 0
    @Published private(set) var encodeMilliseconds = 0
    @Published private(set) var targetFPS = 10
    @Published private(set) var outgoingFPS = 0.0
    let connection = NinebotVehicleConnection()
    @Published var source: ProjectionSource = .dashboard {
        didSet {
            guard oldValue != source else { return }
            if source != .carPlay && !isLocalCarPlayRunning { stopCarPlay() }
            resetPicture()
        }
    }
    @Published var photoFrame: UIImage? {
        didSet { cachedPhotoFrame = nil }
    }
    private var cachedPhotoFrame: CGImage?
    @Published private(set) var carPlayStatus = "未连接"
    @Published private(set) var hasCarPlayFrame = false
    private(set) var phoneFrames = CarPlayFrameStore()
    var outputQuality: ProjectionQuality = .compatible
    var frameRate: ProjectionFrameRate = .automatic
    var musicSnapshot = MusicSnapshot()
    var musicTheme: MusicTheme = .lyrics
    @Published private(set) var carPlayMusic: CarPlayMusicInfo?
    @Published var carPlaySyncedLyrics: CarPlayLyricLines?
    @Published var showsCarPlayRollingLyrics = true
    @Published var showsCarPlayCaption = UserDefaults.standard.object(forKey: "carPlay.showsCaption") as? Bool ?? false {
        didSet { UserDefaults.standard.set(showsCarPlayCaption, forKey: "carPlay.showsCaption") }
    }
    @Published private var carPlayMusicMode: CarPlayMusicMode = .videoOnly
    @Published private(set) var carPlayMusicFailures: [String] = []
    @Published private(set) var carPlayMusicStatus: CarPlayMusicStatus?
    var carPlayMusicEnabled: Bool { carPlayMusicMode.receivesMusic }
    var canReconnectCarPlayForMusic: Bool {
        guard isLocalCarPlayRunning, hasCarPlayFrame else { return false }
        if case .requestFailed? = carPlayMusicStatus { return true }
        return !carPlayMusicEnabled
    }
    var carPlayMusicDiagnostics: String {
        (carPlayMusicFailures + [carPlayMusicStatus?.message].compactMap { $0 }).joined(separator: "\n")
    }
    var carPlayAvailable: Bool { isLocalCarPlayRunning || hasCarPlayFrame }
    var hasExternalCarPlaySource: Bool { carPlayFeed != nil }
    var canSendCarPlayTouch: Bool { isLocalCarPlayRunning || carPlayFeed?.canSendTouch == true }
    var carPlayCaption: String? {
        guard showsCarPlayCaption, isLocalCarPlayRunning else { return nil }
        if let carPlaySyncedLyrics {
            let caption = carPlaySyncedLyrics.caption
            return caption.isEmpty ? nil : caption
        }
        return showsCarPlayRollingLyrics ? carPlayMusic?.rollingLyric : nil
    }
    var reservedTop = SmallDisplay.defaultReservedTop {
        didSet { if oldValue != reservedTop { resetPicture() } }
    }
    @Published private(set) var isLocalCarPlayRunning = false
    private var carPlayFeed: CarWithinFeed?
    private var localCarPlay: LocalCarPlayReceiver?
    private var localCarPlayProbe: SameDeviceProbe?
    private var localCarPlayConfig: ReceiverConfiguration?
    private var localStartup: Date?
    private var lastWiFiCheck = Date.distantPast
    private var wifiMismatchSince: Date?
    private var isBackgrounded = false
    private var foregroundRecoveryUntil = Date.distantPast
    private var carPlayBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var carPlayBackgroundDeadline: Task<Void, Never>?
    private var pendingCarPlayResume: (config: ReceiverConfiguration, music: CarPlayMusicMode, source: ProjectionSource)?
    private var carPlayResumeTask: Task<Void, Never>?
    private var carPlayTimer: Timer?
    private var latestCarPlayImage: CGImage?
    private var cachedCarPlayFrame: UIImage?
    private var cachedCarPlayCaption: String?
    private var lastFrameKey: String?
    private var cachedDashboard: CGImage?
    private var lastTick = Date.distantPast
    var configuration = DialConfiguration.preset(.pulse)
    var snapshot = DialSnapshot()
    private var timer: Timer?
    private let queue = DispatchQueue(label: "NineRide.encoder", qos: .userInitiated)
    private var encoder: NRMPEGEncoder?
    private var encoding = false
    private var packetizer = SmallScreenPacketizer()
    private var epoch = UUID()
    private var started = Date()
    private var channelStarted: Date?
    private var waitingForVideoChannelSince: Date?
    private var lastHeartbeat = Date.distantPast
    private var lastReply = Date.distantPast
    private var heartbeatIndex: UInt32 = 0
    private var pendingHeartbeats: [UInt32] = []
    private var framePacing = ProjectionFramePacing()
    private var timestamp: UInt32 = 0
    private var lastFrameSent: TimeInterval?
    private var encoderNeedsRestart = false
    private var fellBackToCompatibility = false

    var hasProjectionPicture: Bool {
        switch source {
        case .dashboard: return true
        case .photo: return photoFrame != nil
        case .music: return musicSnapshot.hasTrack
        case .carPlay: return hasCarPlayFrame
        }
    }

    var canStartProjection: Bool {
        !isRunning && connection.canScan && connection.garage.selected != nil && hasProjectionPicture
    }

    func beginLocalCarPlay(ssid: String, password: String, channel: UInt8, vehicleIcon: Data? = nil,
                           vehicleIconLabel: String = CarPlayVehicleIcon.defaultLabel, receiveMusic: Bool) {
        carPlayMusicFailures.removeAll()
        let mode: CarPlayMusicMode = receiveMusic ? .lyricsAndArtwork : showsCarPlayCaption ? .lyrics : .videoOnly
        startLocalCarPlay(ssid: ssid, password: password, channel: channel, vehicleIcon: vehicleIcon,
                          vehicleIconLabel: vehicleIconLabel, music: mode)
    }

    func reconnectLocalCarPlayForMusic(preferArtwork: Bool = true) {
        guard canReconnectCarPlayForMusic, let config = localCarPlayConfig else { return }
        let canTryArtwork = preferArtwork && !carPlayMusicEnabled && carPlayMusicFailures.isEmpty
        let music: CarPlayMusicMode = canTryArtwork ? .lyricsAndArtwork : .lyrics
        carPlayMusicFailures.removeAll()
        startLocalCarPlay(ssid: config.ssid, password: config.password, channel: config.wifiChannel,
                          vehicleIcon: config.vehicleIcon, vehicleIconLabel: config.vehicleIconLabel,
                          music: music, projectionSource: source)
    }

    private func startLocalCarPlay(ssid: String, password: String, channel: UInt8, vehicleIcon: Data?,
                                   vehicleIconLabel: String, music: CarPlayMusicMode,
                                   projectionSource: ProjectionSource = .carPlay) {
        stopCarPlay()
        guard let address = ReceiverConfiguration.wifiIPv4Address() else {
            carPlayStatus = "请先将 iPhone 连到 Wi-Fi，再启动本机 CarPlay"
            return
        }
        do {
            let identity = try CarPlayIdentityVault.load()
            let config = try ReceiverConfiguration(address: address, ssid: ssid, password: password,
                                                   channel: channel, reservedTop: reservedTop, vehicleIcon: vehicleIcon,
                                                   vehicleIconLabel: vehicleIconLabel)
            let keys = try AirPlayCredentials()
            let local = LocalCarPlayReceiver(frames: phoneFrames)
            let probe = SameDeviceProbe()
            probe.musicMode = music
            localCarPlay = local
            localCarPlayProbe = probe
            localCarPlayConfig = config
            localStartup = Date()
            lastWiFiCheck = .distantPast
            wifiMismatchSince = nil
            isLocalCarPlayRunning = true
            carPlayMusicMode = music
            source = projectionSource
            if music.receivesMusic { carPlayMusicStatus = .connecting(music) }
            carPlayStatus = "正在通过 Wi-Fi 启动本机 CarPlay"
            probe.onMusic = { [weak self, weak probe] update in
                guard let self, let probe, self.localCarPlayProbe === probe else { return }
                self.carPlayMusic = update
            }
            probe.onMusicStatus = { [weak self, weak probe] status in
                guard let self, let probe, self.localCarPlayProbe === probe else { return }
                self.carPlayMusicStatus = status
            }
            local.onReady = { [weak self, weak local, weak probe] port in
                guard let self, let local, let probe, self.localCarPlay === local else { return }
                var active = config
                active.port = port
                probe.start(configuration: active, identity: identity)
            }
            local.onControl = { [weak self, weak probe] in
                guard let self, let probe, self.localCarPlayProbe === probe else { return }
                probe.didConnectControl()
            }
            local.onFailure = { [weak self, weak local] message in
                guard let self, let local, self.localCarPlay === local else { return }
                self.finishLocalCarPlay(message: message)
            }
            probe.onStage = { [weak self, weak probe] message in
                guard let self, let probe, self.localCarPlayProbe === probe else { return }
                self.carPlayStatus = message
            }
            probe.onFinished = { [weak self, weak probe] message in
                guard let self, let probe, self.localCarPlayProbe === probe else { return }
                self.finishLocalCarPlay(message: message)
            }
            local.start(config: config, identity: identity, keys: keys)
            startCarPlayUpdates()
        } catch let error as CarPlayIdentityVault.VaultError {
            carPlayStatus = error.localizedDescription
        } catch {
            carPlayStatus = "请检查 Wi-Fi 名称、密码、信道及本机钥匙串权限"
        }
    }

    private func finishLocalCarPlay(message: String) {
        if let config = localCarPlayConfig,
           (isBackgrounded || (localStartup == nil && Date() < foregroundRecoveryUntil)) {
            let resume = (config, carPlayMusicMode, source)
            stopCarPlay(message: "CarPlay 连接已中断，返回应用后将尝试恢复")
            pendingCarPlayResume = resume
            if !isBackgrounded { resumeCarPlayInForeground() }
            return
        }
        if carPlayMusicEnabled {
            carPlayMusicFailures.append("\(carPlayMusicMode.rawValue)会话 · \(message)")
        }
        if let fallback = carPlayMusicMode.fallback, localStartup != nil, let config = localCarPlayConfig {
            startLocalCarPlay(ssid: config.ssid, password: config.password, channel: config.wifiChannel,
                              vehicleIcon: config.vehicleIcon, vehicleIconLabel: config.vehicleIconLabel,
                              music: fallback, projectionSource: source)
        } else {
            stopCarPlay(message: message)
        }
    }

    func sendCarPlayTouch(x: Double, y: Double, down: Bool) {
        if let carPlayFeed {
            carPlayFeed.touch(x: x, y: y, down: down)
            return
        }
        guard let config = localCarPlayConfig else { return }
        let width = UInt16((min(1, max(0, x)) * Double(config.width - 1)).rounded())
        let height = UInt16((min(1, max(0, y)) * Double(config.height - 1)).rounded())
        localCarPlay?.touch(x: width, y: height, down: down)
    }

    func beginCarPlay(_ address: String, trustedRoot: Data? = nil) {
        guard let endpoint = CarWithinFeed.endpoint(address) else {
            carPlayStatus = "请输入 CarWithin 或 OpenXPlay 的网页地址"
            return
        }
        stopCarPlay()
        source = .carPlay
        let feed = CarWithinFeed(frames: phoneFrames)
        carPlayFeed = feed
        carPlayStatus = "等待外部 CarPlay 画面"
        feed.start(endpoint, trustedRoot: trustedRoot)
        startCarPlayUpdates()
    }
    private func startCarPlayUpdates() {
        carPlayTimer = Timer(timeInterval: 0.10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshCarPlay() }
        }
        if let carPlayTimer { RunLoop.main.add(carPlayTimer, forMode: .common) }
    }
    func stopCarPlay(message: String = "未连接") {
        carPlayResumeTask?.cancel()
        carPlayResumeTask = nil
        pendingCarPlayResume = nil
        endCarPlayBackgroundTask()
        localCarPlay?.stop()
        localCarPlay = nil
        localCarPlayProbe?.stop()
        localCarPlayProbe = nil
        localCarPlayConfig = nil
        localStartup = nil
        wifiMismatchSince = nil
        isLocalCarPlayRunning = false
        if carPlayMusicEnabled { carPlayMusicMode = .videoOnly }
        if carPlayMusicStatus != nil { carPlayMusicStatus = nil }
        if carPlayMusic != nil { carPlayMusic = nil }
        carPlayFeed?.stop()
        carPlayFeed = nil
        carPlayTimer?.invalidate()
        carPlayTimer = nil
        latestCarPlayImage = nil
        cachedCarPlayFrame = nil
        cachedCarPlayCaption = nil
        hasCarPlayFrame = false
        phoneFrames = CarPlayFrameStore()
        carPlayStatus = message
    }
    private func refreshCarPlay() {
        let now = Date()
        let image: CGImage?
        if let localCarPlay, let config = localCarPlayConfig {
            if !isBackgrounded && now.timeIntervalSince(lastWiFiCheck) >= 2 {
                lastWiFiCheck = now
                if ReceiverConfiguration.wifiIPv4Address() == config.address {
                    wifiMismatchSince = nil
                } else if let wifiMismatchSince, now.timeIntervalSince(wifiMismatchSince) >= 4 {
                    stopCarPlay(message: "Wi-Fi 已断开或变更，请重新连接")
                    return
                } else if wifiMismatchSince == nil {
                    wifiMismatchSince = now
                }
            }
            image = localCarPlay.lastFrame()
            if image != nil {
                localStartup = nil
                localCarPlayProbe?.videoDidStart()
                if carPlayStatus != "本机 CarPlay 已出画" { carPlayStatus = "本机 CarPlay 已出画" }
            } else if let localStartup, now.timeIntervalSince(localStartup) > 55 {
                finishLocalCarPlay(message: "CarPlay 启动超时，请检查 Wi-Fi、配件认证和系统授权")
                return
            } else if localStartup == nil {
                let remaining = foregroundRecoveryUntil.timeIntervalSince(now)
                if !isBackgrounded && remaining > 0 && remaining <= 5 {
                    finishLocalCarPlay(message: "返回前台后未恢复 CarPlay 画面")
                    return
                }
                if carPlayStatus != "正在等待 CarPlay 恢复画面" {
                    carPlayStatus = "正在等待 CarPlay 恢复画面"
                }
            }
        } else if let carPlayFeed {
            let (frame, message) = carPlayFeed.current()
            image = frame
            if carPlayStatus != message { carPlayStatus = message }
        } else { return }
        guard let image else {
            latestCarPlayImage = nil; cachedCarPlayFrame = nil
            if hasCarPlayFrame { hasCarPlayFrame = false }
            return
        }
        if !hasCarPlayFrame { hasCarPlayFrame = true }
        if latestCarPlayImage !== image {
            latestCarPlayImage = image
            cachedCarPlayFrame = nil
        }
    }
    private func resetPicture() {
        lastFrameKey = nil
        cachedPhotoFrame = nil
        latestCarPlayImage = nil
        refreshCarPlay()
    }
    func setBackground(_ value: Bool) {
        guard isBackgrounded != value else { return }
        isBackgrounded = value
        if value {
            carPlayResumeTask?.cancel()
            carPlayResumeTask = nil
            if isLocalCarPlayRunning { beginCarPlayBackgroundTask() }
            return
        }
        endCarPlayBackgroundTask()
        foregroundRecoveryUntil = Date().addingTimeInterval(8)
        wifiMismatchSince = nil
        lastWiFiCheck = .distantPast
        if pendingCarPlayResume != nil {
            resumeCarPlayInForeground()
        } else {
            refreshCarPlay()
        }
        if isRunning { tick() }
    }

    private func beginCarPlayBackgroundTask() {
        guard carPlayBackgroundTask == .invalid else { return }
        carPlayBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "CarPlay app transition") { [weak self] in
            self?.endCarPlayBackgroundTask()
        }
        guard carPlayBackgroundTask != .invalid else { return }
        carPlayBackgroundDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.endCarPlayBackgroundTask()
        }
    }

    private func endCarPlayBackgroundTask() {
        carPlayBackgroundDeadline?.cancel()
        carPlayBackgroundDeadline = nil
        guard carPlayBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(carPlayBackgroundTask)
        carPlayBackgroundTask = .invalid
    }

    private func resumeCarPlayInForeground() {
        guard carPlayResumeTask == nil, let pending = pendingCarPlayResume else { return }
        foregroundRecoveryUntil = .distantPast
        carPlayStatus = "正在恢复本机 CarPlay"
        carPlayResumeTask = Task { [weak self] in
            for _ in 0..<5 {
                guard let self, !Task.isCancelled, !self.isBackgrounded else { return }
                if ReceiverConfiguration.wifiIPv4Address() == pending.config.address {
                    self.startLocalCarPlay(ssid: pending.config.ssid, password: pending.config.password,
                                           channel: pending.config.wifiChannel, vehicleIcon: pending.config.vehicleIcon,
                                           vehicleIconLabel: pending.config.vehicleIconLabel, music: pending.music,
                                           projectionSource: pending.source)
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
            guard let self, !Task.isCancelled else { return }
            self.stopCarPlay(message: "未能恢复原 Wi-Fi，请检查网络后重连 CarPlay")
        }
    }
    private func outputFrame(now: Date) -> CGImage? {
        if source == .photo {
            if cachedPhotoFrame == nil, let photoFrame {
                cachedPhotoFrame = SmallDisplay.compose(photoFrame, reservedTop: reservedTop, fill: false).cgImage
            }
            return cachedPhotoFrame
        }
        if source == .carPlay {
            guard let image = phoneFrames.latest() else { return nil }
            if latestCarPlayImage !== image {
                latestCarPlayImage = image
                cachedCarPlayFrame = nil
            }
            let caption = carPlayCaption
            if cachedCarPlayFrame == nil || cachedCarPlayCaption != caption {
                cachedCarPlayFrame = SmallDisplay.compose(UIImage(cgImage: image), reservedTop: reservedTop,
                                                           fill: false, caption: caption)
                cachedCarPlayCaption = caption
            }
            return cachedCarPlayFrame?.cgImage
        }

        if source == .music {
            let key = [musicTheme.rawValue, musicSnapshot.renderKey, String(reservedTop), configuration.accent.rawValue,
                       musicSnapshot.cover.map { String(describing: ObjectIdentifier($0)) } ?? ""].joined(separator: "|")
            if key != lastFrameKey {
                let renderer = ImageRenderer(content: MusicDial(theme: musicTheme, music: musicSnapshot,
                                                               reservedTop: reservedTop, accent: configuration.accent.color))
                renderer.scale = 1
                renderer.isOpaque = true
                cachedDashboard = renderer.cgImage
                lastFrameKey = key
            }
            return cachedDashboard
        }

        var live = snapshot
        live.demo = false
        live.date = now
        live.vehicleBattery = connection.dashboardValue(.charge, now: now).map(Int.init)
        live.vehicleVoltage = connection.dashboardValue(.voltage, now: now)
        live.motorPower = connection.dashboardValue(.motorPower, now: now).map(Int.init)
        let fields = [configuration.primary] + configuration.secondary
        let metadata = [configuration.theme.rawValue, configuration.accent.rawValue, String(configuration.showLabels),
                        configuration.customText, String(reservedTop)]
        let key = (metadata + fields.flatMap {
            [$0.rawValue, live.value($0, custom: configuration.customText)]
        }).joined(separator: "\u{1f}")
        if key == lastFrameKey, let cachedDashboard { return cachedDashboard }
        let renderer = ImageRenderer(content: DialView(configuration: configuration, snapshot: live, reservedTop: reservedTop))
        renderer.scale = 1
        renderer.isOpaque = true
        cachedDashboard = renderer.cgImage
        lastFrameKey = key
        return cachedDashboard
    }

    func start() {
        guard canStartProjection else { return }
        encoder = NRMPEGEncoder(fps: Int32(frameRate.ceiling), bitRate: outputQuality.bitRate)
        guard encoder != nil else { status = "MPEG-2 编码器初始化失败"; return }
        epoch = UUID(); started = Date(); channelStarted = nil; waitingForVideoChannelSince = nil
        lastTick = Date(); encoding = false; resetPicture()
        frames = 0; dropped = 0; receiverResponded = false
        framePacing = ProjectionFramePacing(at: ProcessInfo.processInfo.systemUptime, ceiling: frameRate.ceiling)
        targetFPS = 10; outgoingFPS = 0
        timestamp = 0; lastFrameSent = nil
        encoderNeedsRestart = false; fellBackToCompatibility = false
        pendingHeartbeats = []; packetizer = SmallScreenPacketizer()
        lastReply = .distantPast; lastHeartbeat = .distantPast
        isRunning = true; status = "正在连接车辆"
        connection.onVideoFeedback = { [weak self] data in self?.receive(data) }
        connection.startProjection()
        timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
    }
    func stop(_ reason: String = "已停止") {
        epoch = UUID(); timer?.invalidate(); timer = nil
        isRunning = false; receiverResponded = false; encoding = false
        encoder = nil; cachedDashboard = nil; connection.clearVideo(); connection.stopProjection(); status = reason
    }
    private func receive(_ data: Data) {
        guard isRunning, let feedback = SmallScreenPacketizer.feedback(data) else { return }
        if feedback.subtype == 5, let value = feedback.values.first, pendingHeartbeats.contains(value) {
            pendingHeartbeats.removeAll { $0 == value }; lastReply = Date(); receiverResponded = true
        } else if feedback.subtype == 1 || feedback.subtype == 2 || feedback.subtype == 3 {
            if encoderNeedsRestart { return }
            if !fellBackToCompatibility && targetFPS > 10 {
                fellBackToCompatibility = true
                encoderNeedsRestart = true
                framePacing.returnToCompatibility(at: ProcessInfo.processInfo.systemUptime)
                targetFPS = 10
                status = "仪表请求降速，正在恢复兼容帧率"
                return
            }
            // Receiver lost state; stop rather than continue a broken prediction chain.
            stop(feedback.subtype == 1 ? "仪表报告丢帧，请重新开始以恢复关键帧"
                                       : "仪表请求调整编码参数，已停止。请导出连接诊断以继续适配。")
        }
    }
    private func tick() {
        guard isRunning else { return }
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        // After iOS suspends the app, solicit a fresh acknowledgement instead of
        // timing out on the previous heartbeat or continuing an old GOP.
        if now.timeIntervalSince(lastTick) > 7, connection.phase == .active {
            epoch = UUID()
            encoding = false
            encoderNeedsRestart = true
            framePacing = ProjectionFramePacing(at: uptime, ceiling: fellBackToCompatibility ? 10 : frameRate.ceiling)
            receiverResponded = false
            pendingHeartbeats.removeAll()
            channelStarted = now
            lastHeartbeat = .distantPast
        }
        lastTick = now
        if connection.phase == .failed || connection.phase == .unavailable { stop(connection.status); return }
        if connection.phase == .idle && !connection.hasProjectionRequest { stop(connection.status); return }
        guard connection.phase == .active, connection.videoChannelReady else {
            let message = connection.phase == .active ? "未发现小屏视频通道" : connection.status
            if status != message { status = message }
            if channelStarted != nil {
                epoch = UUID()
                encoding = false
                encoderNeedsRestart = true
                packetizer = SmallScreenPacketizer()
                timestamp = 0
                lastFrameSent = nil
                framePacing = ProjectionFramePacing(at: uptime, ceiling: fellBackToCompatibility ? 10 : frameRate.ceiling)
                started = now
                channelStarted = nil
                receiverResponded = false
                pendingHeartbeats.removeAll()
                lastHeartbeat = .distantPast
            }
            if connection.phase == .active {
                if waitingForVideoChannelSince == nil { waitingForVideoChannelSince = now }
                if let since = waitingForVideoChannelSince, now.timeIntervalSince(since) > 40 {
                    stop("未发现小屏视频通道，已停止投屏")
                }
            } else {
                waitingForVideoChannelSince = nil
                if now.timeIntervalSince(started) > 40 && !connection.isPrioritizingProjection {
                    stop("连接或视频服务确认超时")
                }
            }
            return
        }
        waitingForVideoChannelSince = nil
        if channelStarted == nil { channelStarted = Date() }
        if Date().timeIntervalSince(lastHeartbeat) >= 1 {
            heartbeatIndex &+= 1; pendingHeartbeats.append(heartbeatIndex)
            pendingHeartbeats = Array(pendingHeartbeats.suffix(8))
            connection.queueControl(SmallScreenPacketizer.heartbeat(index: heartbeatIndex))
            lastHeartbeat = Date()
        }
        let deadline = receiverResponded ? lastReply : (channelStarted ?? started)
        guard Date().timeIntervalSince(deadline) < 8 else {
            if !connection.recoverPrioritizedProjection() { stop("仪表未确认小屏心跳，已停止发送；请导出诊断") }
            return
        }
        guard receiverResponded else {
            if status != "等待仪表心跳确认" { status = "等待仪表心跳确认" }
            return
        }
        if encoderNeedsRestart {
            guard !encoding, connection.videoQueueEmpty else { return }
            // Drain the previous frame before starting the new encoder with a keyframe.
            let ceiling = fellBackToCompatibility ? 10 : frameRate.ceiling
            encoder = NRMPEGEncoder(fps: Int32(ceiling), bitRate: outputQuality.bitRate)
            guard encoder != nil else { stop("MPEG-2 编码器初始化失败"); return }
            encoderNeedsRestart = false
        }
        let ready = !encoding && connection.videoReadyForNextFrame
        let due = framePacing.takeSlot(at: uptime, ready: ready)
        if targetFPS != framePacing.target { targetFPS = framePacing.target }
        if outgoingFPS != framePacing.outgoingFPS { outgoingFPS = framePacing.outgoingFPS }
        guard due else { return }
        guard ready, let encoder else { dropped += 1; return }
        if source == .dashboard {
            connection.pollDashboard(fields: Set([configuration.primary] + configuration.secondary), now: now)
        }
        guard let image = outputFrame(now: now) else {
            let message = source == .carPlay ? carPlayStatus : "请先准备投屏画面"
            if status != message { status = message }
            return
        }
        encoding = true; let generation = epoch
        queue.async { [weak self] in
            let begin = Date(); var keyframe = ObjCBool(false)
            do {
                let data = try encoder.encode(image, keyframe: &keyframe)
                let duration = Int(Date().timeIntervalSince(begin) * 1000)
                Task { @MainActor in
                    guard let self, self.epoch == generation, self.isRunning else { return }
                    self.encoding = false; self.encodeMilliseconds = duration
                    guard !data.isEmpty, !self.encoderNeedsRestart else { return }
                    let sentAt = ProcessInfo.processInfo.systemUptime
                    let delta = self.lastFrameSent.map { max(1, min(60_000, Int(((sentAt - $0) * 1_000).rounded()))) } ?? 100
                    self.timestamp &+= UInt32(delta)
                    self.lastFrameSent = sentAt
                    let packets = self.packetizer.packets(frame: data, timestamp: self.timestamp,
                        keyframe: keyframe.boolValue, mtu: self.connection.videoMTU)
                    guard !packets.isEmpty, self.connection.queueVideo(packets) else {
                        self.stop("视频分包或发送队列异常"); return
                    }
                    self.framePacing.sentFrame(milliseconds: duration)
                    self.frames += 1
                    if self.status != "正在发送 · 请以仪表实际画面为准" {
                        self.status = "正在发送 · 请以仪表实际画面为准"
                    }
                }
            } catch {
                Task { @MainActor in
                    guard let self, self.epoch == generation else { return }
                    self.stop(error.localizedDescription)
                }
            }
        }
    }
    var diagnostics: String {
        "NineBotPlay Pro \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-") / iOS \(UIDevice.current.systemVersion)\n" +
        "MZ MIX 2024 / dashboard 1.5.6 (user supplied)\n" +
        "session=\(status)\nBLE=\(connection.phase.rawValue)\n" +
        "MTU=\(connection.videoMTU) bytes=\(connection.videoBytesSent) frames=\(frames) skipped=\(dropped)\n" +
        "BLE target=\(targetFPS) FPS, submitted=\(String(format: "%.1f", outgoingFPS)) FPS\n" +
        "GATT=\(connection.discoveredVideoCharacteristics.joined(separator: "; "))\n" +
        connection.debugLogs.joined(separator: "\n")
    }
}

// Each encoder instance is confined to the serial encoding queue after initialization.
extension NRMPEGEncoder: @unchecked Sendable {}
