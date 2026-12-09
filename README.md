# NineBotPlay Pro 0.6.15 · 实验版

目标：九号 MZ MIX 2024 / 2.4 英寸仪表 1.5.6。原生 SwiftUI。用户已在该车型上确认配对和出画。新增路径仍需分别实车复测。

## 实现范围
- 底部三格悬浮 Dock（首页、连接车机、CarPlay），iOS 26+ 使用系统原生标签栏和液态玻璃透镜。按住选中项可拖到另一格，旧系统使用材质回退。
- 八套独立构图的 240×320 表盘：能量环、斜切赛道、HUD、双区、矩阵、翻页、指针、终端。
- 主内容任选，副信息最多 3 项，可增删、排序；每个主题独立保存内容、强调色、自定义文字和标签设置。
- 手机 GPS 速度、方向、海拔、时间、手机电量；前台骑行里程与时长可开始、暂停、清零。
- CoreBluetooth 扫描，识别支持的广播，车主按 P 键确认本机配对。
- 本机 Keychain 保存密钥、会话认证、指令白名单、超时和断线恢复。
- 发现独立视频服务、MPEG-2 软件编码、实验性 RTP 分包、RTCP 心跳、无响应写入流控。
- 只有导航通道确认且收到匹配心跳回复后才尝试发送画面。发送状态不等于仪表已显示。
- 连接诊断导出、内置应用图标、明确权限说明。

- 显示区域从第 34 像素行开始，可在首页把顶部留白调到 64 px。高对比色参考官方 2.4 寸资源，底色纯黑。
- 首页切换“照片”可从相册选图、缩放、拖动裁切。最近一次裁切保存在本机。
- 在已认证的投屏会话中，所选的车辆电量、总线电压、电机功率走固定的 2 字节只读查询。未应答或过期显示 —。
- 开启“锁屏继续骑行与 GPS”后，使用 GPS 字段或记录行程时走 iOS 后台定位。已建立的蓝牙会话在切到后台时不会由 App 主动结束。纯照片与不需要定位的主题受蓝牙后台调度限制，LiveContainer 的行为仍需验证。
- Dock 的 CarPlay 页可直接启动本机接收，不必另外运行 CarWithin。通用包可从文件 App 一次选齐 certificate.p7b、leaf.cer、private.x963，认证文件校验后保存在手机钥匙串。私人包可在本机打包时内置认证文件，不需导入。启动前连接 Wi-Fi 并填写该网络信息。源码、CI 和通用安装包不包含认证文件。
- 本机 CarPlay 使用纵向接收画布，在状态栏留白下方按比例缩放到 240×320。可从手机预览触控，音频由 iPhone 处理。外部 CarWithin 画面仍可手动接入。本机启动需要 iOS 和签名环境提供配件传输能力，模拟器不支持系统级 CarPlay 握手。
- 本机 CarPlay 预览从画面内开始的拖动只控制 CarPlay。可从画面外滚动页面。CarPlay 页的「车标」支持相册图片和默认九号电摩图标。图标会在重新连接后应用到 CarPlay 主屏幕。
- 手机界面的控件使用独立的高对比系统控件色。小屏主题强调色只用于表盘与主题外观。

固件要求改变码率或报告丢帧时会停止并保留诊断，尚无完整自适应策略。广播 v2/v3 允许尝试本地认证。

- 手机 CarPlay 预览直接取解码帧，申请高达 60 FPS 的源画面，并用独立屏幕刷新驱动显示。仪表从 10 帧起步，链路稳定时逐级提高至 20 帧/秒目标。蓝牙繁忙时会降速，仪表反馈异常时尝试回到 10 帧并发送新关键帧。连接页可选固定 10 帧，传输详情显示发送队列的实测帧率；实际仪表刷新待实车验证。
- 「连接车机 → 仪表画质」可选择兼容或高清。高清提高视频码率，若仪表或蓝牙带宽不足可切回兼容；两档均输出 240×320，并保留顶部安全区。
- 首页「音乐」内置逐句歌词、封面电台、双行字幕三套布局。支持本地音频、封面和同步 LRC，并可在「播放来源、封面与歌词」中切换到手机正在播放。

## Wi-Fi 预设与车标

在 CarPlay 页填写 Wi-Fi 名称、密码和信道后，通过「保存与管理预设」存为预设。下次可在「Wi-Fi 预设」直接切换，也可以更新或删除所选预设。预设保存在此设备钥匙串，切换预设会填入设置，iPhone 仍要加入所选的网络。

「CarPlay 车标」可独立修改图案和下方文字。文字最长 12 个字符，重新连接后应用。

