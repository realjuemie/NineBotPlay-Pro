import XCTest
import UIKit
import SwiftUI
@testable import NineRide

final class ProjectionSourceTests: XCTestCase {
    func testCarWithinEndpointAndCodecs() throws {
        XCTAssertEqual(CarWithinFeed.endpoint("127.0.0.1:8080")?.raw.absoluteString, "http://127.0.0.1:8080/video")
        XCTAssertNil(CarWithinFeed.endpoint("file:///etc/video"))
        XCTAssertNil(CarWithinFeed.endpoint("http://name:password@localhost/video"))
        for (index, fixture) in Self.videoFixtures.enumerated() {
            let decoder = try XCTUnwrap(NRCarPlayDecoder(hevc: index == 1))
            var latest: CGImage?
            for offset in stride(from: 0, to: fixture.count, by: 73) {
                latest = decoder.decodeChunk(fixture.subdata(in: offset..<min(offset + 73, fixture.count))) ?? latest
            }
            let image = try XCTUnwrap(latest)
            XCTAssertEqual(image.width, 240)
            XCTAssertEqual(image.height, 180)
        }
    }

    @MainActor func testPhotoAndThemeReserveSystemRows() throws {
        let white = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 120)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
        }
        let crop = try XCTUnwrap(SmallDisplay.compose(white, reservedTop: 34, fill: true,
                                                      zoom: 2, offset: CGSize(width: 10, height: -10)).cgImage)
        XCTAssertEqual(crop.width, 240)
        XCTAssertEqual(crop.height, 320)
        XCTAssertTrue(row(crop, y: 33, equals: 0))
        XCTAssertTrue(row(crop, y: 34, equals: 255))
        for theme in DialTheme.allCases {
            let renderer = ImageRenderer(content: DialView(configuration: .preset(theme), snapshot: .sample, reservedTop: 48))
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertTrue(row(image, y: 47, equals: 0))
        }
    }

    @MainActor func testCarPlayPortraitFitsBelowEntireReservedArea() throws {
        for reserved in SmallDisplay.clearance {
            let height = ReceiverConfiguration.height(reservedTop: reserved)
            XCTAssertGreaterThanOrEqual(height, 320)
            XCTAssertEqual(height % 2, 0)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let picture = UIGraphicsImageRenderer(size: CGSize(width: ReceiverConfiguration.canvasWidth, height: height), format: format).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: ReceiverConfiguration.canvasWidth, height: height))
            }
            let frame = try XCTUnwrap(SmallDisplay.compose(picture, reservedTop: reserved, fill: false).cgImage)
            XCTAssertEqual(frame.width, 240)
            XCTAssertEqual(frame.height, 320)
            XCTAssertTrue(row(frame, y: reserved - 1, equals: 0))
            XCTAssertFalse(row(frame, y: reserved + 2, equals: 0))
        }
    }

    func testLocalCarPlayDecodesWholeAccessUnits() throws {
        let units = try AnnexB.units(in: Self.videoFixtures[0])
        let decoder = try XCTUnwrap(NRCarPlayDecoder(hevc: false))
        var accessUnit = Data()
        var last: CGImage?
        for nalu in units {
            accessUnit.append(contentsOf: [0, 0, 0, 1])
            accessUnit.append(nalu)
            if let byte = nalu.first, [1, 5].contains(byte & 31) {
                last = decoder.decodeAccessUnit(accessUnit) ?? last
                accessUnit.removeAll(keepingCapacity: true)
            }
        }
        XCTAssertEqual(try XCTUnwrap(last).width, 240)
    }

    @MainActor func testCarPlayVehicleIconRendersAndFitsDescriptor() throws {
        let icon = try XCTUnwrap(CarPlayVehicleIcon.preset)
        XCTAssertEqual(CarPlayVehicleIcon.validated(icon), icon)
        let fitted = try XCTUnwrap(CarPlayVehicleIcon.icon(from: icon))
        XCTAssertEqual(CarPlayVehicleIcon.validated(fitted), fitted)
        let selected = try ReceiverConfiguration(address: "127.0.0.1", ssid: "Test", password: "",
                                                 channel: 36, reservedTop: 34, vehicleIcon: fitted)
        let info = CarPlayInfo.build(selected)
        let variants = try XCTUnwrap(info["oemIcons"] as? [[String: Any]])
        XCTAssertEqual(info["oemIconLabel"] as? String, "九号")
        XCTAssertEqual(variants.first?["imageData"] as? Data, fitted)
        XCTAssertEqual(variants.first?["widthPixels"] as? Int, 120)
        XCTAssertEqual(variants.first?["prerendered"] as? Bool, true)
        XCTAssertNil(CarPlayVehicleIcon.validated(Data("example".utf8)))
        let custom = try ReceiverConfiguration(address: "127.0.0.1", ssid: "Test", password: "",
                                               channel: 36, reservedTop: 34, vehicleIconLabel: " 夜行\n 九号 ")
        XCTAssertEqual(CarPlayInfo.build(custom)["oemIconLabel"] as? String, "夜行 九号")
        XCTAssertEqual(CarPlayVehicleIcon.normalizedLabel("   "), "九号")
        XCTAssertEqual(CarPlayVehicleIcon.normalizedLabel("abcdefghijklmnop"), "abcdefghijkl")
    }

    @MainActor func testWiFiPresetsReloadUpdateAndDelete() throws {
        let service = "local.nineride.test.wifi.\(UUID())"
        let presets = CarPlayWiFiPresets(service: service)
        let first = try presets.save(name: "家里", ssid: "Home", password: "fixture-password", channel: 36)
        let second = try presets.save(name: "随身热点", ssid: "Hotspot", password: "", channel: 11)
        defer {
            try? presets.remove(first.id)
            try? presets.remove(second.id)
        }
        XCTAssertTrue(second.isOpen)
        XCTAssertThrowsError(try presets.save(name: " 家里 ", ssid: "Other", password: "", channel: 36))
        XCTAssertThrowsError(try presets.save(name: "不合法", ssid: "Other", password: "short", channel: 36))

        let restored = CarPlayWiFiPresets(service: service)
        restored.reload()
        XCTAssertNil(restored.error)
        XCTAssertEqual(restored.items, [first, second])
        let updated = try restored.save(id: first.id, name: "路由器", ssid: "Updated", password: "new-password", channel: 149)
        XCTAssertEqual(updated.id, first.id)
        try restored.remove(second.id)
        presets.reload()
        XCTAssertEqual(presets.items, [updated])
        try restored.remove(first.id)
        XCTAssertTrue(restored.items.isEmpty)
    }

    @MainActor func testRemovedCarPlayMusicSourceMigratesWithoutAdvertisingMusic() throws {
        let domain = "local.nineride.test.music.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("CarPlay 正在播放", forKey: "music.captureSource")
        let music = PhoneMusicCapture(defaults: defaults)
        XCTAssertEqual(music.source, .local)
        XCTAssertEqual(defaults.string(forKey: "music.captureSource"), MusicCaptureSource.local.rawValue)

        let message = try AccessoryMessages.identification(name: "NineBotPlay Pro", deviceID: "02:aa:bb:00:00:01")
        XCTAssertEqual(message.parameters.first { $0.id == 6 }?.value, Data([0x43, 0x01]))
        XCTAssertEqual(message.parameters.first { $0.id == 7 }?.value, Data([0x43, 0x00]))
    }

    func testLyricTimestampsOffsetsAndSeeking() {
        let timeline = LyricTimeline("""
        [ti:本地测试]
        [00:02.10][00:08.10]一路向前
        [offset:+250]
        [00:04.50]海风送来月光
        [00:75.00]无效时间
        """)
        XCTAssertEqual(timeline.cues.count, 3)
        XCTAssertEqual(timeline.lyrics(at: 2.34).current, "")
        XCTAssertEqual(timeline.lyrics(at: 2.36).current, "一路向前")
        XCTAssertEqual(timeline.lyrics(at: 2.36).next, "海风送来月光")
        XCTAssertEqual(timeline.lyrics(at: 6).current, "海风送来月光")
        XCTAssertEqual(timeline.lyrics(at: 9).current, "一路向前")
    }

    @MainActor func testMusicLayoutsKeepSystemRowsBlack() throws {
        var images = Set<Data>()
        for theme in MusicTheme.allCases {
            let renderer = ImageRenderer(content: MusicDial(theme: theme, music: .sample, reservedTop: 64, accent: .white))
            let image = try XCTUnwrap(renderer.uiImage)
            let pixels = try XCTUnwrap(image.cgImage)
            XCTAssertEqual(pixels.width, 240)
            XCTAssertEqual(pixels.height, 320)
            XCTAssertTrue(row(pixels, y: 63, equals: 0))
            images.insert(try XCTUnwrap(image.pngData()))
        }
        XCTAssertEqual(images.count, 3)
    }

    private func row(_ image: CGImage, y: Int, equals level: UInt8) -> Bool {
        guard let row = image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: 1)) else { return false }
        var pixels = [UInt8](repeating: 0, count: image.width * 4)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let ctx = CGContext(data: bytes.baseAddress, width: image.width, height: 1,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.draw(row, in: CGRect(x: 0, y: 0, width: image.width, height: 1))
            return bytes.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == level }
        }
    }

    func testDashboardOnlyAllowsExpectedReadAndDecodesSignedPower() {
        func request(_ index: UInt8, command: UInt8 = 1) -> VehicleBLEFrame {
            VehicleBLEFrame(src: 0x3e, dst: 1, command: command, index: index, payload: Data([2]))
        }
        XCTAssertTrue(VehicleNavigationPolicy.permits(request(0xB1), pairing: false, authenticated: true, wantsNavigation: true))
        XCTAssertFalse(VehicleNavigationPolicy.permits(request(0xB1), pairing: false, authenticated: false, wantsNavigation: true))
        XCTAssertFalse(VehicleNavigationPolicy.permits(request(0xB2), pairing: false, authenticated: true, wantsNavigation: true))
        XCTAssertFalse(VehicleNavigationPolicy.permits(request(0xB1, command: 3), pairing: false, authenticated: true, wantsNavigation: true))
        XCTAssertEqual(DashboardRegister.motorPower.reading(from: VehicleBLEFrame(
            src: 1, dst: 0x3e, command: 4, index: 0xBD, payload: Data([0x9c, 0xff]))), -100)
        XCTAssertNil(DashboardRegister.charge.reading(from: VehicleBLEFrame(
            src: 1, dst: 0x3e, command: 4, index: 0xB5, payload: Data([101, 0]))))
    }

    // Six white 64×48 frames generated with FFmpeg, with a keyframe every four frames.
    private static let videoFixtures: [Data] = [
        Data(base64Encoded: """
        AAAAAWdkAAqs2UR7ARAAAAMAEAAAAwCA8SJZYAAAAAFo6+PLIsAAAAEGBf//mNxF6b3m2Ui3lizYINkj7u94MjY0IC0gY29yZSAx
        NjQgLSBILjI2NC9NUEVHLTQgQVZDIGNvZGVjIC0gQ29weWxlZnQgMjAwMy0yMDIzIC0gaHR0cDovL3d3dy52aWRlb2xhbi5vcmcv
        eDI2NC5odG1sIC0gb3B0aW9uczogY2FiYWM9MSByZWY9MyBkZWJsb2NrPTE6MDowIGFuYWx5c2U9MHgzOjB4MTEzIG1lPWhleCBz
        dWJtZT03IHBzeT0xIHBzeV9yZD0xLjAwOjAuMDAgbWl4ZWRfcmVmPTEgbWVfcmFuZ2U9MTYgY2hyb21hX21lPTEgdHJlbGxpcz0x
        IDh4OGRjdD0xIGNxbT0wIGRlYWR6b25lPTIxLDExIGZhc3RfcHNraXA9MSBjaHJvbWFfcXBfb2Zmc2V0PS0yIHRocmVhZHM9MSBs
        b29rYWhlYWRfdGhyZWFkcz0xIHNsaWNlZF90aHJlYWRzPTAgbnI9MCBkZWNpbWF0ZT0xIGludGVybGFjZWQ9MCBibHVyYXlfY29t
        cGF0PTAgY29uc3RyYWluZWRfaW50cmE9MCBiZnJhbWVzPTMgYl9weXJhbWlkPTIgYl9hZGFwdD0xIGJfYmlhcz0wIGRpcmVjdD0x
        IHdlaWdodGI9MSBvcGVuX2dvcD0wIHdlaWdodHA9MiBrZXlpbnQ9NCBrZXlpbnRfbWluPTEgc2NlbmVjdXQ9NDAgaW50cmFfcmVm
        cmVzaD0wIHJjX2xvb2thaGVhZD00IHJjPWNyZiBtYnRyZWU9MSBjcmY9MjMuMCBxY29tcD0wLjYwIHFwbWluPTAgcXBtYXg9Njkg
        cXBzdGVwPTQgaXBfcmF0aW89MS40MCBhcT0xOjEuMDAAgAAAAWWIhAAT//73sY+BTcgADZc6inofw12BbqTaFEmINwAAAAFBmiNs
        QQ/+qnKwAAAAAUGeQXiCHwX1AAAAAQGeYmpBDwX0AAAAAWdkAAqs2UR7ARAAAAMAEAAAAwCA8SJZYAAAAAFo6+PLIsAAAAFliIIA
        BP/+97GPgU3IAA2XOop6H8NdgW6k2hRJiDcAAAABQZohbEEP/qpysQ==
        """, options: .ignoreUnknownCharacters)!,
        Data(base64Encoded: """
        AAAAAUABDAH//wFgAAADAJAAAAMAAAMAHpWYCQAAAAFCAQEBYAAAAwCQAAADAAADAB6gIIMWWVmuTK8BaAgAAAMACAAAAwAgQAAA
        AAFEAcFz0IkAAAFOAQX///////////8JLKLeCbUXR9u7VaT+f8L8TngyNjUgKGJ1aWxkIDIwNykgLSAzLjUrODYtNmRhNjA5ZTQx
        OltXaW5kb3dzXVtHQ0MgMTIuMi4wXVs2NCBiaXRdIDhiaXQrMTBiaXQrMTJiaXQgLSBILjI2NS9IRVZDIGNvZGVjIC0gQ29weXJp
        Z2h0IDIwMTMtMjAxOCAoYykgTXVsdGljb3Jld2FyZSwgSW5jIC0gaHR0cDovL3gyNjUub3JnIC0gb3B0aW9uczogY3B1aWQ9MTEx
        MTAzOSBmcmFtZS10aHJlYWRzPTEgbnVtYS1wb29scz1ub25lIG5vLXdwcCBuby1wbW9kZSBuby1wbWUgbm8tcHNuciBuby1zc2lt
        IGxvZy1sZXZlbD0wIGJpdGRlcHRoPTggaW5wdXQtY3NwPTEgZnBzPTQvMSBpbnB1dC1yZXM9NjR4NDggaW50ZXJsYWNlPTAgdG90
        YWwtZnJhbWVzPTAgbGV2ZWwtaWRjPTAgaGlnaC10aWVyPTEgdWhkLWJkPTAgcmVmPTMgbm8tYWxsb3ctbm9uLWNvbmZvcm1hbmNl
        IHJlcGVhdC1oZWFkZXJzIGFubmV4YiBuby1hdWQgbm8tZW9iIG5vLWVvcyBuby1ocmQgaW5mbyBoYXNoPTAgdGVtcG9yYWwtbGF5
        ZXJzPTAgb3Blbi1nb3AgbWluLWtleWludD0xIGtleWludD00IGdvcC1sb29rYWhlYWQ9MCBiZnJhbWVzPTQgYi1hZGFwdD0yIGIt
        cHlyYW1pZCBiZnJhbWUtYmlhcz0wIHJjLWxvb2thaGVhZD0yMCBsb29rYWhlYWQtc2xpY2VzPTAgc2NlbmVjdXQ9NDAgbm8taGlz
        dC1zY2VuZWN1dCByYWRsPTAgbm8tc3BsaWNlIG5vLWludHJhLXJlZnJlc2ggY3R1PTMyIG1pbi1jdS1zaXplPTggbm8tcmVjdCBu
        by1hbXAgbWF4LXR1LXNpemU9MzIgdHUtaW50ZXItZGVwdGg9MSB0dS1pbnRyYS1kZXB0aD0xIGxpbWl0LXR1PTAgcmRvcS1sZXZl
        bD0wIGR5bmFtaWMtcmQ9MC4wMCBuby1zc2ltLXJkIHNpZ25oaWRlIG5vLXRza2lwIG5yLWludHJhPTAgbnItaW50ZXI9MCBuby1j
        b25zdHJhaW5lZC1pbnRyYSBzdHJvbmctaW50cmEtc21vb3RoaW5nIG1heC1tZXJnZT0zIGxpbWl0LXJlZnM9MSBuby1saW1pdC1t
        b2RlcyBtZT0xIHN1Ym1lPTIgbWVyYW5nZT01NyB0ZW1wb3JhbC1tdnAgbm8tZnJhbWUtZHVwIG5vLWhtZSB3ZWlnaHRwIG5vLXdl
        aWdodGIgbm8tYW5hbHl6ZS1zcmMtcGljcyBkZWJsb2NrPTA6MCBzYW8gbm8tc2FvLW5vbi1kZWJsb2NrIHJkPTMgc2VsZWN0aXZl
        LXNhbz00IGVhcmx5LXNraXAgcnNraXAgbm8tZmFzdC1pbnRyYSBuby10c2tpcC1mYXN0IG5vLWN1LWxvc3NsZXNzIGItaW50cmEg
        bm8tc3BsaXRyZC1za2lwIHJkcGVuYWx0eT0wIHBzeS1yZD0yLjAwIHBzeS1yZG9xPTAuMDAgbm8tcmQtcmVmaW5lIG5vLWxvc3Ns
        ZXNzIGNicXBvZmZzPTAgY3JxcG9mZnM9MCByYz1jcmYgY3JmPTI4LjAgcWNvbXA9MC42MCBxcHN0ZXA9NCBzdGF0cy13cml0ZT0w
        IHN0YXRzLXJlYWQ9MCBpcHJhdGlvPTEuNDAgcGJyYXRpbz0xLjMwIGFxLW1vZGU9MiBhcS1zdHJlbmd0aD0xLjAwIGN1dHJlZSB6
        b25lLWNvdW50PTAgbm8tc3RyaWN0LWNiciBxZy1zaXplPTMyIG5vLXJjLWdyYWluIHFwbWF4PTY5IHFwbWluPTAgbm8tY29uc3Qt
        dmJ2IHNhcj0xIG92ZXJzY2FuPTAgdmlkZW9mb3JtYXQ9NSByYW5nZT0wIGNvbG9ycHJpbT0yIHRyYW5zZmVyPTIgY29sb3JtYXRy
        aXg9MiBjaHJvbWFsb2M9MCBkaXNwbGF5LXdpbmRvdz0wIGNsbD0wLDAgbWluLWx1bWE9MCBtYXgtbHVtYT0yNTUgbG9nMi1tYXgt
        cG9jLWxzYj04IHZ1aS10aW1pbmctaW5mbyB2dWktaHJkLWluZm8gc2xpY2VzPTEgbm8tb3B0LXFwLXBwcyBuby1vcHQtcmVmLWxp
        c3QtbGVuZ3RoLXBwcyBuby1tdWx0aS1wYXNzLW9wdC1ycHMgc2NlbmVjdXQtYmlhcz0wLjA1IG5vLW9wdC1jdS1kZWx0YS1xcCBu
        by1hcS1tb3Rpb24gbm8taGRyMTAgbm8taGRyMTAtb3B0IG5vLWRoZHIxMC1vcHQgbm8taWRyLXJlY292ZXJ5LXNlaSBhbmFseXNp
        cy1yZXVzZS1sZXZlbD0wIGFuYWx5c2lzLXNhdmUtcmV1c2UtbGV2ZWw9MCBhbmFseXNpcy1sb2FkLXJldXNlLWxldmVsPTAgc2Nh
        bGUtZmFjdG9yPTAgcmVmaW5lLWludHJhPTAgcmVmaW5lLWludGVyPTAgcmVmaW5lLW12PTEgcmVmaW5lLWN0dS1kaXN0b3J0aW9u
        PTAgbm8tbGltaXQtc2FvIGN0dS1pbmZvPTAgbm8tbG93cGFzcy1kY3QgcmVmaW5lLWFuYWx5c2lzLXR5cGU9MCBjb3B5LXBpYz0x
        IG1heC1hdXNpemUtZmFjdG9yPTEuMCBuby1keW5hbWljLXJlZmluZSBuby1zaW5nbGUtc2VpIG5vLWhldmMtYXEgbm8tc3Z0IG5v
        LWZpZWxkIHFwLWFkYXB0YXRpb24tcmFuZ2U9MS4wMCBzY2VuZWN1dC1hd2FyZS1xcD0wY29uZm9ybWFuY2Utd2luZG93LW9mZnNl
        dHMgcmlnaHQ9MCBib3R0b209MCBkZWNvZGVyLW1heC1yYXRlPTAgbm8tdmJ2LWxpdmUtbXVsdGktcGFzcyBuby1tY3N0ZiBuby1z
        YnJjgAAAASgBr1jmA3rYfZTEitL96vAAAAABQAEMAf//AWAAAAMAkAAAAwAAAwAelZgJAAAAAUIBAQFgAAADAJAAAAMAAAMAHqAg
        gxZZWa5MrwFoCAAAAwAIAAADACBAAAAAAUQBwXPQiQAAAU4BBf///////////wksot4JtRdH27tVpP5/wvxOeDI2NSAoYnVpbGQg
        MjA3KSAtIDMuNSs4Ni02ZGE2MDllNDE6W1dpbmRvd3NdW0dDQyAxMi4yLjBdWzY0IGJpdF0gOGJpdCsxMGJpdCsxMmJpdCAtIEgu
        MjY1L0hFVkMgY29kZWMgLSBDb3B5cmlnaHQgMjAxMy0yMDE4IChjKSBNdWx0aWNvcmV3YXJlLCBJbmMgLSBodHRwOi8veDI2NS5v
        cmcgLSBvcHRpb25zOiBjcHVpZD0xMTExMDM5IGZyYW1lLXRocmVhZHM9MSBudW1hLXBvb2xzPW5vbmUgbm8td3BwIG5vLXBtb2Rl
        IG5vLXBtZSBuby1wc25yIG5vLXNzaW0gbG9nLWxldmVsPTAgYml0ZGVwdGg9OCBpbnB1dC1jc3A9MSBmcHM9NC8xIGlucHV0LXJl
        cz02NHg0OCBpbnRlcmxhY2U9MCB0b3RhbC1mcmFtZXM9MCBsZXZlbC1pZGM9MCBoaWdoLXRpZXI9MSB1aGQtYmQ9MCByZWY9MyBu
        by1hbGxvdy1ub24tY29uZm9ybWFuY2UgcmVwZWF0LWhlYWRlcnMgYW5uZXhiIG5vLWF1ZCBuby1lb2Igbm8tZW9zIG5vLWhyZCBp
        bmZvIGhhc2g9MCB0ZW1wb3JhbC1sYXllcnM9MCBvcGVuLWdvcCBtaW4ta2V5aW50PTEga2V5aW50PTQgZ29wLWxvb2thaGVhZD0w
        IGJmcmFtZXM9NCBiLWFkYXB0PTIgYi1weXJhbWlkIGJmcmFtZS1iaWFzPTAgcmMtbG9va2FoZWFkPTIwIGxvb2thaGVhZC1zbGlj
        ZXM9MCBzY2VuZWN1dD00MCBuby1oaXN0LXNjZW5lY3V0IHJhZGw9MCBuby1zcGxpY2Ugbm8taW50cmEtcmVmcmVzaCBjdHU9MzIg
        bWluLWN1LXNpemU9OCBuby1yZWN0IG5vLWFtcCBtYXgtdHUtc2l6ZT0zMiB0dS1pbnRlci1kZXB0aD0xIHR1LWludHJhLWRlcHRo
        PTEgbGltaXQtdHU9MCByZG9xLWxldmVsPTAgZHluYW1pYy1yZD0wLjAwIG5vLXNzaW0tcmQgc2lnbmhpZGUgbm8tdHNraXAgbnIt
        aW50cmE9MCBuci1pbnRlcj0wIG5vLWNvbnN0cmFpbmVkLWludHJhIHN0cm9uZy1pbnRyYS1zbW9vdGhpbmcgbWF4LW1lcmdlPTMg
        bGltaXQtcmVmcz0xIG5vLWxpbWl0LW1vZGVzIG1lPTEgc3VibWU9MiBtZXJhbmdlPTU3IHRlbXBvcmFsLW12cCBuby1mcmFtZS1k
        dXAgbm8taG1lIHdlaWdodHAgbm8td2VpZ2h0YiBuby1hbmFseXplLXNyYy1waWNzIGRlYmxvY2s9MDowIHNhbyBuby1zYW8tbm9u
        LWRlYmxvY2sgcmQ9MyBzZWxlY3RpdmUtc2FvPTQgZWFybHktc2tpcCByc2tpcCBuby1mYXN0LWludHJhIG5vLXRza2lwLWZhc3Qg
        bm8tY3UtbG9zc2xlc3MgYi1pbnRyYSBuby1zcGxpdHJkLXNraXAgcmRwZW5hbHR5PTAgcHN5LXJkPTIuMDAgcHN5LXJkb3E9MC4w
        MCBuby1yZC1yZWZpbmUgbm8tbG9zc2xlc3MgY2JxcG9mZnM9MCBjcnFwb2Zmcz0wIHJjPWNyZiBjcmY9MjguMCBxY29tcD0wLjYw
        IHFwc3RlcD00IHN0YXRzLXdyaXRlPTAgc3RhdHMtcmVhZD0wIGlwcmF0aW89MS40MCBwYnJhdGlvPTEuMzAgYXEtbW9kZT0yIGFx
        LXN0cmVuZ3RoPTEuMDAgY3V0cmVlIHpvbmUtY291bnQ9MCBuby1zdHJpY3QtY2JyIHFnLXNpemU9MzIgbm8tcmMtZ3JhaW4gcXBt
        YXg9NjkgcXBtaW49MCBuby1jb25zdC12YnYgc2FyPTEgb3ZlcnNjYW49MCB2aWRlb2Zvcm1hdD01IHJhbmdlPTAgY29sb3Jwcmlt
        PTIgdHJhbnNmZXI9MiBjb2xvcm1hdHJpeD0yIGNocm9tYWxvYz0wIGRpc3BsYXktd2luZG93PTAgY2xsPTAsMCBtaW4tbHVtYT0w
        IG1heC1sdW1hPTI1NSBsb2cyLW1heC1wb2MtbHNiPTggdnVpLXRpbWluZy1pbmZvIHZ1aS1ocmQtaW5mbyBzbGljZXM9MSBuby1v
        cHQtcXAtcHBzIG5vLW9wdC1yZWYtbGlzdC1sZW5ndGgtcHBzIG5vLW11bHRpLXBhc3Mtb3B0LXJwcyBzY2VuZWN1dC1iaWFzPTAu
        MDUgbm8tb3B0LWN1LWRlbHRhLXFwIG5vLWFxLW1vdGlvbiBuby1oZHIxMCBuby1oZHIxMC1vcHQgbm8tZGhkcjEwLW9wdCBuby1p
        ZHItcmVjb3Zlcnktc2VpIGFuYWx5c2lzLXJldXNlLWxldmVsPTAgYW5hbHlzaXMtc2F2ZS1yZXVzZS1sZXZlbD0wIGFuYWx5c2lz
        LWxvYWQtcmV1c2UtbGV2ZWw9MCBzY2FsZS1mYWN0b3I9MCByZWZpbmUtaW50cmE9MCByZWZpbmUtaW50ZXI9MCByZWZpbmUtbXY9
        MSByZWZpbmUtY3R1LWRpc3RvcnRpb249MCBuby1saW1pdC1zYW8gY3R1LWluZm89MCBuby1sb3dwYXNzLWRjdCByZWZpbmUtYW5h
        bHlzaXMtdHlwZT0wIGNvcHktcGljPTEgbWF4LWF1c2l6ZS1mYWN0b3I9MS4wIG5vLWR5bmFtaWMtcmVmaW5lIG5vLXNpbmdsZS1z
        ZWkgbm8taGV2Yy1hcSBuby1zdnQgbm8tZmllbGQgcXAtYWRhcHRhdGlvbi1yYW5nZT0xLjAwIHNjZW5lY3V0LWF3YXJlLXFwPTBj
        b25mb3JtYW5jZS13aW5kb3ctb2Zmc2V0cyByaWdodD0wIGJvdHRvbT0wIGRlY29kZXItbWF4LXJhdGU9MCBuby12YnYtbGl2ZS1t
        dWx0aS1wYXNzIG5vLW1jc3RmIG5vLXNicmOAAAABKgGsEKR1gOYC5lh9LlorS/erwAAAAAESAeBElXhikJDwwAAAAAEQAeAk/X6L
        GYCNf4AAAAABEAHgZrX9RjGNf4AAAAABAgHQKX4QxpD3TSY=
        """, options: .ignoreUnknownCharacters)!
    ]
}
