import XCTest
import SwiftUI
import CoreLocation
@testable import NineRide

final class DashboardTests: XCTestCase {
    func testNormalizationRemovesDuplicatesAndLimitsSlots() {
        var config = DialConfiguration.preset(.pulse)
        config.secondary = [.speed, .trip, .trip, .clock, .heading, .altitude]
        config.customText = "123456789012345\n"
        XCTAssertEqual(config.normalized().secondary, [.trip, .clock, .heading])
        XCTAssertEqual(config.normalized().customText, "123456789012")
    }
    @MainActor func testPerThemeConfigurationSurvivesRestart() {
        let name = "DialTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = DialSettings(defaults: defaults)
        settings.setPrimary(.clock)
        settings.configuration.accent = .violet
        settings.configuration.customText = "夜行者"
        settings.move(.phoneBattery, by: -1)
        let customized = settings.configuration
        settings.choose(.matrix)
        settings.setPrimary(.altitude)
        settings.choose(.pulse)
        XCTAssertEqual(settings.configuration, customized)
        XCTAssertEqual(DialSettings(defaults: defaults).configuration, customized)
        settings.choose(.matrix)
        XCTAssertEqual(settings.configuration.primary, .altitude)
        settings.reset()
        XCTAssertEqual(settings.configuration, .preset(.matrix))
        settings.choose(.pulse)
        XCTAssertEqual(settings.configuration, customized)
    }
    @MainActor func testChangingPrimaryAndReorderingContent() {
        let name = "DialTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = DialSettings(defaults: defaults)
        settings.setPrimary(.trip)
        XCTAssertEqual(settings.configuration.secondary, [.phoneBattery])
        settings.toggle(.clock); settings.toggle(.heading); settings.toggle(.altitude)
        XCTAssertEqual(settings.configuration.secondary, [.phoneBattery, .clock, .heading])
        settings.move(.heading, by: -1)
        XCTAssertEqual(settings.configuration.secondary, [.phoneBattery, .heading, .clock])
        settings.toggle(.phoneBattery)
        XCTAssertEqual(settings.configuration.secondary, [.heading, .clock])
    }
    func testUnavailableVehicleDataNeverPretendsToBeLive() {
        var snapshot = DialSnapshot.sample
        for field in [DialField.vehicleBattery, .voltage, .power] {
            XCTAssertNotEqual(snapshot.value(field, custom: ""), "—")
        }
        snapshot.demo = false
        for field in [DialField.vehicleBattery, .voltage, .power] {
            XCTAssertEqual(snapshot.value(field, custom: ""), "—")
            XCTAssertNil(snapshot.progress(field))
        }
        XCTAssertNil(DialSnapshot().progress(.speed))
        XCTAssertEqual(DialSnapshot(speed: 120).progress(.speed), 1)
        XCTAssertEqual(DialSnapshot.sample.value(.clock, custom: ""), "21:48")
    }
    func testTripRejectsGPSGapsJumpsAndStationaryDrift() {
        let date = Date()
        func fix(_ longitude: Double, seconds: Double, speed: Double = 5, accuracy: Double = 5) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: 30, longitude: longitude), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: 5, course: 90, speed: speed,
                       timestamp: date.addingTimeInterval(seconds))
        }
        let start = fix(120, seconds: 0)
        XCTAssertGreaterThan(RideTelemetry.validDistance(from: start, to: fix(120.0001, seconds: 2)), 0)
        XCTAssertEqual(RideTelemetry.validDistance(from: start, to: fix(120.0001, seconds: 15)), 0)
        XCTAssertEqual(RideTelemetry.validDistance(from: start, to: fix(121, seconds: 2)), 0)
        XCTAssertEqual(RideTelemetry.validDistance(from: start, to: fix(120.0001, seconds: 2, speed: 0)), 0)
        XCTAssertEqual(RideTelemetry.validDistance(from: start, to: fix(120.0001, seconds: 2, accuracy: 50)), 0)
    }
    @MainActor func testDistinctRenderersAndAllPrimaryFields() throws {
        var pictures = Set<Data>()
        for theme in DialTheme.allCases {
            let renderer = ImageRenderer(content: DialView(configuration: .preset(theme), snapshot: .sample))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size.width, 240); XCTAssertEqual(image.size.height, 320)
            pictures.insert(try XCTUnwrap(image.pngData()))
            for field in DialField.allCases {
                var config = DialConfiguration.preset(theme)
                config.primary = field; config.customText = "骑行自由探索城市边界十二"
                let alternate = ImageRenderer(content: DialView(configuration: config, snapshot: DialSnapshot()))
                XCTAssertNotNil(alternate.uiImage)
            }
        }
        XCTAssertEqual(pictures.count, DialTheme.allCases.count)
    }
    func testHighContrastThemeKeysAndPresetsRoundTrip() throws {
        let keys = ["roadSign", "nightRail", "splitFlapBoard"]
        for key in keys {
            let theme = try XCTUnwrap(DialTheme(rawValue: key))
            let config = DialConfiguration.preset(theme)
            XCTAssertEqual(config.theme, theme)
            XCTAssertEqual(config, config.normalized())
            XCTAssertEqual(try JSONDecoder().decode(DialConfiguration.self, from: JSONEncoder().encode(config)), config)
        }
    }
}
