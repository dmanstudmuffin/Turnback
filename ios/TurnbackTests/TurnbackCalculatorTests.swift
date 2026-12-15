import XCTest
import CoreLocation
@testable import Turnback

final class TurnbackCalculatorTests: XCTestCase {
    let p = AircraftProfile()

    func testRequiredIncludesTurnLossGlideAndMargin() {
        let r = TurnbackCalculator.evaluate(distanceToTargetFt: 6000, headwindKt: 0, fieldElevationFt: 0, aglFt: 1000, profile: p)
        XCTAssertTrue(r.possible)
        XCTAssertGreaterThan(r.requiredAGLFt, p.turnbackLossFt + p.safetyMarginFt + 6000 / p.glideRatio)
    }

    func testHeadwindOnDepartureHelpsTheReturn() {
        let calm = TurnbackCalculator.evaluate(distanceToTargetFt: 6000, headwindKt: 0, fieldElevationFt: 0, aglFt: 1000, profile: p)
        let windy = TurnbackCalculator.evaluate(distanceToTargetFt: 6000, headwindKt: 15, fieldElevationFt: 0, aglFt: 1000, profile: p)
        XCTAssertLessThan(windy.requiredAGLFt, calm.requiredAGLFt)
    }

    func testNeverBelowPersonalMinimum() {
        let r = TurnbackCalculator.evaluate(distanceToTargetFt: 0, headwindKt: 30, fieldElevationFt: 0, aglFt: 300, profile: p)
        XCTAssertGreaterThanOrEqual(r.requiredAGLFt, p.personalMinimumAGL)
    }

    func testImpossibleWhenReturnGroundspeedTooLow() {
        let r = TurnbackCalculator.evaluate(distanceToTargetFt: 1000, headwindKt: -80, fieldElevationFt: 0, aglFt: 1000, profile: p)
        XCTAssertFalse(r.possible)
        XCTAssertEqual(TurnbackCalculator.status(aglFt: 5000, result: r, previous: .landAhead), .landAhead)
    }

    func testStatusHysteresis() {
        let r = TurnbackCalculator.evaluate(distanceToTargetFt: 3000, headwindKt: 0, fieldElevationFt: 0, aglFt: 900, profile: p)
        let req = r.requiredAGLFt
        XCTAssertEqual(TurnbackCalculator.status(aglFt: req + 1, result: r, previous: .approaching), .turnbackOK)
        XCTAssertEqual(TurnbackCalculator.status(aglFt: req - 10, result: r, previous: .turnbackOK), .turnbackOK)
        XCTAssertEqual(TurnbackCalculator.status(aglFt: req - 10, result: r, previous: .approaching), .approaching)
        XCTAssertEqual(TurnbackCalculator.status(aglFt: req - 500, result: r, previous: .turnbackOK), .landAhead)
    }

    func testPlannedWindowImprovesWithHeadwindAndLongerRunway() {
        let short = TurnbackCalculator.plannedTurnback(profile: p, headwindKt: 10, fieldElevationFt: 0, runwayLengthFt: 3000)
        let long = TurnbackCalculator.plannedTurnback(profile: p, headwindKt: 10, fieldElevationFt: 0, runwayLengthFt: 6000)
        XCTAssertNotNil(long)
        if let s = short, let l = long { XCTAssertLessThanOrEqual(l.floorFt, s.floorFt) }
    }

    func testRunwayGeometry() {
        let rwy = Runway(name: "T", thresholdLat: 40, thresholdLon: -100, elevationFt: 0, headingTrue: 90, lengthFt: 4000)
        // 1 nm east of threshold, on centerline: 6076 - 4000 ≈ 2076 ft past the departure end.
        let p = Geo.coordinate(from: rwy.threshold, east: 6076, north: 0)
        let g = rwy.geometry(position: p, headingKnown: true)
        XCTAssertEqual(g.distanceToTargetFt, 2076, accuracy: 5)
        XCTAssertNil(g.remainingAheadFt)
        let mid = Geo.coordinate(from: rwy.threshold, east: 1000, north: 0)
        XCTAssertEqual(rwy.geometry(position: mid, headingKnown: true).remainingAheadFt ?? 0, 3000, accuracy: 5)
    }

    func testHeadwindComponentIsConservative() {
        var w = WeatherReport(source: .metar, stationID: "KTST", stationName: "Test", distanceNM: 1, observed: Date(),
                              windDirTrue: 270, windSpeedKt: 10, gustKt: 20, tempC: 15, altimeterInHg: 29.92, raw: nil)
        // Straight down runway 27: steady 10 is the smaller headwind credit.
        XCTAssertEqual(w.headwindComponent(runwayHeadingTrue: 270), 10, accuracy: 0.01)
        // Departing runway 09 = tailwind; the gust (20) is the worse case.
        XCTAssertEqual(w.headwindComponent(runwayHeadingTrue: 90), -20, accuracy: 0.01)
        // Variable wind counts as a tailwind.
        w.windDirTrue = nil
        XCTAssertLessThan(w.headwindComponent(runwayHeadingTrue: 270), 0)
    }

    func testDensityAltitude() {
        let std = WeatherReport(source: .model, stationID: "M", stationName: "M", distanceNM: nil, observed: Date(),
                                windDirTrue: 0, windSpeedKt: 0, gustKt: nil, tempC: 15, altimeterInHg: 29.92, raw: nil)
        XCTAssertEqual(std.densityAltitudeFt(fieldElevationFt: 0) ?? 999, 0, accuracy: 1)
        var hot = std; hot.tempC = 35
        XCTAssertEqual(hot.densityAltitudeFt(fieldElevationFt: 0) ?? 0, 2400, accuracy: 1)
    }

    func testHighDensityAltitudeRaisesPlannedTurnback() {
        let cool = TurnbackCalculator.plannedTurnback(profile: p, headwindKt: 0, fieldElevationFt: 0, runwayLengthFt: 3000)
        let hot = TurnbackCalculator.plannedTurnback(profile: p, headwindKt: 0, fieldElevationFt: 7000, runwayLengthFt: 3000)
        if let c = cool, let h = hot { XCTAssertGreaterThanOrEqual(h.floorFt, c.floorFt) }
        else { XCTAssertNotNil(cool) }
    }
}
