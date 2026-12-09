import SwiftUI

let interfaceTint = Color(red: 0.16, green: 0.38, blue: 0.80)

@main struct NineRideApp: App {
    var body: some Scene { WindowGroup { HomeView().preferredColorScheme(.dark) } }
}

struct HomeView: View {
    @StateObject private var settings = DialSettings()
    @StateObject private var telemetry = RideTelemetry()
    @StateObject private var session = ProjectionSession()
    @StateObject private var music = MusicLibrary()
    @StateObject private var phoneMusic = PhoneMusicCapture()
    @StateObject private var systemAudio = SystemAudioLyrics()
    private var currentMusic: MusicSnapshot {
        switch phoneMusic.source {
        case .local: return music.snapshot
        case .systemAudio: return systemAudio.snapshot
        case .appleMusic, .carPlay: return phoneMusic.snapshot
        }
    }
    private var projectedMusic: MusicSnapshot {
        phoneMusic.source == .carPlay ? phoneMusic.carPlayProjectionSnapshot : currentMusic
    }
    @AppStorage("projection.quality") private var projectionQuality: ProjectionQuality = .compatible
    @AppStorage("projection.frameRate") private var projectionFrameRate: ProjectionFrameRate = .automatic
    @State private var showMusic = false
    @AppStorage("display.reservedTop") private var reservedTop = SmallDisplay.defaultReservedTop
    @AppStorage("display.backgroundRide") private var backgroundRide = true
    @State private var dockSelection: DockPage = .home
    @State private var showPhotoEditor = false
    @State private var demo = true
    @State private var demoSpeed = 36.0
    @State private var showEditor = false
    @State private var showInfo = false
    @State private var showReset = false
    @Environment(\.scenePhase) private var phase
    private var preview: DialSnapshot {
        if !demo { return telemetry.snapshot }
        var sample = DialSnapshot.sample; sample.speed = Int(demoSpeed); return sample
    }
    var body: some View {
        navigationTabs
        .tint(interfaceTint)
        .onAppear {
            session.configuration = settings.configuration
            session.reservedTop = reservedTop
            session.outputQuality = projectionQuality
            session.frameRate = projectionFrameRate
            session.musicTheme = music.theme
            session.musicSnapshot = projectedMusic
            phoneMusic.observeWhileSelected(session.source == .music || showMusic)
            if session.photoFrame == nil, let image = UIImage(contentsOfFile: photoURL.path) { session.photoFrame = image }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--export-themes") { exportThemes() }
            if ProcessInfo.processInfo.arguments.contains("--verify-white-controls") { settings.configuration.accent = .white }
            #endif
        }
        .onChange(of: settings.configuration) { _, config in
            session.configuration = config
            updateLocation()
        }
        .onReceive(music.$snapshot) { if phoneMusic.source == .local { session.musicSnapshot = $0 } }
        .onReceive(phoneMusic.$snapshot) {
            if phoneMusic.source == .appleMusic { session.musicSnapshot = $0 }
        }
        .onReceive(phoneMusic.$carPlayProjectionSnapshot) {
            if phoneMusic.source == .carPlay { session.musicSnapshot = $0 }
        }
        .onReceive(session.$carPlayMusic) { phoneMusic.receiveCarPlayMusic($0) }
        .onReceive(session.$showsCarPlayCaption) { phoneMusic.observeCarPlayCaption($0) }
        .onReceive(phoneMusic.$carPlayProjectionLyrics) { session.carPlaySyncedLyrics = $0 }
        .onChange(of: phoneMusic.source) { _, value in
            if value != .systemAudio { systemAudio.stop() }
            session.musicSnapshot = projectedMusic
        }
        .onChange(of: systemAudio.line) { _, _ in
            if phoneMusic.source == .systemAudio { session.musicSnapshot = systemAudio.snapshot }
        }
        .onChange(of: systemAudio.active) { _, _ in
            if phoneMusic.source == .systemAudio { session.musicSnapshot = systemAudio.snapshot }
        }
        .onChange(of: music.theme) { _, value in session.musicTheme = value }
        .onChange(of: projectionQuality) { _, value in session.outputQuality = value }
        .onChange(of: projectionFrameRate) { _, value in session.frameRate = value }
        .onChange(of: reservedTop) { _, value in session.reservedTop = value }
        .onChange(of: backgroundRide) { _, _ in updateLocation() }
        .onChange(of: session.source) { _, value in
            if value != .music { systemAudio.stop() }
            phoneMusic.observeWhileSelected(value == .music || showMusic)
            updateLocation()
        }
        .onChange(of: telemetry.recording) { _, _ in updateLocation() }
        .onReceive(telemetry.$snapshot) { session.snapshot = $0 }
        .onChange(of: session.isRunning) { _, running in
            if running { demo = false }
            updateLocation()
        }
        .onChange(of: demo) { _, _ in updateLocation() }
        .onChange(of: phase) { _, value in
            if value == .background || value == .active {
                if value == .active { phoneMusic.observeWhileSelected(session.source == .music || showMusic) }
                session.setBackground(value == .background)
                updateLocation()
            }
        }
        .sheet(isPresented: $showEditor) { DialEditor(settings: settings, snapshot: preview, reservedTop: reservedTop) }
        .sheet(isPresented: $showPhotoEditor) {
            PhotoCastView(reservedTop: reservedTop) { image in
                let area = CGRect(x: 0, y: reservedTop, width: 240, height: 320 - reservedTop)
                guard let crop = image.cgImage?.cropping(to: area) else { return }
                let cropped = UIImage(cgImage: crop)
                session.photoFrame = cropped
                if let data = cropped.jpegData(compressionQuality: 0.92) { try? data.write(to: photoURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
                session.source = .photo
            }
        }
        .onChange(of: showMusic) { _, visible in
            phoneMusic.observeWhileSelected(session.source == .music || visible)
        }
        .sheet(isPresented: $showMusic) {
            MusicSettingsView(music: music, phone: phoneMusic, systemAudio: systemAudio,
                              session: session)
        }
        .sheet(isPresented: $showInfo) { info }
        .alert("清零本次骑行？", isPresented: $showReset) {
            Button("取消", role: .cancel) {}
            Button("清零", role: .destructive) { telemetry.resetRide() }
        } message: { Text("将清除本次里程和累计时长，主题配置保留。") }
    }

    @ViewBuilder private var navigationTabs: some View {
        if #available(iOS 26.0, *) {
            // The system tab bar owns the pressed lens, refraction, and release.
            dockTabs(systemBar: .automatic)
                .tabBarMinimizeBehavior(.never)
        } else {
            VStack(spacing: 0) {
                dockTabs(systemBar: .hidden).clipped()
                SlidingDock(selection: dockSelection, accent: settings.configuration.accent.color, onSelect: openDock)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
                    .background(Color(red: 0.035, green: 0.045, blue: 0.065).ignoresSafeArea(edges: .bottom))
            }
        }
    }

    private func dockTabs(systemBar: Visibility) -> some View {
        TabView(selection: $dockSelection) {
            NavigationStack {
                dashboardHome
                    .toolbar(systemBar, for: .tabBar)
            }
            .tabItem { Label(DockPage.home.title, systemImage: DockPage.home.icon) }
            .tag(DockPage.home)

            NavigationStack {
                ConnectionView(connection: session.connection, session: session)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(systemBar, for: .tabBar)
            }
            .tabItem { Label(DockPage.connection.title, systemImage: DockPage.connection.icon) }
            .tag(DockPage.connection)

            NavigationStack {
                CarPlayCastView(session: session, phoneMusic: phoneMusic,
                                openConnection: { openDock(.connection) },
                                openMusicSettings: {
                                    openDock(.home)
                                    showMusic = true
                                })
                    .toolbar(systemBar, for: .tabBar)
            }
            .tabItem { Label(DockPage.carPlay.title, systemImage: DockPage.carPlay.icon) }
            .tag(DockPage.carPlay)
        }
    }

    private var dashboardHome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("小屏，也有自己的个性。").font(.title3.bold())
                        Text("MZ MIX 2024  ·  240 × 320").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { showInfo = true } label: { Image(systemName: "info.circle") }.accessibilityLabel("适配说明")
                }
                previewCard
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(DialTheme.allCases.count) 种构图，自由定义").font(.headline)
                        Text("横向滑动选择 · 每套单独保存内容").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(DialTheme.allCases) { theme in
                            Button { settings.choose(theme) } label: {
                                VStack(alignment: .leading, spacing: 9) {
                                    DialView(configuration: settings.savedConfiguration(for: theme), snapshot: .sample, reservedTop: reservedTop)
                                        .scaleEffect(0.5).frame(width: 120, height: 160).clipped().clipShape(RoundedRectangle(cornerRadius: 12))
                                        .accessibilityHidden(true)
                                    HStack(spacing: 3) {
                                        Text(theme.title).font(.caption.bold())
                                        if theme == settings.configuration.theme { Image(systemName: "checkmark.circle.fill").font(.caption) }
                                    }.foregroundStyle(theme == settings.configuration.theme ? settings.configuration.accent.color : .white)
                                }.padding(10).background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 18))
                                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(theme == settings.configuration.theme ? settings.configuration.accent.color : .clear, lineWidth: 1.5))
                            }.buttonStyle(.plain).accessibilityIdentifier("theme.\(theme.rawValue)")
                        }
                    }.padding(2)
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack { Text("本次骑行").font(.headline); Spacer(); Text(telemetry.recording ? "记录中" : "已暂停").font(.caption).foregroundStyle(.secondary) }
                    HStack {
                        Text(telemetry.snapshot.value(.trip, custom: "") + " km").font(.title2.bold()).monospacedDigit()
                        Spacer(); Text(telemetry.snapshot.value(.duration, custom: "")).font(.title2.bold()).monospacedDigit()
                    }
                    HStack {
                        Button(telemetry.recording ? "暂停记录" : "开始 / 继续记录") {
                            if telemetry.recording { telemetry.pauseRide() }
                            else { demo = false; telemetry.startRide() }
                        }.buttonStyle(.borderedProminent)
                        Spacer(); Button("清零", role: .destructive) { showReset = true }
                    }
                    Text("定位无效的路段不会估算里程。开启锁屏骑行后可在后台继续累计。").font(.caption).foregroundStyle(.secondary)
                }.padding(18).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 22))
                Text("独立开发 · 实验版 0.6.0").font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }.padding(20)
        }
        .background(Color(red: 0.035, green: 0.045, blue: 0.065))
        .navigationTitle("NineBotPlay Pro")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var photoURL: URL {
        URL.documentsDirectory.appending(path: "NineRideCastPhoto.jpg")
    }

    private func updateLocation() {
        let inputs = [settings.configuration.primary] + settings.configuration.secondary
        let usesGPS = session.source == .dashboard && inputs.contains { [.speed, .heading, .altitude].contains($0) }
        let keepRide = backgroundRide && (telemetry.recording || (session.isRunning && usesGPS))
        telemetry.setBackgroundLocation(keepRide)
        let needsLocation = keepRide || (phase != .background && (telemetry.recording || (!demo && usesGPS)))
        if needsLocation && !telemetry.enabled { telemetry.enable() }
        if !needsLocation && telemetry.enabled { telemetry.disable() }
    }

    private func openDock(_ page: DockPage) {
        dockSelection = page
    }

    private var previewCard: some View {
        VStack(spacing: 14) {
            HStack {
                Text(settings.configuration.theme.title).font(.headline)
                Spacer(); Text(session.source == .dashboard ? (demo ? "演示预览" : "实时数据") : session.source.rawValue).font(.caption).foregroundStyle(.secondary)
            }
            Picker("小屏来源", selection: $session.source) {
                Text("主题").tag(ProjectionSource.dashboard)
                Text("照片").tag(ProjectionSource.photo)
                Text("音乐").tag(ProjectionSource.music)
                if session.source == .carPlay || session.carPlayAvailable { Text("CarPlay").tag(ProjectionSource.carPlay) }
            }.pickerStyle(.segmented)
            if session.source == .dashboard {
                DialView(configuration: settings.configuration, snapshot: preview, reservedTop: reservedTop)
                    .clipShape(RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.15)))
                    .frame(maxWidth: .infinity).accessibilityIdentifier("dialPreview")
                Button { showEditor = true } label: {
                    PrimaryActionLabel(title: "自定义显示内容", icon: "slider.horizontal.3")
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("editContents")
                Toggle("演示模式", isOn: $demo).font(.subheadline)
                if demo {
                    VStack(spacing: 4) {
                        HStack {
                            Text("演示速度")
                            Spacer()
                            Text("\(Int(demoSpeed)) km/h").monospacedDigit()
                        }.font(.caption).foregroundStyle(.secondary)
                        Slider(value: $demoSpeed, in: 0...80, step: 1).accessibilityLabel("演示速度")
                    }
                }
                else { Text(telemetry.status).font(.caption).foregroundStyle(.secondary) }
            } else if session.source == .photo {
                if let photo = session.photoFrame {
                    Image(uiImage: SmallDisplay.compose(photo, reservedTop: reservedTop, fill: false))
                        .clipShape(.rect(cornerRadius: 14))
                }
                Button { showPhotoEditor = true } label: {
                    PrimaryActionLabel(title: "选图与裁切", icon: "crop")
                }.buttonStyle(.borderedProminent)
            } else if session.source == .music {
                MusicDial(theme: music.theme,
                          music: currentMusic.hasTrack || phoneMusic.source == .systemAudio || phoneMusic.source == .carPlay
                              ? currentMusic : .sample,
                          reservedTop: reservedTop, accent: settings.configuration.accent.color)
                    .clipShape(.rect(cornerRadius: 14))
                Button { showMusic = true } label: {
                    PrimaryActionLabel(title: "播放来源、封面与歌词", icon: "music.note")
                }.buttonStyle(.borderedProminent)
                 .accessibilityIdentifier("musicSettings")
                if phoneMusic.source == .systemAudio {
                    Text(systemAudio.status).font(.footnote).foregroundStyle(.secondary)
                    if systemAudio.active {
                        Button("停止系统音频听写", systemImage: "stop.circle", action: systemAudio.stop)
                    }
                } else if phoneMusic.source != .local {
                    Text(currentMusic.hasTrack ? phoneMusic.source.rawValue : "等待 " + phoneMusic.source.rawValue + " 播放")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if phoneMusic.source == .local && music.snapshot.hasTrack {
                    Slider(value: Binding(get: { Double(music.snapshot.second) }, set: { music.seek($0) }),
                           in: 0...Double(music.snapshot.duration))
                        .accessibilityLabel("音乐进度")
                    Button(music.snapshot.playing ? "暂停音乐" : "播放音乐",
                           systemImage: music.snapshot.playing ? "pause.fill" : "play.fill") { music.togglePlayback() }
                        .buttonStyle(.bordered)
                }
            } else {
                if session.hasCarPlayFrame {
                    CarPlayPhonePreview(frames: session.phoneFrames, reservedTop: reservedTop)
                        .aspectRatio(0.75, contentMode: .fit)
                        .frame(maxWidth: 265)
                        .clipShape(.rect(cornerRadius: 14))
                }
                Text(session.carPlayStatus).font(.footnote).foregroundStyle(.secondary)
            }
            Stepper("状态栏留白 · \(reservedTop) px", value: $reservedTop,
                    in: SmallDisplay.clearance, step: 2).font(.footnote)
            Toggle("锁屏继续骑行与 GPS", isOn: $backgroundRide).font(.footnote)
        }.padding(18).background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 26))
    }
    private var info: some View {
        NavigationStack {
            List {
                Section("你的设备") { Text("MZ MIX 2024 · 仪表 1.5.6"); Text("240 × 320 · 已收到实车配对和出画反馈") }
                Section("自由定义") { Text("\(DialTheme.allCases.count) 套不同布局，主内容任选，副内容最多 3 项。配置按主题保存，手机预览和投屏使用同一渲染器。"); Text("手机电量和车辆电量是不同的数据源。车辆电量、总线电压和电机功率通过蓝牙读取，无有效回复时显示 —。") }
                Section("当前限制") { Text("MZ MIX 2024 / 1.5.6 已有实车出画反馈。锁屏效果取决于系统和安装容器的后台能力。强制退出 App 会结束投屏。"); Text("LiveContainer 提示数据文件夹未创建时，请在应用设置的容器中创建数据文件夹并设为默认。") }
            }.navigationTitle("关于NineBotPlay Pro").toolbar { Button("完成") { showInfo = false } }
        }
    }
    #if DEBUG
    @MainActor private func exportThemes() {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ThemePreviews")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for theme in DialTheme.allCases {
                let renderer = ImageRenderer(content: DialView(configuration: .preset(theme), snapshot: .sample)); renderer.scale = 3
                guard let png = renderer.uiImage?.pngData() else { continue }
                try png.write(to: directory.appendingPathComponent(theme.rawValue + ".png"))
                var alternate = DialConfiguration.preset(theme); alternate.primary = .custom; alternate.customText = "骑行自由探索城市边界"; alternate.secondary = [.vehicleBattery, .voltage, .power]
                let stress = ImageRenderer(content: DialView(configuration: alternate, snapshot: DialSnapshot())); stress.scale = 3
                try stress.uiImage?.pngData()?.write(to: directory.appendingPathComponent(theme.rawValue + "-unknown.png"))
            }
            for theme in MusicTheme.allCases {
                let view = MusicDial(theme: theme, music: .sample, reservedTop: 34, accent: DialAccent.mint.color)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 3
                try renderer.uiImage?.pngData()?.write(to: directory.appendingPathComponent("music-" + theme.rawValue + ".png"))
            }
        } catch { print("Theme export failed: \(error)") }
    }
    #endif
}

