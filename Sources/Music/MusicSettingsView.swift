import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct MusicSettingsView: View {
    @ObservedObject var music: MusicLibrary
    @ObservedObject var phone: PhoneMusicCapture
    @ObservedObject var systemAudio: SystemAudioLyrics
    let carPlayMusicEnabled: Bool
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
                        CarPlayLyricOptions(phone: phone)
                        Text(carPlayMusicEnabled
                             ? "可在 CarPlay 页切换车机画面和歌词。"
                             : "先选择此来源，再启动本机 CarPlay。已启动的会话请重连以接收歌词和封面。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if phone.source == .appleMusic {
                        Toggle("联网匹配歌词与封面", isOn: $phone.usesOnlineLyrics)
                        Text("用曲名、歌手、专辑及时长向 LRCLIB 匹配歌词，并用 MusicBrainz 查找缺失的封面。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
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

struct CarPlayLyricOptions: View {
    @ObservedObject var phone: PhoneMusicCapture

    var body: some View {
        Toggle("自动匹配同步歌词", isOn: $phone.usesCarPlayOnlineLyrics)
        Toggle("歌名栏显示滚动歌词", isOn: $phone.carPlayTitleIsLyric)
        if phone.usesCarPlayOnlineLyrics {
            Text("根据 CarPlay 提供的曲目信息自动联网查找同步歌词。匹配成功后按播放进度显示当前句和下一句。滚动歌词模式下，未匹配时显示 CarPlay 发送的单行歌词。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
