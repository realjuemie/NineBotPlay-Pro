import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct MusicSettingsView: View {
    @ObservedObject var music: MusicLibrary
    @ObservedObject var phone: PhoneMusicCapture
    @ObservedObject var systemAudio: SystemAudioLyrics
    @ObservedObject var session: ProjectionSession
    @AppStorage("music.systemAudioLanguage") private var systemAudioLanguage = "zh-CN"
    @Environment(\.dismiss) private var dismiss
    private enum ImportKind { case audio, lyrics }
    @State private var importKind = ImportKind.audio
    @State private var importing = false
    @State private var cover: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            Form {
                Section("播放来源") {
                    Picker("来源", selection: $phone.source) {
                        ForEach(MusicCaptureSource.allCases) { source in
                            if source != .systemAudio || SystemAudioLyrics.isAvailable {
                                Text(source.rawValue).tag(source)
                            }
                        }
                    }
                    switch phone.source {
                    case .local:
                        Text("显示在本 App 中播放的音频，支持 MP3、M4A 和同步 LRC。")
                    case .appleMusic:
                        if phone.authorization == .notDetermined {
                            Button("授权读取 Apple Music") { Task { await phone.requestAppleMusicAccess() } }
                        } else if phone.authorization != .authorized {
                            Text("请在 iPhone 设置中允许此 App 访问媒体与 Apple Music。")
                        }
                        Text("授权后跟随 Apple Music 切歌和进度。歌词显示取决于该曲目提供的数据。")
                    case .systemAudio:
                        Text("经系统共享许可获取其他 App 的音频，在本机听写。受保护的音频可能无法采集，演唱听写可能有误。")
                            .font(.footnote).foregroundStyle(.secondary)
                    case .carPlay:
                        Text("用本机 CarPlay 提供的曲目信息、歌词和封面。")
                    }
                    if phone.source == .appleMusic {
                        Toggle("联网匹配歌词与封面", isOn: $phone.usesOnlineLyrics)
                        Text("用曲名、歌手、专辑及时长向 LRCLIB 匹配歌词，并用 MusicBrainz 查找缺失的封面。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                CarPlayMusicSettings(phone: phone, session: session, connection: session.connection)
                if phone.source == .systemAudio {
                    systemAudioSection
                } else {
                    lyricsPreview
                    musicFiles
                }
                Section("投屏显示") {
                    Picker("布局", selection: $music.theme) {
                        ForEach(MusicTheme.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.navigationLink)
                }
            }
            .navigationTitle("音乐投屏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importKind == .audio ? [.audio] : [.item]) { result in
            guard case let .success(url) = result else { return }
            switch importKind {
            case .audio: Task { await music.importAudio(url) }
            case .lyrics:
                if phone.source == .local { music.importLyrics(url) }
                else { phone.importLyrics(url) }
            }
        }
        .task(id: cover) {
            if let cover, let data = try? await cover.loadTransferable(type: Data.self), !Task.isCancelled {
                music.importCover(data)
            }
        }
    }

    private var lyricsPreview: some View {
        let playing = phone.source == .local ? music.snapshot : phone.snapshot
        return Section("歌词预览") {
            Text(playing.current.isEmpty && !playing.suppressMissingContent ? "等待同步歌词" : playing.current)
                .font(playing.current.isEmpty ? .body : .title2.weight(.semibold))
                .foregroundStyle(playing.current.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
            if !playing.next.isEmpty { Text(playing.next).foregroundStyle(.secondary) }
        }
    }

    private var systemAudioSection: some View {
        Section("实时听写预览") {
            Text(systemAudio.status).font(.footnote).foregroundStyle(.secondary)
            if !systemAudio.line.isEmpty {
                Text(systemAudio.line).font(.title2.weight(.semibold)).textSelection(.enabled)
            }
            Picker("听写语言", selection: $systemAudioLanguage) {
                Text("普通话").tag("zh-CN")
                Text("粤语").tag("yue-HK")
                Text("英语").tag("en-US")
            }.disabled(systemAudio.active)
            if systemAudio.active {
                Button("停止系统音频听写", systemImage: "stop.circle", action: systemAudio.stop)
            } else {
                Button("开始系统音频听写", systemImage: "waveform") { systemAudio.start(language: systemAudioLanguage) }
            }
        }
    }

    private var musicFiles: some View {
        Section(phone.source == .local ? "音乐文件" : "当前曲目") {
            if phone.source == .local {
                Button("选择音频", systemImage: "music.note") { beginImport(.audio) }
                    .disabled(music.loading)
                PhotosPicker(selection: $cover, matching: .images) {
                    Label("更换专辑封面", systemImage: "photo")
                }.disabled(!music.snapshot.hasTrack || music.loading)
                if music.loading { ProgressView() }
                if !music.status.isEmpty { Text(music.status).font(.footnote).foregroundStyle(.secondary) }
            } else if phone.snapshot.hasTrack {
                Text(phone.snapshot.title).font(.headline)
                if !phone.lyricsStatus.isEmpty {
                    Text(phone.lyricsStatus).font(.footnote).foregroundStyle(.secondary)
                }
                if !phone.lyricsImportError.isEmpty {
                    Text(phone.lyricsImportError).font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("等待播放信息").foregroundStyle(.secondary)
            }
            if phone.source != .carPlay {
                Button("导入同步歌词（LRC）", systemImage: "text.alignleft") { beginImport(.lyrics) }
                    .disabled(phone.source == .local ? !music.snapshot.hasTrack || music.loading : !phone.snapshot.hasTrack)
            }
        }
    }

    private func beginImport(_ kind: ImportKind) {
        importKind = kind
        importing = true
    }
}

private struct CarPlayMusicSettings: View {
    @ObservedObject var phone: PhoneMusicCapture
    @ObservedObject var session: ProjectionSession
    @ObservedObject var connection: NinebotVehicleConnection
    @State private var coverPhoto: PhotosPickerItem?

    private var usesCarPlay: Bool { phone.source == .carPlay }
    private var isWatchingLyrics: Bool { usesCarPlay || session.showsCarPlayCaption }
    private var mayProject: Bool {
        usesCarPlay && session.isLocalCarPlayRunning && session.carPlayMusicEnabled &&
        session.hasCarPlayFrame && phone.snapshot.hasTrack &&
        (session.isRunning ? session.source != .music : connection.garage.selectedID != nil && connection.canScan)
    }

    private var offsetLabel: String {
        let offset = phone.carPlayLyricOffsetMs
        guard offset != 0 else { return "0 秒" }
        let seconds = (Double(abs(offset)) / 1000).formatted(.number.precision(.fractionLength(0...2)))
        return "\(offset > 0 ? "延后" : "提前") \(seconds) 秒"
    }

    @ViewBuilder var body: some View {
        Section("CarPlay 歌词") {
            Toggle("画面下方显示实时歌词", isOn: $session.showsCarPlayCaption)
            Toggle("自动匹配同步歌词", isOn: $phone.usesCarPlayOnlineLyrics)
            Toggle("歌名栏显示滚动歌词", isOn: $phone.carPlayTitleIsLyric)
            if phone.usesCarPlayOnlineLyrics {
                Text("根据曲名和歌手查找同步歌词，未匹配时可显示 CarPlay 发来的滚动歌词。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Stepper(value: $phone.carPlayLyricOffsetMs, in: -5000...5000, step: 250) {
                LabeledContent("歌词时间补偿", value: offsetLabel)
            }
            .accessibilityIdentifier("carPlayLyricOffset")
            if phone.carPlayLyricOffsetMs != 0 {
                Button("恢复歌词时间补偿为零") { phone.carPlayLyricOffsetMs = 0 }
            }
            Text("车机歌词比声音慢，就调「提前」；歌词先于声音，就调「延后」。播放器推来的单行歌词没有下一句时间，只能延后。")
                .font(.footnote).foregroundStyle(.secondary)
            if session.hasExternalCarPlaySource && session.showsCarPlayCaption {
                Text("外部 CarPlay 画面里的歌词由外部源绘制，不受这项补偿影响。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if isWatchingLyrics && session.canReconnectCarPlayForMusic {
                Button("重连以接收歌词", systemImage: "arrow.clockwise") {
                    session.reconnectLocalCarPlayForMusic(preferArtwork: usesCarPlay)
                }
            }
            if usesCarPlay {
                Button("投屏音乐歌词", systemImage: "quote.bubble") {
                    session.musicSnapshot = phone.carPlayProjectionSnapshot
                    session.source = .music
                    if !session.isRunning { session.start() }
                }
                .disabled(!mayProject)
                .accessibilityIdentifier("projectCarPlayLyrics")
            }
            if isWatchingLyrics, let guidance {
                Text(guidance).font(.footnote).foregroundStyle(.secondary)
            }
            if isWatchingLyrics && !phone.carPlaySyncStatus.isEmpty
                && (!usesCarPlay || phone.carPlaySyncStatus != phone.lyricsStatus) {
                Text(phone.carPlaySyncStatus).font(.footnote).foregroundStyle(.secondary)
            }
            if isWatchingLyrics, let status = session.carPlayMusicStatus {
                Text(status.message).font(.footnote).foregroundStyle(.secondary)
            }
            if isWatchingLyrics, let failure = session.carPlayMusicFailures.last {
                Text(failure).font(.footnote).foregroundStyle(.secondary)
            }
            if isWatchingLyrics, !session.carPlayMusicDiagnostics.isEmpty {
                ShareLink(item: session.carPlayMusicDiagnostics) {
                    Label("分享歌词诊断", systemImage: "square.and.arrow.up")
                }
            }
        }

        if usesCarPlay {
            Section("CarPlay 封面") {
                Toggle("联网补封面", isOn: $phone.usesOnlineArtwork)
                if phone.usesOnlineArtwork {
                    Text("优先使用匹配到的网易云曲目封面，缺少时查询 MusicBrainz 和 Cover Art Archive。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !phone.carPlayCoverStatus.isEmpty {
                    LabeledContent {
                        if let image = phone.snapshot.cover {
                            Image(uiImage: image).resizable().scaledToFill()
                                .frame(width: 40, height: 40).clipShape(.rect(cornerRadius: 5))
                        }
                    } label: {
                        Text(phone.carPlayCoverStatus).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if phone.carPlayCoverTrack != nil && phone.snapshot.cover == nil {
                    PhotosPicker(selection: $coverPhoto, matching: .images) {
                        Label("从相册补当前曲目封面", systemImage: "photo")
                    }
                }
            }
            .task(id: coverPhoto) {
                guard let item = coverPhoto, let track = phone.carPlayCoverTrack else { return }
                let data = try? await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled else { return }
                phone.setCarPlayCover(data, for: track)
                coverPhoto = nil
            }
        }
    }

    private var guidance: String? {
        guard !session.hasExternalCarPlaySource else { return nil }
        guard session.isLocalCarPlayRunning else { return "请到 CarPlay 页启动本机 CarPlay。" }
        guard session.carPlayMusicEnabled else { return "请重连本机 CarPlay，以接收歌词和封面。" }
        guard session.hasCarPlayFrame else { return "等待 CarPlay 出画后接收歌词。" }
        guard usesCarPlay else { return nil }
        guard phone.snapshot.hasTrack else { return "请播放一首歌，等待 CarPlay 发来曲目信息。" }
        if session.isRunning && session.source == .music { return "正在投屏音乐歌词。" }
        if !session.isRunning && connection.garage.selectedID == nil { return "请先在「连接车机」中选择已配对的仪表。" }
        if !session.isRunning && !connection.canScan { return "车机连接正在处理，请稍候。" }
        return nil
    }
}