struct DialEditor: View {
    @ObservedObject var settings: DialSettings
    let snapshot: DialSnapshot
    let reservedTop: Int
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack { Spacer(); DialView(configuration: settings.configuration, snapshot: snapshot, reservedTop: reservedTop).clipShape(RoundedRectangle(cornerRadius: 14)); Spacer() }
                        .listRowBackground(Color.clear).accessibilityHidden(true)
                }
                Section("主显示内容") {
                    Picker("主内容", selection: Binding(get: { settings.configuration.primary }, set: { settings.setPrimary($0) })) {
                        ForEach(DialField.allCases) { field in Text(field.title + (field.usesVehicleData ? " · 车辆" : "")).tag(field) }
                    }.pickerStyle(.navigationLink).accessibilityIdentifier("primaryPicker")
                    Text(settings.configuration.primary.source).font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(Array(settings.configuration.secondary.enumerated()), id: \.element) { index, field in
                        HStack {
                            Text("\(index + 1)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text(field.title).font(.subheadline)
                            Spacer()
                            Button { settings.move(field, by: -1) } label: { Image(systemName: "arrow.up") }.disabled(index == 0).accessibilityLabel("上移" + field.title)
                            Button { settings.move(field, by: 1) } label: { Image(systemName: "arrow.down") }.disabled(index == settings.configuration.secondary.count - 1).accessibilityLabel("下移" + field.title)
                            Button(role: .destructive) { settings.toggle(field) } label: { Image(systemName: "minus.circle") }.accessibilityLabel("移除" + field.title)
                        }.buttonStyle(.borderless)
                    }
                    if settings.configuration.secondary.isEmpty { Text("仅显示主内容").foregroundStyle(.secondary) }
                    Menu {
                        ForEach(DialField.allCases.filter { $0 != settings.configuration.primary && !settings.configuration.secondary.contains($0) }) { field in
                            Button(field.title + (field.usesVehicleData ? " · 车辆" : "")) { settings.toggle(field) }
                        }
                    } label: { Label("添加副信息", systemImage: "plus.circle") }
                        .disabled(settings.configuration.secondary.count >= 3).accessibilityIdentifier("addField")
                } header: { Text("副信息 · \(settings.configuration.secondary.count)/3") }
                footer: { Text("顺序决定画面上的位置。双区布局会突出第一项副信息；四宫格按顺序排布。") }
                Section("文字与色彩") {
                    if settings.configuration.primary == .custom || settings.configuration.secondary.contains(.custom) {
                        TextField("自定义文字", text: Binding(get: { settings.configuration.customText }, set: { settings.configuration.customText = String($0.replacingOccurrences(of: "\n", with: " ").prefix(12)) }))
                            .accessibilityIdentifier("customText")
                        Text("最多 12 个字符").font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("显示项目名称", isOn: $settings.configuration.showLabels)
                    Picker("强调色", selection: $settings.configuration.accent) { ForEach(DialAccent.allCases) { Text($0.title).tag($0) } }
                }
                Section {
                    Text("修改立即保存到当前主题，投屏时同步生效。灰色 — 表示数据不可用，不会填入演示值。").font(.caption).foregroundStyle(.secondary)
                    Button("恢复此主题默认配置", role: .destructive) { confirmReset = true }
                }
            }.navigationTitle("自定义显示").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { dismiss() }.accessibilityIdentifier("finishEditing") }
                .tint(interfaceTint)
                .confirmationDialog("恢复当前主题默认配置？", isPresented: $confirmReset, titleVisibility: .visible) {
                    Button("恢复默认", role: .destructive) { settings.reset() }
                }
        }
    }
}
