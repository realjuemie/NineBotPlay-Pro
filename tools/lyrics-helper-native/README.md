# iOS 内置 Lyrics-Helper

此版本在手机内运行，不启动 HTTP 服务，不使用桥接域名、不内置账号或证书。只有开启原有的 CarPlay「自动匹配同步歌词」、且网易云没有可用同步歌词时，才调用内置酷狗，以及由 Rust 静态库提供的 QQ 音乐、汽水音乐、AMLL。只接受核对过歌名、歌手、可用时长的逐行同步歌词；全部未匹配时保留原 CarPlay 滚动歌词。没有在 CarPlay 路径加入 LRCLIB。

macOS + Xcode，先安装 Rust 1.100.1，然后在项目根目录运行：

```sh
export RUSTUP_TOOLCHAIN=1.100.1
cargo test --locked --manifest-path tools/lyrics-helper-native/Cargo.toml
bash scripts/build-lyrics-native.sh iphoneos
bash scripts/build-ffmpeg.sh
bash scripts/build-ipa.sh
```

如果构建模拟器，先为对应 SDK 执行 `bash scripts/build-lyrics-native.sh iphonesimulator`。
GitHub Actions 只产生供重签的测试产物，不发布正式版。上游可能限制匿名客户端或所在网络。测试时先连 CarPlay，然后播《21克博物馆 (Full of Empty)》，再切歌确认不会串歌词。
