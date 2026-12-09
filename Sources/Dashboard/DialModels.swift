import Foundation
import SwiftUI

enum DialTheme: String, Codable, CaseIterable, Identifiable {
    case pulse, track, cockpit, split, matrix, flip, analog, terminal
    case roadSign, nightRail, splitFlapBoard
    var id: String { rawValue }
    var title: String { switch self {
        case .pulse: return "电光引擎"; case .track: return "极速斜切"
        case .cockpit: return "战机座舱"; case .split: return "双区核心"
        case .matrix: return "数据矩阵"; case .flip: return "午夜翻页"
        case .roadSign: return "白昼路牌"; case .nightRail: return "夜航刻度"; case .splitFlapBoard: return "黑白站牌"
        case .analog: return "机械指针"; case .terminal: return "赛博终端"
    } }
    var subtitle: String { switch self {
        case .pulse: return "环形能量 · 中央焦点"; case .track: return "斜切色块 · 横向刻度"
        case .cockpit: return "准星框线 · 双侧信息"; case .split: return "上下分区 · 双重焦点"
        case .matrix: return "四格信息 · 均衡阅读"; case .flip: return "翻页面板 · 超大字符"
        case .roadSign: return "白底黑字 · 大字路牌"; case .nightRail: return "黑底粗字 · 阶梯量尺"; case .splitFlapBoard: return "反白条目 · 双区速读"
        case .analog: return "机械刻度 · 实时指针"; case .terminal: return "终端列表 · 紧凑数据"
    } }
}
enum DialAccent: String, Codable, CaseIterable, Identifiable {
    case mint, amber, ice, violet, red, white
    var id: String { rawValue }
    var title: String { switch self { case .mint: return "电光绿"; case .amber: return "熔岩橙"; case .ice: return "冰川蓝"; case .violet: return "离子紫"; case .red: return "警戒红"; case .white: return "纯白" } }
    var color: Color { switch self {
        case .mint: return Color(red: 0.2, green: 1, blue: 0.73)
        case .amber: return Color(red: 1, green: 0.62, blue: 0.18)
        case .ice: return Color(red: 0.23, green: 0.84, blue: 1)
        case .violet: return Color(red: 0.77, green: 0.59, blue: 1)
        case .red: return Color(red: 1, green: 0.42, blue: 0.44)
        case .white: return .white
    } }
}
enum DialField: String, Codable, CaseIterable, Identifiable {
    case speed, clock, trip, duration, heading, altitude, phoneBattery, vehicleBattery, voltage, power, custom
    var id: String { rawValue }
    var title: String { switch self {
        case .speed: return "GPS 速度"; case .clock: return "时间"; case .trip: return "本次里程"
        case .duration: return "骑行时长"; case .heading: return "行进方向"; case .altitude: return "GPS 海拔"
        case .phoneBattery: return "手机电量"; case .vehicleBattery: return "车辆电量"
        case .voltage: return "车辆电压"; case .power: return "电机功率"; case .custom: return "自定义文字"
    } }
    var unit: String { switch self {
        case .speed: return "km/h"; case .trip: return "km"; case .duration: return "时:分"
        case .heading: return "°"; case .altitude: return "m"; case .phoneBattery, .vehicleBattery: return "%"
        case .voltage: return "V"; case .power: return "W"; default: return ""
    } }
    var usesVehicleData: Bool { [.vehicleBattery, .voltage, .power].contains(self) }
    var source: String {
        if usesVehicleData { return "车辆蓝牙只读 · 无有效回复时显示 —" }
        switch self {
        case .speed, .heading, .altitude: return "手机 GPS · 需定位权限"
        case .trip, .duration: return "点击开始记录后累计 · 仅前台"
        case .phoneBattery: return "iPhone 电量，不是车辆电量"
        case .clock: return "手机本地时间"
        case .custom: return "自行输入，最多 12 个字符"
        default: return ""
        }
    }
    var gaugeMaximum: Double? { switch self {
        case .speed: return 80; case .phoneBattery, .vehicleBattery: return 100
        case .voltage: return 100; case .power: return 3000; case .heading: return 360
        case .trip: return 100; case .altitude: return 3000; default: return nil
    } }
}
struct DialConfiguration: Codable, Equatable {
    var theme: DialTheme
    var accent: DialAccent
    var primary: DialField
    var secondary: [DialField]
    var showLabels = true
    var customText = "自由骑行"
    static func preset(_ theme: DialTheme) -> Self {
        switch theme {
        case .roadSign: return Self(theme: theme, accent: .amber, primary: .speed, secondary: [.trip, .clock])
        case .nightRail: return Self(theme: theme, accent: .ice, primary: .speed, secondary: [.clock, .vehicleBattery])
        case .splitFlapBoard: return Self(theme: theme, accent: .mint, primary: .clock, secondary: [.speed, .trip])
        case .pulse: return Self(theme: theme, accent: .mint, primary: .speed, secondary: [.trip, .phoneBattery])
        case .track: return Self(theme: theme, accent: .amber, primary: .speed, secondary: [.duration, .trip])
        case .cockpit: return Self(theme: theme, accent: .ice, primary: .speed, secondary: [.heading, .altitude, .clock])
        case .split: return Self(theme: theme, accent: .violet, primary: .speed, secondary: [.clock, .phoneBattery])
        case .matrix: return Self(theme: theme, accent: .mint, primary: .speed, secondary: [.trip, .duration, .phoneBattery])
        case .flip: return Self(theme: theme, accent: .amber, primary: .clock, secondary: [.speed, .phoneBattery])
        case .analog: return Self(theme: theme, accent: .red, primary: .speed, secondary: [.trip, .clock])
        case .terminal: return Self(theme: theme, accent: .mint, primary: .custom, secondary: [.speed, .trip, .duration])
        }
    }
    func normalized() -> Self {
        var value = self; var seen: Set<DialField> = [primary]
        value.secondary = Array(secondary.filter { seen.insert($0).inserted }.prefix(3))
        value.customText = String(customText.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ").prefix(12))
        return value
    }
}
@MainActor final class DialSettings: ObservableObject {
    @Published var configuration: DialConfiguration { didSet { persist() } }
    private var saved: [String: DialConfiguration]
    private let defaults: UserDefaults
    private let storageKey = "dialConfigurations.v1"
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        saved = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode([String: DialConfiguration].self, from: $0) } ?? [:]
        let legacy = defaults.string(forKey: "dialTheme") ?? "pulse"
        let selected = defaults.string(forKey: "selectedDial.v1") ?? legacy
        let theme = DialTheme(rawValue: selected) ?? .pulse
        configuration = (saved[theme.rawValue] ?? .preset(theme)).normalized()
    }
    func savedConfiguration(for theme: DialTheme) -> DialConfiguration { (saved[theme.rawValue] ?? .preset(theme)).normalized() }
    func choose(_ theme: DialTheme) { configuration = savedConfiguration(for: theme) }
    func reset() { configuration = .preset(configuration.theme) }
    func setPrimary(_ field: DialField) {
        var next = configuration; next.primary = field; configuration = next.normalized()
    }
    func toggle(_ field: DialField) {
        guard field != configuration.primary else { return }
        var next = configuration
        if next.secondary.contains(field) { next.secondary.removeAll { $0 == field } }
        else if next.secondary.count < 3 { next.secondary.append(field) }
        configuration = next.normalized()
    }
    func move(_ field: DialField, by step: Int) {
        guard let index = configuration.secondary.firstIndex(of: field), configuration.secondary.indices.contains(index + step) else { return }
        var next = configuration; next.secondary.swapAt(index, index + step); configuration = next
    }
    private func persist() {
        saved[configuration.theme.rawValue] = configuration.normalized()
        defaults.set(try? JSONEncoder().encode(saved), forKey: storageKey)
        defaults.set(configuration.theme.rawValue, forKey: "selectedDial.v1")
    }
}
struct DialSnapshot {
    var speed: Int?
    var trip: Double?
    var duration: TimeInterval?
    var heading: Double?
    var altitude: Double?
    var phoneBattery: Int?
    var vehicleBattery: Int?
    var vehicleVoltage: Double?
    var motorPower: Int?
    var date = Date()
    var demo = false
    static var sample: Self {
        var result = Self(speed: 36, trip: 12.8, duration: 2560, heading: 128, altitude: 86, phoneBattery: 78)
        result.date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 21, minute: 48)) ?? Date()
        result.demo = true; return result
    }
    func value(_ field: DialField, custom: String) -> String {
        switch field {
        case .speed: return speed.map(String.init) ?? "—"
        case .clock: return String(format: "%02d:%02d", Calendar.current.component(.hour, from: date), Calendar.current.component(.minute, from: date))
        case .trip: return trip.map { String(format: "%.1f", $0) } ?? "—"
        case .duration: return duration.map { String(format: "%02d:%02d", Int(max(0, $0)) / 3600, Int(max(0, $0)) / 60 % 60) } ?? "—"
        case .heading: return heading.map { String(Int($0.rounded()) % 360) } ?? "—"
        case .altitude: return altitude.map { String(Int($0.rounded())) } ?? "—"
        case .phoneBattery: return phoneBattery.map(String.init) ?? "—"
        case .vehicleBattery: return demo ? "86" : vehicleBattery.map(String.init) ?? "—"
        case .voltage: return demo ? "72.6" : vehicleVoltage.map { String(format: "%.1f", $0) } ?? "—"
        case .power: return demo ? "860" : motorPower.map(String.init) ?? "—"
        case .custom: return custom.isEmpty ? "自由骑行" : String(custom.prefix(12))
        }
    }
    func progress(_ field: DialField) -> Double? {
        guard let maximum = field.gaugeMaximum, let number = Double(value(field, custom: "")), number.isFinite else { return nil }
        return max(0, min(number / maximum, 1))
    }
}
