import SwiftUI

struct MusicDial: View {
    let theme: MusicTheme
    let music: MusicSnapshot
    let reservedTop: Int
    let accent: Color

    var body: some View {
        VStack(spacing: 0) {
            Color.black.frame(height: CGFloat(reservedTop))
            GeometryReader { geometry in
                VStack(alignment: .leading, spacing: 8) {
                    switch theme {
                    case .lyrics:
                        trackRow(coverSize: 62)
                        Spacer(minLength: 0)
                        words(size: 29, alignment: .leading)
                        Spacer(minLength: 0)
                    case .album:
                        HStack(alignment: .center, spacing: 12) {
                            artwork(reservedTop > 48 ? 74 : 86)
                            metadata(size: 18)
                        }
                        Rectangle().fill(accent).frame(height: 2)
                        Spacer(minLength: 0)
                        words(size: 24, alignment: .leading)
                        Spacer(minLength: 0)
                    case .subtitle:
                        trackRow(coverSize: 50)
                        Spacer(minLength: 0)
                        words(size: 27, alignment: .center)
                            .padding(.vertical, 10).padding(.horizontal, 6)
                            .background(Color(white: 0.12), in: .rect(cornerRadius: 8))
                        Spacer(minLength: 0)
                    }
                    progress
                }
                .padding(10)
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .frame(width: 240, height: 320)
        .foregroundStyle(.white)
        .background(.black)
        .clipped()
        .environment(\.colorScheme, .dark)
    }

    private func trackRow(coverSize: CGFloat) -> some View {
        HStack(spacing: 10) {
            artwork(coverSize)
            metadata(size: 18)
        }
    }

    private func metadata(size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(music.title.isEmpty ? "本地音乐" : music.title)
                .font(.system(size: size, weight: .black)).lineLimit(2)
            if !music.artist.isEmpty {
                Text(music.artist).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(white: 0.88)).lineLimit(1)
            }
            if music.demo || !music.origin.isEmpty {
                Text(music.demo ? "演示" : music.origin)
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(accent).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func artwork(_ size: CGFloat) -> some View {
        ZStack {
            if let cover = music.cover {
                Image(uiImage: cover).resizable().scaledToFill()
            } else if !music.suppressMissingContent {
                Rectangle().fill(Color(white: 0.16))
                Image(systemName: "music.note").font(.system(size: size * 0.46, weight: .bold)).foregroundStyle(accent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: 8))
    }

    private func words(size: CGFloat, alignment: TextAlignment) -> some View {
        VStack(alignment: alignment == .center ? .center : .leading, spacing: 8) {
            Text(music.current.isEmpty && !music.suppressMissingContent ? (music.next.isEmpty ? "暂无同步歌词" : "等待歌词") : music.current)
                .font(.system(size: size, weight: .heavy))
                .minimumScaleFactor(0.72)
                .lineLimit(3)
                .layoutPriority(1)
            if !music.next.isEmpty {
                Text(String(music.next.prefix(24)))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color(white: 0.82))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
        }
        .multilineTextAlignment(alignment)
        .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
    }

    private var progress: some View {
        VStack(spacing: 5) {
            GeometryReader { geometry in
                let fraction = music.duration > 0 ? min(1, max(0, Double(music.second) / Double(music.duration))) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(accent).frame(width: geometry.size.width * fraction)
                }
            }.frame(height: 4)
            HStack {
                Image(systemName: music.playing ? "play.fill" : "pause.fill").foregroundStyle(accent)
                Text(time(music.second))
                Spacer()
                if music.duration > 0 { Text(time(music.duration)) }
            }.font(.system(size: 13, weight: .bold, design: .monospaced))
        }
    }

    private func time(_ value: Int) -> String { String(format: "%d:%02d", value / 60, value % 60) }
}
