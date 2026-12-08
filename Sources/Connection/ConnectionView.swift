import SwiftUI

struct ConnectionView: View {
    @ObservedObject var connection: NinebotVehicleConnection
    @ObservedObject var session: ProjectionSession
    @AppStorage("projection.quality") private var quality: ProjectionQuality = .compatible
    @AppStorage("projection.frameRate") private var frameRate: ProjectionFrameRate = .automatic
    @State private var pairingConfirm = false
    @State private var forgetID: UUID?
    var body: some View {
        List {
            projectionControls
            Section {
                Label(connection.status, systemImage: "antenna.radiowaves.left.and.right")
                if connection.readyForButtonPress { Text("现在短按车辆 P 键").font(.title3.bold()).foregroundStyle(.mint) }
                if connection.canBeginPairing { Button("建立本机配对") { pairingConfirm = true } }
                if connection.isPairing { Button("取消连接", role: .cancel) { connection.cancelPairing(); connection.stopScan() } }
            } header: { Text("连接状态") }
            Section("我的车辆") {
                if connection.garage.vehicles.isEmpty { Text("首次使用请扫描并配对车辆").foregroundStyle(.secondary) }
                ForEach(connection.garage.vehicles) { vehicle in
                    HStack {
                        Button { connection.selectVehicle(vehicle.id) } label: {
                            Label(vehicle.name, systemImage: connection.garage.selectedID == vehicle.id ? "checkmark.circle.fill" : "circle")
                        }.disabled(!connection.canChooseVehicle)
                        Spacer()
                        Button(role: .destructive) { forgetID = vehicle.id } label: { Image(systemName: "trash") }.disabled(!connection.canChooseVehicle)
                    }
                }
            }
            Section("附近车辆") {
                Button(connection.isScanning ? "停止扫描" : "扫描九号车辆") {
                    if connection.isScanning { connection.stopScan() } else { connection.startScan() }
                }.disabled(!connection.canScan && !connection.isScanning).accessibilityIdentifier("scanVehicles")
                ForEach(connection.devices) { device in
                    Button { connection.connectForPairing(device) } label: {
                        VStack(alignment: .leading, spacing: 5) { Text(device.name); Text(device.detail).font(.caption).foregroundStyle(.secondary) }
                    }.disabled(!device.isConnectable || !connection.canScan)
                }
                Text("打开车辆电源，靠近车辆。官方 App 若占用连接，请先断开。只在提示车机已就绪后按 P 键。").font(.footnote).foregroundStyle(.secondary)
            }
            Section("诊断") {
                ShareLink(item: session.diagnostics) { Label("导出连接诊断", systemImage: "square.and.arrow.up") }
                if connection.canClearStaleKey { Button("清除未完成配对记录", role: .destructive) { connection.clearStaleKey() } }
                Text("诊断包含车辆广播名称和服务信息，不包含配对密钥。连接失败后先导出，便于继续适配。").font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("连接车辆")
            .confirmationDialog("建立本机配对", isPresented: $pairingConfirm, titleVisibility: .visible) {
                Button("请求配对") { connection.beginPairing() }
            } message: { Text("会向当前车辆申请本机蓝牙密钥，并由你在车辆上按 P 键确认。") }
            .alert("删除本机配对记录？", isPresented: Binding(get: { forgetID != nil }, set: { if !$0 { forgetID = nil } })) {
                Button("取消", role: .cancel) { forgetID = nil }
                Button("删除", role: .destructive) { if let id = forgetID { connection.forgetVehicle(id) }; forgetID = nil }
            } message: { Text("删除后需要重新按 P 键配对。") }
    }
    private var projectionControls: some View {
        Section {
            if let selected = connection.garage.selected {
                Label(selected.name, systemImage: "checkmark.circle")
                    .font(.headline)
            }
            LabeledContent("画面来源", value: session.source.rawValue)
            if session.isRunning {
                Button(role: .destructive) { session.stop() } label: {
                    PrimaryActionLabel(title: "停止投屏并释放蓝牙", icon: "stop.fill")
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("stopProjection")
            } else {
                Button {
                    session.outputQuality = quality
                    session.frameRate = frameRate
                    session.start()
                } label: {
                    PrimaryActionLabel(title: "一键开始投屏", icon: "play.rectangle.fill")
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .disabled(!session.canStartProjection)
                .accessibilityIdentifier("startProjection")
                if connection.garage.selected == nil {
                    Text("先扫描并按 P 键配对车辆。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if !session.hasProjectionPicture {
                    HStack {
                        Text(sourceHelp)
                        Spacer()
                        Button("改用主题") { session.source = .dashboard }.buttonStyle(.borderless)
                    }.font(.footnote)
                }
            }
            if !session.isRunning {
                Picker("仪表画质", selection: $quality) {
                    ForEach(ProjectionQuality.allCases) { Text($0.rawValue).tag($0) }
                }.onChange(of: quality) { _, value in session.outputQuality = value }
                Picker("仪表帧率", selection: $frameRate) {
                    ForEach(ProjectionFrameRate.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            Text(session.status).font(.footnote).foregroundStyle(.secondary)
            Toggle("蓝牙投屏优先", isOn: $connection.prefersProjectionBluetooth)
            Text(connection.prefersProjectionBluetooth
                 ? "投屏断线后会尝试恢复。停止投屏即可让出蓝牙。"
                 : "短时间反复断开时，App 会结束投屏并释放蓝牙。")
                .font(.footnote).foregroundStyle(.secondary)
            if session.isRunning {
                DisclosureGroup("传输详情") {
                    LabeledContent("已发送帧", value: "\(session.frames)")
                    LabeledContent("目标帧率", value: "\(session.targetFPS) FPS")
                    LabeledContent("蓝牙入队帧率", value: String(format: "%.1f FPS", session.outgoingFPS))
                    LabeledContent("编码耗时", value: "\(session.encodeMilliseconds) ms")
                    LabeledContent("视频字节", value: "\(connection.videoBytesSent)")
                }
            }
        } header: {
            Text("2.4 英寸投屏")
        }
    }
    private var sourceHelp: String {
        switch session.source {
        case .photo: return "请先在首页选择照片。"
        case .music: return "请先在首页选择音频。"
        case .carPlay: return "请先在 CarPlay 页启动画面。"
        case .dashboard: return ""
        }
    }

}
