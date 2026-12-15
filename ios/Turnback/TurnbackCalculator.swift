import Foundation

enum TurnbackStatus: Equatable {
    case notArmed
    case onGround
    case runwayAhead      // still enough runway in front: land on it
    case landAhead        // below turnback altitude
    case approaching      // within the approach band below turnback altitude (still LAND AHEAD)
    case turnbackOK
}

struct TurnbackResult: Equatable {
    var requiredAGLFt: Double
    var turnLossFt: Double
    var glideAltFt: Double
    var marginFt: Double
    var turnRadiusFt: Double
    var returnGroundspeedKt: Double
    var effectiveGlideRatio: Double
    /// False when the glide back is impossible (e.g. headwind on return exceeds glide speed).
    var possible: Bool
}

enum TurnbackCalculator {
    static let g = 32.174
    static let ftPerSecPerKt = 1.68781
    static let ftPerMinPerKt = 101.269
    static let approachBandFt = 150.0
    static let hysteresisFt = 30.0

    /// Rough TAS: +2% per 1,000 ft of altitude.
    static func tas(ias: Double, altitudeFt: Double) -> Double {
        ias * (1 + 0.02 * max(0, altitudeFt) / 1000)
    }

    static func turnRadiusFt(tasKt: Double, bankDeg: Double) -> Double {
        let v = tasKt * ftPerSecPerKt
        let bank = min(60, max(10, bankDeg)) * .pi / 180
        return v * v / (g * tan(bank))
    }

    /// Height AGL needed to turn back right now and glide to the departure end of the runway.
    /// - fieldElevationFt: density altitude of the field if known (used only for TAS), else field elevation.
    /// - headwindKt: headwind component on DEPARTURE (becomes a tailwind on the way back). Negative = tailwind.
    static func evaluate(distanceToTargetFt: Double, headwindKt: Double, fieldElevationFt: Double,
                         aglFt: Double, profile p: AircraftProfile) -> TurnbackResult {
        let tasKt = tas(ias: p.bestGlideKIAS, altitudeFt: fieldElevationFt + aglFt)
        let gsBack = tasKt + headwindKt
        let r = turnRadiusFt(tasKt: tasKt, bankDeg: p.turnbackBankDeg)
        guard gsBack > 5 else {
            return TurnbackResult(requiredAGLFt: .infinity, turnLossFt: p.turnbackLossFt, glideAltFt: .infinity,
                                  marginFt: p.safetyMarginFt, turnRadiusFt: r, returnGroundspeedKt: gsBack,
                                  effectiveGlideRatio: 0, possible: false)
        }
        let effGR = p.glideRatio * gsBack / tasKt
        // Glide distance: straight-line distance + one turn radius of geometric overshoot (conservative).
        let glideAlt = (max(0, distanceToTargetFt) + r) / effGR * (1 + p.safetyMarginPercent / 100)
        let required = max(p.turnbackLossFt + glideAlt + p.safetyMarginFt, p.personalMinimumAGL)
        return TurnbackResult(requiredAGLFt: required, turnLossFt: p.turnbackLossFt, glideAltFt: glideAlt,
                              marginFt: p.safetyMarginFt, turnRadiusFt: r, returnGroundspeedKt: gsBack,
                              effectiveGlideRatio: effGR, possible: true)
    }

    /// Status with hysteresis so the display doesn't flicker at the boundary.
    static func status(aglFt: Double, result: TurnbackResult, previous: TurnbackStatus) -> TurnbackStatus {
        guard result.possible else { return .landAhead }
        let req = result.requiredAGLFt
        if previous == .turnbackOK && aglFt >= req - hysteresisFt { return .turnbackOK }
        if aglFt >= req { return .turnbackOK }
        if aglFt >= req - approachBandFt { return .approaching }
        return .landAhead
    }

    /// Climb rate derated ~5% per 1,000 ft of density altitude (normally aspirated engine).
    static func climbRate(profile p: AircraftProfile, densityAltitudeFt: Double) -> Double {
        p.climbRateFPM * max(0.25, 1 - 0.05 * max(0, densityAltitudeFt) / 1000)
    }

    /// Pre-takeoff estimate of the turnback window for a straight-out climb.
    /// Liftoff is assumed after `takeoffGroundRollFt`, so the rest of the runway counts in your favour.
    /// Returns nil if a turnback is never possible below 5,000 ft AGL on this departure.
    /// `ceilingFt` is set when the window closes again (the climb is shallower than the glide back,
    /// so climbing higher puts the runway out of reach).
    struct PlannedWindow: Equatable { var floorFt: Double; var ceilingFt: Double? }

    static func plannedTurnback(profile p: AircraftProfile, headwindKt: Double, fieldElevationFt: Double,
                                runwayLengthFt: Double) -> PlannedWindow? {
        let credit = max(0, runwayLengthFt - p.takeoffGroundRollFt)
        var lowest: Double?
        var h = 0.0
        while h <= 5000 {
            let alt = fieldElevationFt + h
            let climbGS = max(0, tas(ias: p.climbKIAS, altitudeFt: alt) - headwindKt)
            let roc = climbRate(profile: p, densityAltitudeFt: alt)
            let horizPerFt = climbGS * ftPerMinPerKt / max(1, roc)   // ft out per ft climbed
            let distancePastEnd = max(0, h * horizPerFt - credit)
            let r = evaluate(distanceToTargetFt: distancePastEnd, headwindKt: headwindKt,
                             fieldElevationFt: fieldElevationFt, aglFt: h, profile: p)
            let ok = r.possible && h >= r.requiredAGLFt
            if ok, lowest == nil { lowest = h }
            if !ok, let f = lowest { return PlannedWindow(floorFt: f, ceilingFt: h - 10) }
            h += 10
        }
        return lowest.map { PlannedWindow(floorFt: $0, ceilingFt: nil) }
    }
}