## 手机正在播放

在 CarPlay 页的「音乐歌词」区点「启用 CarPlay 歌词」，然后启动本机 CarPlay。已有会话可点「重新连接以接收歌词」。收到曲目信息后，点「投屏音乐歌词」即可切换仪表内容。本机 CarPlay 会话在切换画面与歌词时继续运行。

如果带封面的会话在出画前失败，App 会尝试只接收歌词，再尝试纯画面。启动失败原因和音乐订阅状态显示在「音乐歌词」区，可点「分享歌词诊断」导出。

- **封面** · 优先使用 CarPlay 提供的封面，也可从相册补当前曲目的封面。在「音乐歌词」区开启「联网补封面」后，优先使用匹配到的网易云曲目封面，缺少时查询 [MusicBrainz](https://musicbrainz.org/doc/MusicBrainz_API/Search) 和 [Cover Art Archive](https://musicbrainz.org/doc/Cover_Art_Archive/API)。
- **切换应用** · 系统允许时，本机 CarPlay 在短暂切后台期间继续接收。若会话中断，回到 App 后会在同一个 Wi-Fi 地址上尝试恢复，并恢复之前的投屏内容。持续在后台运行依赖 iOS 的调度。

- **CarPlay 歌词（实验）** · 「歌名栏显示滚动歌词」打开时，将播放器提供的完整曲目名称交给网易云搜索，支持「歌手/歌名」和「歌名/歌手」两种顺序。匹配后用同一条记录的歌名、歌手、歌词和封面。普通曲目信息按歌名和歌手字段读取，滚动歌词从动态变化的歌名字段读取。封面和各播放器的字段更新需真机验证。
- **自动匹配同步歌词** · 在 CarPlay 页「音乐歌词」中开启「自动匹配同步歌词」，App 会向网易云请求整首带时间戳的 LRC，并按本机 CarPlay 播放进度显示当前句和下一句。搜索兼容繁简字形、括号及 Spotify 的横线版本标注。开启滚动歌词模式时，匹配不到或还没收到播放进度，就显示 CarPlay 发来的单行歌词。[网易云 API](https://ncmapi.bixygames.com/)
- **系统音频听写（iOS 27，实验）** · 选择「系统音频听写」并启动，在系统弹窗允许全屏共享后，在播放器播放并返回本 App 查看听写预览。音频仅在本机处理，不保存屏幕或音频。受保护的音频可能无法获取，结果是语音模型对演唱内容的估计，可能和原歌词不同。在模拟器和 LiveContainer 中的系统共享能力仍受环境限制。[Apple ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios) · [Apple 本机听写](https://developer.apple.com/documentation/speech/dictationtranscriber)
- **Apple Music** · 选择此来源并完成一次媒体资料授权，随后直接在音乐 App 播放。仪表跟随曲名、歌手、可用的封面和进度。歌曲资料提供的歌词可以显示；只有带时间戳的 LRC 才随进度滚动。参考 [Apple 的系统音乐播放器文档](https://developer.apple.com/documentation/mediaplayer/mpmusicplayercontroller/systemmusicplayer)。
- **本地音频** · 可选本地音频和封面，也可为歌曲导入 LRC。

在 Apple Music 来源下，「联网匹配歌词与封面」用曲名、歌手、专辑和时长向 LRCLIB 查询歌词，缺少封面时用相同的曲目信息查询 MusicBrainz 和 Cover Art Archive。完成系统媒体资料授权即可使用，无需 Apple 开发者账号。匹配不到时对应区域留空。手动导入的 LRC 优先显示。[LRCLIB 接口](https://lrclib.net/docs)

「画面下方显示实时歌词」是本机 CarPlay 的可选开关，默认关闭。可在「2.4 英寸预览」开启，歌词叠在画面内，保持视频显示区域。外部 CarWithin 和 [OpenXPlay](https://github.com/OpenXPlay/OpenXPlay-Stream) 的网页接收地址支持手机预览触控。

连接页默认开启「蓝牙投屏优先」。投屏时遇到临时断线或小屏心跳中断，App 会按间隔用已保存的配对恢复。点「停止投屏并释放蓝牙」即可主动让出连接。关闭优先模式后，仪表短时间反复断开时会自动释放蓝牙。

九号出行 6.10.14 的静态分析确认原厂 App 有仪表「多媒体蓝牙」配对与状态处理组件。包内的 `songLyric` 字段属于微信分享对象。原厂仪表可通过自己的多媒体蓝牙链路显示播放信息。当前尚未确认这条车机链路会把歌词回传给投屏 App。[九号官方资料](https://www.segway.com/content/dam/segway-ninebot/cn/zh_cn/explore/esg/九号有限公司2024年可持续发展报告.pdf#page=41)


## 户外使用 CarPlay

iPhone 仍需要加入一个 Wi-Fi 局域网来启动本机 CarPlay。Wi-Fi 可以由便携路由器或第二台设备的热点提供。蜂窝数据承载地图和音乐的联网请求，与建立 CarPlay 会话是两个环节。

查阅了 [Apple 的无线 CarPlay 连接说明](https://support.apple.com/en-euro/guide/iphone/iph6860e6b53/27/ios/27)、[CarWithin 的同机热点实验](https://github.com/xmz28/CarWithin/pull/57) 和 [OpenXPlay 的直连与中继方案](https://openxplay.org/en/how-it-works)。现有资料没有证实同一台 iPhone 在关闭 Wi-Fi、无外部设备时能仅凭蜂窝数据稳定启动 CarPlay。OpenXPlay 的直连需要车机支持相应的 Wi-Fi 方案，中继则使用另一台设备。

**0.6.15**：改进双语歌名和 CarPlay 滚动歌词匹配；配件认证导入会显示成功或失败原因。

## LiveContainer 安装
导入 dist/NineBotPlay-Pro-0.6.15-resign.ipa，允许容器完成应用重签名。包内自带 ad-hoc 签名用于结构校验，不是 Apple 安装证书。

若显示“数据文件夹未创建”：长按应用 → 设置 → 容器 → 创建数据文件夹 → 输入名称 → 设置为默认容器 → 再启动。这一步由 LiveContainer 管理，无法靠 App 在启动前自行创建。不要直接删除其他已有容器数据。

官方容器说明：https://livecontainer.github.io/zh-CN/docs/guides/containers-and-external-data

首次启动不自动请求蓝牙或定位权限；扫描和启用 GPS 时才请求。LiveContainer 实际的蓝牙权限/钥匙串隔离仍需真机验证。直接通过 SideStore 安装本 App 是另一种运行路径，不等同于 LiveContainer。

## 首次连接
1. 停车、打开车辆电源，断开官方 App 占用的连接。
2. 首页底部 Dock“连接车机”→ 扫描 → 选择车辆。
3. 点击“建立本机配对”，等待提示“车机已就绪”后短按 P 键。
4. 配对保存成功后，在连接车机页顶部点“一键开始投屏”。
5. 未出画时先导出诊断；不要以手机显示发送字节判定仪表兼容。

## 构建与验证
GitHub Actions 默认使用官方 FFmpeg n7.1.1 构建 arm64 真机 IPA 并上传对应源码。需要模拟器验证时，在手动运行工作流时开启 `run_simulator_tests`。开启 `capture_dock_video` 会运行模拟器测试并录制交互。

本地 macOS 安装 Xcode 27 和 XcodeGen 后，执行 `scripts/build-ffmpeg.sh` 和 `scripts/build-ipa.sh` 构建 IPA。模拟器测试可另行运行 `scripts/test-simulator.sh`。

产物含可重新签名 IPA、源码、FFmpeg 源码和用于重新链接的目标文件。应用使用 AGPL-3.0；依赖说明见 THIRD_PARTY_NOTICES.md。官方 IPA、反汇编、密钥和用户车辆日志均不上传 GitHub。


## 参考项目

- [CarWithin](https://github.com/xmz28/CarWithin) 提供了车辆连接与同机 CarPlay 接收的上游实现。
- CarPlay 曲目信息和封面传输字段参考 [xcertplay](https://github.com/shilapi/xcertplay) 和 [Redline Digital Dash](https://dashboard-docs.redline-labs.com/design/carplay-port.html)。
- [PlayPort](https://github.com/youcci/playport) 是部分 CarPlay 协议实现的上游，保留相应 GPL 通知。
- [NinebotPlay](https://github.com/yanjie233/NinebotPlay) 用于仪表寄存器和兼容性研究。
- [FFmpeg](https://github.com/FFmpeg/FFmpeg) 提供视频编解码，[BigInt](https://github.com/attaswift/BigInt) 提供协议需要的大整数运算。

项目整合发行采用 AGPL-3.0，第三方组件沿用各自的许可证。公开发行包不含配件认证文件。

### CarPlay 同步歌词备用源（开发）
网易云漏配时，由 iPhone 直接搜索酷狗、QQ 音乐、汽水音乐及 AMLL；
无需服务器和前端设置。见[内置库构建说明](tools/lyrics-helper-native/README.md)。
