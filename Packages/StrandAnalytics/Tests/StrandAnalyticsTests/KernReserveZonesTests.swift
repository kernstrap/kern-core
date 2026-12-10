import XCTest
@testable import StrandAnalytics

// LOCAL PATCH 133: heart-rate-reserve zones, Kern's automatic bands.
final class KernReserveZonesTests: XCTestCase {

    func testReserveZonesFromRestingAndMax() throws {
        let set = try XCTUnwrap(HRZones.reserveZones(maxHR: 191, restingHR: 55))
        // Reserve 136: 60/70/80/90 % above resting, rounded to whole beats.
        XCTAssertEqual(set.zones.map(\.lower), [55, 137, 150, 164, 177])
        XCTAssertEqual(set.zones.map(\.upper), [137, 150, 164, 177, 191])
        XCTAssertEqual(set.source, "reserve")
        XCTAssertEqual(set.zoneNumber(forBPM: 120), 1)
        XCTAssertEqual(set.zoneNumber(forBPM: 137), 2)
        XCTAssertEqual(set.zoneNumber(forBPM: 176), 4)
        XCTAssertEqual(set.zoneNumber(forBPM: 191), 5)
        XCTAssertEqual(set.zoneNumber(forBPM: 50), 0)
    }

    func testAHigherRestingRateRaisesEveryZone() throws {
        // Apple's screenshot (max 191): zone 2 from 143 and zone 5 from 179 fit a resting rate near 71.
        let set = try XCTUnwrap(HRZones.reserveZones(maxHR: 191, restingHR: 71))
        XCTAssertEqual(set.zones.map(\.lower), [71, 143, 155, 167, 179])
    }

    func testRestingIsTheMedianOfTheLatestFourteenNights() {
        XCTAssertNil(HRZones.reserveResting(nightlyRestingHR: [55, 56, 54, 57]))
        XCTAssertEqual(HRZones.reserveResting(nightlyRestingHR: [55, 56, 54, 57, 58]), 56)
        // Only the last 14 count; an implausible night is ignored.
        let old = Array(repeating: 80, count: 10)
        let recent = [55, 54, 56, 55, 57, 53, 55, 56, 54, 55, 58, 55, 54, 56]
        XCTAssertEqual(HRZones.reserveResting(nightlyRestingHR: old + recent + [200]), 55)
    }

    func testAutoUsesReserveWhenRestingIsKnownAndPercentOtherwise() {
        let auto = HRZoneConfig()
        XCTAssertEqual(HRZones.zones(config: auto, maxHR: 191, restingHR: 55).source, "reserve")
        XCTAssertEqual(HRZones.zones(config: auto, maxHR: 191, autoSource: "age").source, "age")
        XCTAssertEqual(HRZones.zones(config: auto, maxHR: 191).zones.first?.lower ?? 0, 95.5, accuracy: 1e-9)
        // Too little reserve falls back to the %HRmax bands.
        XCTAssertEqual(HRZones.zones(config: auto, maxHR: 120, restingHR: 90).source, "manual")
    }

    func testCustomBandsStillWin() {
        let bpm = HRZoneConfig(mode: .bpm, bpmLowerBounds: [100, 120, 140, 160, 175])
        let set = HRZones.zones(config: bpm, maxHR: 191, restingHR: 55)
        XCTAssertEqual(set.zones.map(\.lower), [100, 120, 140, 160, 175])
        // An invalid custom set degrades to the automatic (reserve) bands.
        let broken = HRZoneConfig(mode: .percent, percentLowerBounds: [0.9, 0.5])
        XCTAssertEqual(HRZones.zones(config: broken, maxHR: 191, restingHR: 55).source, "reserve")
    }
}
