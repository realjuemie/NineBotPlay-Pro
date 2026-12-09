import XCTest
@testable import NineRide

final class CarPlayLyricTimingTests: XCTestCase {
    func testTimedOffsetShiftsCurrentAndNextTogether() {
        let timeline = LyricTimeline("[00:01.00]one\n[00:02.00]two\n[00:03.00]three")
        let delayed = timeline.lyrics(at: CarPlayLyricTiming.queryTime(2.2, offset: 500), paginateCurrent: false)
        let advanced = timeline.lyrics(at: CarPlayLyricTiming.queryTime(1.8, offset: -500), paginateCurrent: false)
        XCTAssertEqual(delayed.current, "one")
        XCTAssertEqual(delayed.next, "two")
        XCTAssertEqual(advanced.current, "two")
        XCTAssertEqual(advanced.next, "three")
        XCTAssertEqual(CarPlayLyricTiming.queryTime(0, offset: Int.max), -5)
        XCTAssertEqual(CarPlayLyricTiming.queryTime(0, offset: Int.min), 5)
    }

    func testRollingOffsetOnlyDisplaysObservedLines() {
        var history = CarPlayRollingLyricHistory()
        history.append("one", at: 1)
        history.append("two", at: 2)
        XCTAssertEqual(history.line(at: 1, offset: 250), "")
        XCTAssertEqual(history.line(at: 2, offset: 250), "one")
        XCTAssertEqual(history.line(at: 2.25, offset: 250), "two")
        XCTAssertEqual(history.line(at: 2, offset: -5_000), "two")
        history.prune(at: 9)
        XCTAssertEqual(history.line(at: 9, offset: 5_000), "two")
        history.reset()
        history.append("new track", at: 10)
        XCTAssertEqual(history.line(at: 10, offset: 250), "")
    }

    @MainActor func testOffsetPersistsAndClamps() {
        let name = "CarPlayLyricTimingTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let capture = PhoneMusicCapture(defaults: defaults)
        XCTAssertEqual(capture.carPlayLyricOffsetMs, 0)
        capture.carPlayLyricOffsetMs = -750
        XCTAssertEqual(PhoneMusicCapture(defaults: defaults).carPlayLyricOffsetMs, -750)
        capture.carPlayLyricOffsetMs = 50_000
        XCTAssertEqual(capture.carPlayLyricOffsetMs, 5_000)
        XCTAssertEqual(PhoneMusicCapture(defaults: defaults).carPlayLyricOffsetMs, 5_000)
    }
}
