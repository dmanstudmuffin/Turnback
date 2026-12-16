import XCTest
import CoreLocation
@testable import Turnback

final class EFISAndRunwayTests: XCTestCase {
    func testCRCMatchesSpecHeartbeat() {
        XCTAssertEqual(GDL90.crc([0x00, 0x81, 0x41, 0xDB, 0xD0, 0x08, 0x02]), 0x8BB3)
    }

    func testOwnshipDecode() {
        let m: [UInt8] = [10, 0x00, 0xAB, 0xCD, 0xEF,
                          0x20, 0x00, 0x00,          // lat 45.0
                          0xA9, 0x3E, 0x94,          // lon -122.0
                          0x08, 0xC9,                // 2500 ft, misc: true track, airborne
                          0xA9,
                          0x06, 0x40, 0x0A,          // 100 kt, +640 fpm
                          0x40,                      // track 90°
                          0x01, 0x4E, 0x31, 0x34, 0x41, 0x20, 0x20, 0x20, 0x20, 0x00]
        var d = EFISData()
        GDL90.decode(m, into: &d)
        XCTAssertEqual(d.latitude ?? 0, 45, accuracy: 0.0001)
        XCTAssertEqual(d.longitude ?? 0, -122, accuracy: 0.0001)
        XCTAssertEqual(d.pressureAltFt, 2500)
        XCTAssertEqual(d.groundspeedKt, 100)
        XCTAssertEqual(d.verticalSpeedFPM, 640)
        XCTAssertEqual(d.trackTrue ?? 0, 90, accuracy: 0.01)
    }

    func testForeFlightAHRSDecode() {
        let m: [UInt8] = [0x65, 0x01, 0x00, 0x64, 0xFF, 0xCE, 0x0B, 0xB8, 0x00, 0x5F, 0x00, 0x64]
        var d = EFISData()
        GDL90.decode(m, into: &d)
        XCTAssertEqual(d.rollDeg ?? 0, 10, accuracy: 0.01)
        XCTAssertEqual(d.pitchDeg ?? 0, -5, accuracy: 0.01)
        XCTAssertEqual(d.headingDeg ?? 0, 300, accuracy: 0.01)
        XCTAssertFalse(d.headingIsMagnetic)
        XCTAssertEqual(d.iasKt, 95)
        XCTAssertEqual(d.tasKt, 100)
    }

    func testSurveyedRunwayMatchByPositionAndDirection() {
        let a = CLLocationCoordinate2D(latitude: 40, longitude: -100)
        let b = Geo.coordinate(from: a, east: 4000, north: 0)
        let ap = DBAirport(i: "KTST", n: "Test", la: 40, lo: -100, e: 1000,
                           r: [DBRunway(a: "09", b: "27", l: 4000, s: "ASP", p: [a.latitude, a.longitude, b.latitude, b.longitude],
                                        h: 90, ea: nil, eb: nil)])
        let onRwy = Geo.coordinate(from: a, east: 1000, north: 20)
        XCTAssertEqual(RunwayDatabase.match(position: onRwy, courseTrue: 91, in: ap)?.ident, "09")
        XCTAssertEqual(RunwayDatabase.match(position: onRwy, courseTrue: 271, in: ap)?.ident, "27")
        // Taxiway 400 ft off the centerline: no match.
        let taxiway = Geo.coordinate(from: a, east: 1000, north: 400)
        XCTAssertNil(RunwayDatabase.match(position: taxiway, courseTrue: 90, in: ap))
        // Runway built from the 27 direction starts at the east end and points west.
        let d27 = RunwayDatabase.directions(of: ap).first { $0.ident == "27" }!
        let rw = d27.makeRunway(rollStart: nil, fallbackHeading: nil)!
        XCTAssertEqual(rw.headingTrue, 270, accuracy: 0.5)
        XCTAssertEqual(rw.lengthFt, 4000, accuracy: 5)
    }

    func testUnsurveyedRunwayMatchesByHeadingAndUsesRollStart() {
        let ap = DBAirport(i: "1T1", n: "Grass", la: 40, lo: -100, e: 900,
                           r: [DBRunway(a: "18", b: "36", l: 2500, s: "TURF", p: nil, h: nil, ea: nil, eb: nil)])
        let here = CLLocationCoordinate2D(latitude: 40.001, longitude: -100)
        let d = RunwayDatabase.match(position: here, courseTrue: 186, in: ap)
        XCTAssertEqual(d?.ident, "18")
        let rw = d?.makeRunway(rollStart: here, fallbackHeading: 186)
        XCTAssertEqual(rw?.thresholdLat ?? 0, here.latitude, accuracy: 1e-9)
        XCTAssertEqual(rw?.headingTrue ?? 0, 186, accuracy: 0.01)
        XCTAssertEqual(rw?.lengthFt, 2500)
    }
}

final class ForeFlightSimTests: XCTestCase {
    func testXGPSAndXATT() {
        var d = EFISData()
        ForeFlightSim.decode("XGPSMSFS,-122.30,47.45,150.0,270.5,51.4", into: &d)
        ForeFlightSim.decode("XATTMSFS,268.0,7.5,-2.0", into: &d)
        XCTAssertEqual(d.longitude, -122.30)
        XCTAssertEqual(d.latitude, 47.45)
        XCTAssertEqual(d.geoAltFt ?? 0, 492.1, accuracy: 0.1)
        XCTAssertEqual(d.trackTrue, 270.5)
        XCTAssertEqual(d.groundspeedKt ?? 0, 99.9, accuracy: 0.1)
        XCTAssertEqual(d.deviceName, "MSFS")
        XCTAssertEqual(d.headingDeg, 268)
        XCTAssertEqual(d.pitchDeg, 7.5)
        XCTAssertTrue(d.ownshipFresh)
    }

    func testFlightEventsAltitudeWithStrayBracket() {
        var d = EFISData()
        ForeFlightSim.decode("XGPSFlight Events,-122.3,47.45,365.8),270,51.4", into: &d)
        XCTAssertEqual(d.geoAltFt ?? 0, 1200.1, accuracy: 0.1)
        XCTAssertEqual(d.deviceName, "Flight Events")
    }
}
