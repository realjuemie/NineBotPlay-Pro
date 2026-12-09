import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CryptoKit

struct CarPlayCastView: View {
    @ObservedObject var session: ProjectionSession
    @ObservedObject var phoneMusic: PhoneMusicCapture
    let openConnection: () -> Void
    let openMusicSettings: () -> Void
    @AppStorage("carPlay.ssid") private var ssid = ""
    @AppStorage("carPlay.openWiFi") private var openWiFi = false
    @AppStorage("carPlay.wifiChannel") private var channel = 36
    @AppStorage("carPlay.selectedWiFiPreset") private var selectedPresetID = ""
    @AppStorage("carWithin.address") private var address = ""
    @AppStorage("carWithin.trustedHTTPSOrigin") private var trustedHTTPSOrigin = ""
    @AppStorage("carWithin.trustedHTTPSRoot") private var trustedHTTPSRoot = Data()
    @AppStorage(CarPlayVehicleIcon.customKey) private var customVehicleIcon = Data()
    @AppStorage(CarPlayVehicleIcon.labelKey) private var vehicleIconLabel = CarPlayVehicleIcon.defaultLabel
    @StateObject private var wifiPresets = CarPlayWiFiPresets()
    @State private var presetName = ""
    @State private var showingSavePreset = false
    @State private var updatingPreset = false
    @State private var showingDeletePreset = false
    @State private var presetError: String?
    @State private var vehiclePhoto: PhotosPickerItem?
    @State private var vehiclePhotoError = ""
    @State private var password = ""
    @State private var importStatus = "尚未导入"
    @State private var hasIdentity = false
    @State private var importing = false
    @State private var identityImportNotice: String?
    @State private var showsIdentityImportNotice = false
    @State private var confirmRemoval = false
    @State private var selectedVehicleID: UUID?
    @State private var importingBrowserRoot = false
    @State private var confirmBrowserRoot = false
    @State private var pendingBrowserRoot: (origin: String, data: Data)?
    @State private var browserRootError = ""
    #if DEBUG
    @State private var completedTestTouches = 0
    private var isTestingTouch: Bool { ProcessInfo.processInfo.arguments.contains("--verify-carplay-touch") }
    private static let testFrames: CarPlayFrameStore = {
        let frames = CarPlayFrameStore()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 572)).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 480, height: 572))
        }
        frames.publish(image.cgImage)
        return frames
    }()
    #endif

    private var previewFrames: CarPlayFrameStore {
        #if DEBUG
        if isTestingTouch { return Self.testFrames }
        #endif
        return session.phoneFrames
    }

    private var hasPreview: Bool {
        #if DEBUG
        if isTestingTouch { return true }
        #endif
        return session.hasCarPlayFrame
    }

    private var wantsCarPlayLyrics: Bool { phoneMusic.source == .carPlay }
    private var externalEndpoint: CarWithinFeed.Endpoint? { CarWithinFeed.endpoint(address) }

    var body: some View {
        Form {
            Section {
                Label("启动本机 CarPlay 前，请让 iPhone 加入 Wi-Fi。", systemImage: "wifi")
                    .font(.subheadline)
                if session.isLocalCarPlayRunning {
                    Button("停止本机 CarPlay", systemImage: "stop.circle", role: .destructive) {
                        session.stopCarPlay()
                    }
                } else {
                    Button {
                        session.beginLocalCarPlay(ssid: ssid.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  password: openWiFi ? "" : password,
                                                  channel: UInt8(clamping: channel), vehicleIcon: customVehicleIcon,
                                                  vehicleIconLabel: vehicleIconLabel, receiveMusic: wantsCarPlayLyrics)
                    } label: {
                        PrimaryActionLabel(title: "启动本机 CarPlay", icon: "play.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(!hasIdentity || configuredNetwork == nil)
                    .accessibilityIdentifier("startLocalCarPlay")
                }
                Text(session.carPlayStatus).font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text("本机 CarPlay")
            }

            previewSection
            vehicleIconSection

            Section {
                Button("音乐与歌词设置", systemImage: "music.note", action: openMusicSettings)
                    .accessibilityIdentifier("openHomeMusicSettings")
            }
            wifiSection.disabled(session.isLocalCarPlayRunning)

            Section("配件认证") {
                if CarPlayIdentityVault.hasBundledIdentity {
                    Label(importStatus, systemImage: hasIdentity ? "checkmark.shield" : "exclamationmark.shield")
                        .font(.subheadline)
                } else {
                    Button(hasIdentity ? "更换认证文件" : "导入认证文件", systemImage: "lock.shield") {
                        identityImportNotice = nil
                        importing = true
                    }
                        .accessibilityIdentifier("importCarPlayIdentity")
                    Text(importStatus).font(.footnote).foregroundStyle(.secondary)
                    if hasIdentity {
                        Button("移除认证文件", role: .destructive) { confirmRemoval = true }
                    }
                }
            }.disabled(session.isLocalCarPlayRunning)

            Section {
                DisclosureGroup("接收外部画面") {
                    TextField("CarWithin 或 OpenXPlay 网页地址", text: $address)
                        .keyboardType(.URL).textContentType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("carWithinAddress")
                    Button("连接外部画面源", systemImage: "play.circle") {
                        let root = externalEndpoint?.httpsAuthority == trustedHTTPSOrigin ? trustedHTTPSRoot : nil
                        session.beginCarPlay(address, trustedRoot: root)
                    }.disabled(externalEndpoint == nil)
                    if session.hasExternalCarPlaySource {
                        Text(session.carPlayStatus).font(.footnote).foregroundStyle(.secondary)
                        if session.hasCarPlayFrame && !session.canSendCarPlayTouch {
                            Text("要在手机上触控，请使用外部源的网页接收地址。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button("断开外部画面源", role: .destructive) { session.stopCarPlay() }
                    } else if !address.isEmpty && externalEndpoint == nil {
                        Text("请粘贴 CarWithin 或 OpenXPlay 的网页地址，或输入 IP:端口。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let origin = externalEndpoint?.httpsAuthority { browserTrustRows(origin: origin) }
                }
            }
        }
        .navigationTitle("CarPlay").navigationBarTitleDisplayMode(.inline)
        .onReceive(session.connection.$garage) { selectedVehicleID = $0.selectedID }
        .alert("为此地址信任根证书？", isPresented: $confirmBrowserRoot, presenting: pendingBrowserRoot) { root in
            Button("信任并连接") {
                guard externalEndpoint?.httpsAuthority == root.origin else { return }
                trustedHTTPSRoot = root.data
                trustedHTTPSOrigin = root.origin
                session.beginCarPlay(address, trustedRoot: root.data)
            }
            Button("取消", role: .cancel) {}
        } message: { root in
            let fingerprint = SHA256.hash(data: root.data).map { String(format: "%02X", $0) }.joined(separator: ":")
            Text("仅用于 \(root.origin)。请与 CarWithin 日志里的根证书 SHA-256 核对。\n\n\(fingerprint)")
        }
        .onAppear {
            refreshIdentity()
            wifiPresets.reload()
            if password.isEmpty, let preset = selectedPreset, ssid == preset.ssid,
               openWiFi == preset.isOpen, channel == Int(preset.channel) {
                password = preset.password
            }
        }
        .alert("保存 Wi-Fi 预设", isPresented: $showingSavePreset) {
            TextField("预设名称", text: $presetName)
            Button("保存") { savePreset() }
            Button("取消", role: .cancel) {}
        }
        .alert("删除 Wi-Fi 预设？", isPresented: $showingDeletePreset) {
            Button("删除", role: .destructive, action: removePreset)
            Button("取消", role: .cancel) {}
        }
        .task(id: vehiclePhoto) {
            guard let vehiclePhoto else { return }
            let data = try? await vehiclePhoto.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            if let data, let icon = CarPlayVehicleIcon.icon(from: data) {
                customVehicleIcon = icon
                vehiclePhotoError = ""
            } else {
                vehiclePhotoError = "无法读取这张图片"
            }
            self.vehiclePhoto = nil
        }
        .sheet(isPresented: $importing, onDismiss: {
            if identityImportNotice == nil {
                identityImportNotice = "没有收到文件。请在「我的 iPhone」中一次选齐三个认证文件后重试。"
            }
            showsIdentityImportNotice = true
        }) {
            CarPlayIdentityDocumentPicker(
                onPick: { urls in
                    importIdentity(urls)
                    importing = false
                },
                onCancel: {
                    identityImportNotice = "未选择文件，现有认证没有改变。"
                    importing = false
                }
            )
            .interactiveDismissDisabled()
        }
        .alert("配件认证导入结果", isPresented: $showsIdentityImportNotice) {
            Button("好", role: .cancel) {}
        } message: {
            Text(identityImportNotice ?? "")
        }
        .confirmationDialog("移除本机配件认证？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                do { try CarPlayIdentityVault.remove(); refreshIdentity() }
                catch { importStatus = "无法删除本机认证记录" }
            }
        }
    }

    private func importIdentity(_ urls: [URL]) {
        do {
            try CarPlayIdentityVault.importFiles(urls)
            refreshIdentity()
            identityImportNotice = hasIdentity ? "导入成功，认证资料已保存在本机钥匙串。" : importStatus
        } catch let error as CarPlayIdentityVault.VaultError {
            importStatus = error.localizedDescription
            identityImportNotice = importStatus
        } catch {
            importStatus = "无法读取认证文件。请先将三个文件下载到「我的 iPhone」，再重新选择。"
            identityImportNotice = importStatus
        }
    }

    private func browserTrustRows(origin: String) -> some View {
        Group {
            Button("导入 CarWithin HTTPS 根证书", systemImage: "lock.shield") { importingBrowserRoot = true }
                .fileImporter(isPresented: $importingBrowserRoot, allowedContentTypes: [.item]) { result in
                    do {
                        let url = try result.get()
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        let file = try FileHandle(forReadingFrom: url)
                        defer { try? file.close() }
                        guard let bytes = try file.read(upToCount: 32 * 1024 + 1),
                              let certificate = CarWithinFeed.rootCertificateData(bytes) else {
                            browserRootError = "请选择 CarWithin 导出的根证书文件（.cer 或 .crt）。"
                            return
                        }
                        browserRootError = ""
                        pendingBrowserRoot = (origin, certificate)
                        confirmBrowserRoot = true
                    } catch {
                        browserRootError = "无法读取根证书文件。"
                    }
                }
            if origin == trustedHTTPSOrigin && !trustedHTTPSRoot.isEmpty {
                Button("移除此地址的证书信任", systemImage: "lock.slash") {
                    trustedHTTPSOrigin = ""
                    trustedHTTPSRoot = Data()
                    if session.hasExternalCarPlaySource { session.stopCarPlay() }
                }
            }
            if !browserRootError.isEmpty {
                Text(browserRootError).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var selectedPreset: CarPlayWiFiPreset? {
        wifiPresets.items.first { $0.id.uuidString == selectedPresetID }
    }

    private var configuredNetwork: AccessoryMessages.WiFi? {
        try? AccessoryMessages.WiFi(ssid: ssid.trimmingCharacters(in: .whitespacesAndNewlines),
                                    password: openWiFi ? "" : password, channel: UInt8(clamping: channel))
    }

    private var wifiSection: some View {
        Section("Wi-Fi 设置") {
            if !wifiPresets.items.isEmpty {
                Menu {
                    ForEach(wifiPresets.items) { preset in
                        Button {
                            applyPreset(preset)
                        } label: {
                            if preset.id == selectedPreset?.id { Label(preset.name, systemImage: "checkmark") }
                            else { Text(preset.name) }
                        }
                    }
                } label: {
                    LabeledContent("Wi-Fi 预设", value: selectedPreset?.name ?? "快速选取")
                }.accessibilityIdentifier("selectWiFiPreset")
            }
            TextField("当前 Wi-Fi 名称", text: $ssid)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("carPlayWiFiName")
            Toggle("开放网络（无密码）", isOn: $openWiFi)
            if !openWiFi {
                SecureField("Wi-Fi 密码", text: $password)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            DisclosureGroup("高级设置") {
                Stepper("兼容信道 · \(channel)", value: $channel, in: 1...196)
            }
            Menu("保存与管理预设", systemImage: "bookmark") {
                Button("存为新预设", systemImage: "plus") { showPresetEditor(update: false) }
                    .disabled(configuredNetwork == nil)
                if selectedPreset != nil {
                    Button("更新所选预设", systemImage: "pencil") { showPresetEditor(update: true) }
                        .disabled(configuredNetwork == nil)
                    Button("删除所选预设", systemImage: "trash", role: .destructive) { showingDeletePreset = true }
                }
            }
            if let error = presetError ?? wifiPresets.error {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func applyPreset(_ preset: CarPlayWiFiPreset) {
        selectedPresetID = preset.id.uuidString
        ssid = preset.ssid
        password = preset.password
        openWiFi = preset.isOpen
        channel = Int(preset.channel)
        presetError = nil
    }

    private func showPresetEditor(update: Bool) {
        updatingPreset = update
        presetName = update ? (selectedPreset?.name ?? ssid) : ssid
        showingSavePreset = true
    }

    private func savePreset() {
        guard let configuredNetwork else { return }
        do {
            let preset = try wifiPresets.save(id: updatingPreset ? selectedPreset?.id : nil, name: presetName,
                                             ssid: configuredNetwork.ssid, password: configuredNetwork.password,
                                             channel: configuredNetwork.channel)
            applyPreset(preset)
        } catch { presetError = error.localizedDescription }
    }

    private func removePreset() {
        guard let selectedPreset else { return }
        do {
            try wifiPresets.remove(selectedPreset.id)
            selectedPresetID = ""
            presetError = nil
        } catch { presetError = error.localizedDescription }
    }

    private var vehicleIconSection: some View {
        Section("CarPlay 车标") {
            HStack(spacing: 12) {
                if let png = CarPlayVehicleIcon.validated(customVehicleIcon) ?? CarPlayVehicleIcon.preset,
                   let image = UIImage(data: png) {
                    Image(uiImage: image).resizable().frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                }
                Text(CarPlayVehicleIcon.normalizedLabel(vehicleIconLabel))
            }
            TextField("车标文字", text: $vehicleIconLabel)
                .textInputAutocapitalization(.never)
                .onChange(of: vehicleIconLabel) { _, value in
                    if value.count > 12 { vehicleIconLabel = String(value.prefix(12)) }
                }
            PhotosPicker(selection: $vehiclePhoto, matching: .images) {
                Label("从相册选择车标", systemImage: "photo")
            }.accessibilityIdentifier("pickCarPlayIcon")
            if !customVehicleIcon.isEmpty || vehicleIconLabel != CarPlayVehicleIcon.defaultLabel {
                Button("恢复默认车标") {
                    customVehicleIcon = Data()
                    vehicleIconLabel = CarPlayVehicleIcon.defaultLabel
                    vehiclePhotoError = ""
                }
            }
            if !vehiclePhotoError.isEmpty { Text(vehiclePhotoError).foregroundStyle(.secondary) }
            Text("车标图片和文字显示在 CarPlay 主屏幕，重新连接后生效。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var touchHandler: ((Double, Double, Bool) -> Void)? {
        #if DEBUG
        if isTestingTouch { return { _, _, down in if !down { completedTestTouches += 1 } } }
        #endif
        guard session.canSendCarPlayTouch else { return nil }
        return { x, y, down in session.sendCarPlayTouch(x: x, y: y, down: down) }
    }

    private var previewSection: some View {
        Section("2.4 英寸预览") {
            if hasPreview {
                CarPlayPhonePreview(frames: previewFrames, reservedTop: session.reservedTop, caption: session.carPlayCaption,
                                    onTouch: touchHandler)
                    .aspectRatio(0.75, contentMode: .fit)
                    .frame(maxWidth: 320)
                    .clipShape(.rect(cornerRadius: 12))
                    .frame(maxWidth: .infinity)
                #if DEBUG
                if isTestingTouch {
                    Text(String(completedTestTouches)).accessibilityIdentifier("carPlayTouchCount")
                }
                #endif
            } else {
                Text("等待画面").foregroundStyle(.secondary)
            }
            if session.hasCarPlayFrame {
                if session.source != .carPlay || !session.isRunning {
                    Button {
                        session.source = .carPlay
                        if !session.isRunning { session.start() }
                    } label: {
                        PrimaryActionLabel(title: session.isRunning ? "切回 CarPlay 画面" : "一键投屏到车机",
                                           icon: "play.rectangle.fill")
                    }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    .disabled(!session.isRunning && selectedVehicleID == nil)
                }
                if session.isRunning { Button("查看车机连接", action: openConnection) }
            } else {
                Button("前往连接车机", action: openConnection)
            }
            Text("仪表顶部保留 \(session.reservedTop) px。画面按比例排在状态区下方，输出仍为 240 × 320。本机预览可触控。").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func refreshIdentity() {
        do {
            _ = try CarPlayIdentityVault.load()
            hasIdentity = true
            importStatus = CarPlayIdentityVault.hasBundledIdentity
                ? "已内置配件认证，可直接使用"
                : "已校验证书与私钥，保存在本机钥匙串"
        } catch let error as CarPlayIdentityVault.VaultError {
            hasIdentity = false
            importStatus = error.localizedDescription
        } catch {
            hasIdentity = false
            importStatus = "无法读取本机认证记录"
        }
    }
}
